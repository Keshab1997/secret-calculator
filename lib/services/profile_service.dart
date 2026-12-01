part of 'firebase_service.dart';

/// Handles profile encryption, publication and the contact directory for the
/// FirebaseService facade, sharing its persisted state and room keys.
class ProfileService {
  ProfileService(this._firebase);

  final FirebaseService _firebase;

  static final RegExp _validContactRequestIdPattern = RegExp(
    r'^[A-Za-z0-9_-]{22}$',
  );
  final Map<String, Future<String>> _contactAcceptanceOperations = {};
  StreamSubscription<DatabaseEvent>? _contactLinksSubscription;
  StreamSubscription<DatabaseEvent>? _databaseConnectionSubscription;
  Future<void> _contactDirectoryQueue = Future<void>.value();
  bool _contactsServerConfirmed = false;
  final Map<String, ({String cipher, Map<String, String> profile})>
  _partnerProfileCache = {};
  static String _contactRequestPrivateStorageKey(String requestId) =>
      'contact_request_private_v1_$requestId';
  static String _acceptContactPrivateStorageKey(String requestId) =>
      'contact_accept_private_v1_$requestId';
  static String _acceptContactPublicStorageKey(String requestId) =>
      'contact_accept_public_v1_$requestId';

  /// Incoming requests are readable only to this installation's Auth UID.
  /// Broadcast on purpose: the underlying onValue is a single-subscription
  /// generator stream, and the pairing screen stores this once for a
  /// StreamBuilder that can remount (rows appearing above it reshape the
  /// list). A second listen to the stored instance would throw
  /// "Bad state: Stream has already been listened to".
  Stream<DatabaseEvent> incomingContactRequests() {
    final uid = _firebase.authUid;
    if (Firebase.apps.isEmpty || uid == null) return const Stream.empty();
    return _firebase._db.ref('users/$uid/requests').onValue.asBroadcastStream();
  }

  /// Tracks the current installation's outgoing request statuses.
  Stream<DatabaseEvent> sentContactRequests() {
    final uid = _firebase.authUid;
    if (Firebase.apps.isEmpty || uid == null) return const Stream.empty();
    // Broadcast for the same remount reason as incomingContactRequests().
    return _firebase._db.ref('users/$uid/sentRequests').onValue.map((event) {
      final raw = event.snapshot.value;
      if (raw is Map) {
        for (final entry in raw.values) {
          if (entry is Map && entry['status'] == 'rejected') {
            final requestId = entry['requestId'];
            if (requestId is String) {
              unawaited(discardContactRequestKey(requestId));
            }
          }
        }
      }
      return event;
    }).asBroadcastStream();
  }

  /// Sends an approval request to the owner of [enteredPersonalId].
  Future<String> sendContactRequest(String enteredPersonalId) async {
    final personalId = FirebaseService.normalizePersonalId(enteredPersonalId);
    if (personalId == null) {
      throw const FormatException('Enter a valid 10-character Personal ID.');
    }
    // Wait for the same in-flight anonymous sign-in the Personal ID needs: a
    // request sent right after opening pairing must not be rejected for a uid
    // that is about to exist.
    await _firebase.ensureAuthenticated();
    _firebase._requireAuthenticatedUid();
    await _firebase.getOrCreatePersonalId();
    final requestId = base64UrlEncode(
      List<int>.generate(16, (_) => FirebaseService._random.nextInt(256)),
    ).replaceAll('=', '');
    final keyPair = KeyAgreementService.generateKeyPair();
    await _firebase._writeProtectedValue(
      _contactRequestPrivateStorageKey(requestId),
      keyPair.privateKey,
    );
    try {
      await _firebase._functions
          .httpsCallable('sendContactRequest')
          .call<dynamic>({
            'personalId': personalId,
            'requestId': requestId,
            'peerId': _firebase._peerId,
            'publicKey': keyPair.publicKey,
          });
      return requestId;
    } on FirebaseFunctionsException catch (error) {
      if (!_mayHaveCommittedContactRequest(error.code)) {
        await _firebase._deleteProtectedValue(
          _contactRequestPrivateStorageKey(requestId),
        );
      }
      rethrow;
    }
  }

  static bool _mayHaveCommittedContactRequest(String code) => const {
    'cancelled',
    'deadline-exceeded',
    'internal',
    'unknown',
    'unavailable',
  }.contains(code);

  /// Accepts a pending request, derives/stores the room key locally, then
  /// opens the new private conversation. No room secret is sent to Functions.
  Future<String> acceptContactRequest(String requestId) async {
    if (!_validContactRequestIdPattern.hasMatch(requestId)) {
      throw const FormatException('Invalid contact request ID.');
    }
    final pending = _contactAcceptanceOperations[requestId];
    if (pending != null) return pending;
    final operation = _acceptContactRequestInternal(requestId);
    _contactAcceptanceOperations[requestId] = operation;
    try {
      return await operation;
    } finally {
      _contactAcceptanceOperations.remove(requestId);
    }
  }

  Future<String> _acceptContactRequestInternal(String requestId) async {
    _firebase._requireAuthenticatedUid();
    var privateKey = await _firebase._readProtectedValue(
      _acceptContactPrivateStorageKey(requestId),
    );
    var publicKey = await _firebase._readProtectedValue(
      _acceptContactPublicStorageKey(requestId),
    );
    if (privateKey == null || publicKey == null) {
      await _firebase._deleteProtectedValue(
        _acceptContactPrivateStorageKey(requestId),
      );
      await _firebase._deleteProtectedValue(
        _acceptContactPublicStorageKey(requestId),
      );
      final keyPair = KeyAgreementService.generateKeyPair();
      await _firebase._writeProtectedValue(
        _acceptContactPrivateStorageKey(requestId),
        keyPair.privateKey,
      );
      await _firebase._writeProtectedValue(
        _acceptContactPublicStorageKey(requestId),
        keyPair.publicKey,
      );
      privateKey = keyPair.privateKey;
      publicKey = keyPair.publicKey;
    }

    final result = await _firebase._functions
        .httpsCallable('acceptContactRequest')
        .call<dynamic>({
          'requestId': requestId,
          'peerId': _firebase._peerId,
          'publicKey': publicKey,
        });
    final raw = result.data;
    if (raw is! Map) throw StateError('The server returned invalid room data.');
    final contact = Map<String, dynamic>.from(raw);
    final roomId = contact['roomId'];
    final otherPublicKey = contact['otherPublicKey'];
    if (roomId is! String ||
        !FirebaseService.isValidRoomCode(roomId) ||
        otherPublicKey is! String) {
      throw StateError('The server returned invalid contact keys.');
    }
    var secret = _firebase._roomSecrets[roomId];
    secret ??= await _firebase._readProtectedValue(
      FirebaseService._roomSecretStorageKey(roomId),
    );
    if (secret == null ||
        !FirebaseService._validRoomSecretPattern.hasMatch(secret)) {
      if (contact['selfPublicKey'] != publicKey) {
        throw StateError(
          'The approved key is not available on this device. Restart pairing.',
        );
      }
      secret = KeyAgreementService.deriveRoomSecret(
        privateKey: privateKey,
        peerPublicKey: otherPublicKey,
        roomId: roomId,
      );
    }
    await _firebase._writeProtectedValue(
      FirebaseService._roomSecretStorageKey(roomId),
      secret,
    );
    _firebase._roomSecrets[roomId] = secret;
    await _firebase._deleteProtectedValue(
      _acceptContactPrivateStorageKey(requestId),
    );
    await _firebase._deleteProtectedValue(
      _acceptContactPublicStorageKey(requestId),
    );
    if (!await _queueContactLinkFromServer(roomId)) {
      throw StateError('This contact was unlinked before setup completed.');
    }
    await _firebase.selectRoom(roomId);
    await _firebase.markRoomPaired();
    return roomId;
  }

  /// Removes an unused, rejected request's local ECDH private scalar.
  Future<void> discardContactRequestKey(String requestId) async {
    if (!_validContactRequestIdPattern.hasMatch(requestId)) return;
    await _firebase._deleteProtectedValue(
      _contactRequestPrivateStorageKey(requestId),
    );
  }

  /// Declines a request without creating a room or contact entry.
  Future<void> rejectContactRequest(String requestId) async {
    if (!_validContactRequestIdPattern.hasMatch(requestId)) {
      throw const FormatException('Invalid contact request ID.');
    }
    _firebase._requireAuthenticatedUid();
    await _firebase._functions
        .httpsCallable('rejectContactRequest')
        .call<dynamic>({'requestId': requestId});
    await _firebase._deleteProtectedValue(
      _acceptContactPrivateStorageKey(requestId),
    );
    await _firebase._deleteProtectedValue(
      _acceptContactPublicStorageKey(requestId),
    );
  }

  Future<bool> _queueContactLinkFromServer(String roomId) {
    var linked = false;
    final uid = _firebase._requireAuthenticatedUid();
    final next = _contactDirectoryQueue.then((_) async {
      final snapshot = await _firebase._db
          .ref('users/$uid/contacts/$roomId')
          .get();
      if (!snapshot.exists || snapshot.value is! Map) return;
      linked = true;
      final data = Map<String, dynamic>.from(snapshot.value as Map);
      if (await _applyContactLink(roomId, data)) {
        _firebase.contactRevisionNotifier.value += 1;
        await _firebase._saveState();
      }
    });
    _contactDirectoryQueue = next.catchError((Object _) {});
    return next.then((_) => linked);
  }

  Future<void> _queueContactDirectory(
    Object? value, {
    bool allowPruning = true,
  }) {
    final next = _contactDirectoryQueue.then(
      (_) => _applyContactDirectory(value, allowPruning: allowPruning),
    );
    _contactDirectoryQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _ensurePersonalIdBestEffort() async {
    try {
      await _firebase.getOrCreatePersonalId();
    } catch (_) {
      // Pairing screen can retry when this installation comes back online.
    }
  }

  Future<void> startContactSync() async {
    final uid = _firebase.authUid;
    if (Firebase.apps.isEmpty || uid == null) return;
    unawaited(_ensurePersonalIdBestEffort());
    final reference = _firebase._db.ref('users/$uid/contacts');
    try {
      _contactLinksSubscription ??= reference.onValue.listen(
        (event) => unawaited(
          _queueContactDirectory(
            event.snapshot.value,
            allowPruning: _contactsServerConfirmed,
          ).catchError((Object _) {}),
        ),
        onError: (Object _) {},
      );
      _databaseConnectionSubscription ??= _firebase._db
          .ref('.info/connected')
          .onValue
          .listen((event) {
            _contactsServerConfirmed = event.snapshot.value == true;
            if (_contactsServerConfirmed) {
              unawaited(_refreshContactDirectory(reference));
            }
          }, onError: (Object _) {});
      _contactsServerConfirmed =
          (await _firebase._db.ref('.info/connected').get()).value == true;
      final snapshot = await reference.get();
      await _queueContactDirectory(
        snapshot.value,
        allowPruning: _contactsServerConfirmed,
      );
    } catch (_) {
      // The app remains usable while the user prepares to deploy database rules.
    }
  }

  Future<void> _refreshContactDirectory(DatabaseReference reference) async {
    try {
      final snapshot = await reference.get();
      await _queueContactDirectory(snapshot.value, allowPruning: true);
    } catch (_) {}
  }

  Future<void> _applyContactDirectory(
    Object? value, {
    bool allowPruning = true,
  }) async {
    final records = value is Map ? value : const <Object?, Object?>{};
    final serverRoomIds = <String>{};
    var changed = false;
    for (final entry in records.entries) {
      final roomId = entry.key?.toString().trim().toUpperCase();
      final raw = entry.value;
      if (roomId == null ||
          !FirebaseService.isValidRoomCode(roomId) ||
          raw is! Map) {
        continue;
      }
      serverRoomIds.add(roomId);
      final data = Map<String, dynamic>.from(raw);
      if (await _applyContactLink(roomId, data)) changed = true;
    }

    if (allowPruning) {
      final staleRooms = _firebase._contactRooms
          .difference(serverRoomIds)
          .toList();
      for (final roomId in staleRooms) {
        _firebase._contactRooms.remove(roomId);
        _firebase._pairedRooms.remove(roomId);
        _firebase._roomSecrets.remove(roomId);
        _partnerProfileCache.remove(roomId);
        await _firebase._deleteProtectedValue(
          FirebaseService._roomSecretStorageKey(roomId),
        );
        if (_firebase._roomId == roomId) {
          _firebase._roomId = null;
          _firebase._chatRef = null;
          _firebase._isPaired = false;
          _firebase._encryption.resetKey();
        }
        changed = true;
      }
    }
    if (changed) {
      _firebase.contactRevisionNotifier.value += 1;
      await _firebase._saveState();
      try {
        await _publishProfile();
      } catch (_) {}
      await _firebase.registerFcmToken();
    }
  }

  Future<bool> _applyContactLink(
    String roomId,
    Map<String, dynamic> data,
  ) async {
    final otherPersonalId = data['otherPersonalId'];
    final otherPublicKey = data['otherPublicKey'];
    final requestId = data['requestId'];
    if (otherPersonalId is! String ||
        !FirebaseService.isValidPersonalId(otherPersonalId) ||
        otherPublicKey is! String ||
        requestId is! String ||
        !_validContactRequestIdPattern.hasMatch(requestId)) {
      return false;
    }

    final alreadyRegistered =
        _firebase._contactRooms.contains(roomId) &&
        _firebase._pairedRooms.containsKey(roomId) &&
        _firebase._roomSecrets.containsKey(roomId);
    var secret = _firebase._roomSecrets[roomId];
    if (secret == null ||
        !FirebaseService._validRoomSecretPattern.hasMatch(secret)) {
      secret = await _firebase._readProtectedValue(
        FirebaseService._roomSecretStorageKey(roomId),
      );
    }
    if (secret == null ||
        !FirebaseService._validRoomSecretPattern.hasMatch(secret)) {
      final requesterPrivateKey = await _firebase._readProtectedValue(
        _contactRequestPrivateStorageKey(requestId),
      );
      final acceptorPrivateKey = await _firebase._readProtectedValue(
        _acceptContactPrivateStorageKey(requestId),
      );
      try {
        if (requesterPrivateKey != null) {
          secret = KeyAgreementService.deriveRoomSecret(
            privateKey: requesterPrivateKey,
            peerPublicKey: otherPublicKey,
            roomId: roomId,
          );
          await _firebase._deleteProtectedValue(
            _contactRequestPrivateStorageKey(requestId),
          );
        } else if (acceptorPrivateKey != null) {
          secret = KeyAgreementService.deriveRoomSecret(
            privateKey: acceptorPrivateKey,
            peerPublicKey: otherPublicKey,
            roomId: roomId,
          );
          await _firebase._deleteProtectedValue(
            _acceptContactPrivateStorageKey(requestId),
          );
          await _firebase._deleteProtectedValue(
            _acceptContactPublicStorageKey(requestId),
          );
        }
      } on FormatException {
        return false;
      }
      if (secret == null) return false;
      await _firebase._writeProtectedValue(
        FirebaseService._roomSecretStorageKey(roomId),
        secret,
      );
    }

    _firebase._roomSecrets[roomId] = secret;
    _firebase._contactRooms.add(roomId);
    _firebase._pairedRooms[roomId] =
        'Contact ${FirebaseService.formatPersonalId(otherPersonalId)}';
    if (_firebase._roomId == roomId) _firebase._encryption.setRoomKey(secret);
    if (!alreadyRegistered) {
      _partnerProfileCache.remove(roomId);
      return true;
    }
    return false;
  }

  Future<void> saveProfile(Map<String, String> profile) async {
    final name = (profile['name'] ?? '').trim();
    if (name.isEmpty || name.length > 40) {
      throw ArgumentError('Name must be 1–40 characters');
    }
    if ((profile['about'] ?? '').length > 140) {
      throw ArgumentError('About must be at most 140 characters');
    }
    _firebase._profile = Map.of(profile)..['name'] = name;
    await _firebase._saveState(strict: true);
    await _publishProfile();
  }

  Future<void> _publishProfile() async {
    if (Firebase.apps.isEmpty) return;
    for (final room in _firebase._pairedRooms.keys.toList()) {
      final secret = _firebase._roomSecrets[room];
      if (secret == null) continue;
      final cipher = EncryptionService.withPassphrase(secret);
      await _firebase._db
          .ref('rooms/$room/profiles/${_firebase._peerId}')
          .set(cipher.encrypt(jsonEncode(_firebase._profile)));
    }
  }

  /// Decrypts a list preview with that room's locally protected secret.
  String decryptTextForRoom(String room, String ciphertext) {
    final secret = _firebase._roomSecrets[room];
    if (secret == null) throw const FormatException('Missing room key.');
    return EncryptionService.withPassphrase(secret).decrypt(ciphertext);
  }

  Map<String, String> partnerProfile(String room, Object? rawProfiles) {
    if (rawProfiles is! Map) return const {};
    for (final entry in rawProfiles.entries) {
      if (entry.key == _firebase._peerId || entry.value is! String) continue;
      final cipherText = entry.value as String;
      final cacheKey = '$room:${entry.key}';
      final cached = _partnerProfileCache[cacheKey];
      if (cached != null && cached.cipher == cipherText) {
        return cached.profile;
      }
      try {
        final secret = _firebase._roomSecrets[room];
        if (secret == null) return const {};
        final value = jsonDecode(
          EncryptionService.withPassphrase(secret).decrypt(cipherText),
        );
        if (value is Map) {
          final parsed = Map<String, String>.unmodifiable(
            value.map((k, v) => MapEntry(k.toString(), v.toString())),
          );
          _partnerProfileCache[cacheKey] = (
            cipher: cipherText,
            profile: parsed,
          );
          return parsed;
        }
      } catch (_) {
        /* Older clients may not have published a profile. */
      }
    }
    return const {};
  }
}
