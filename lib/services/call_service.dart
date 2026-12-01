part of 'firebase_service.dart';

/// Owns the call lifecycle and signaling while FirebaseService remains the
/// public facade. Callbacks read the current room and peer at operation time.
class CallService {
  CallService(FirebaseService firebase)
    : _roomId = (() => firebase._roomId),
      _peerId = (() => firebase._peerId),
      _firebaseAvailable = (() => Firebase.apps.isNotEmpty),
      _database = (() => firebase._db);

  /// Allows lifecycle and payload tests without a live Firebase backend.
  @visibleForTesting
  CallService.forTesting({
    required String? Function() roomId,
    required String Function() peerId,
    required bool Function() firebaseAvailable,
    required FirebaseDatabase Function() database,
  }) : _roomId = (() => roomId()),
       _peerId = (() => peerId()),
       _firebaseAvailable = (() => firebaseAvailable()),
       _database = (() => database());

  final String? Function() _roomId;
  final String Function() _peerId;
  final bool Function() _firebaseAvailable;
  final FirebaseDatabase Function() _database;

  /// Starts a real-time voice or video call in the current room.
  Future<void> startCall({required bool isVideo}) async {
    if (_roomId() == null || !_firebaseAvailable()) return;
    await _database().ref().child('rooms').child(_roomId()!).child('call').set({
      'callerId': _peerId(),
      'type': isVideo ? 'video' : 'voice',
      'status': 'ringing',
      'startedAt': ServerValue.timestamp,
    });
  }

  /// Accepts an incoming call in the current room.
  ///
  /// Returns false when the call node is already gone (the caller hung up
  /// first). Accepting must never resurrect a deleted call node — that would
  /// leave a zombie "connected" call the other side can never clear.
  Future<bool> acceptCall() async {
    if (_roomId() == null || !_firebaseAvailable()) return false;
    final callRef = _database().ref('rooms/${_roomId()}/call');
    final result = await callRef.runTransaction((Object? value) {
      if (value is! Map) return Transaction.abort();
      return Transaction.success({...value, 'status': 'connected'});
    });
    if (!result.committed) return false;
    try {
      await callRef.update({'connectedAt': ServerValue.timestamp});
    } catch (_) {}
    return true;
  }

  /// True when the live call node has been answered — `status` is
  /// `connected`, or a `connectedAt` stamp exists.
  ///
  /// The ring timeout races the other phone's accept right at the deadline,
  /// so it asks this before ending a call: an answered call must never be
  /// closed as missed. A missing (or unreadable) node counts as not
  /// connected, which is what the timeout already assumed.
  Future<bool> isCallConnected() async {
    if (_roomId() == null || !_firebaseAvailable()) return false;
    try {
      final snapshot = await _database().ref('rooms/${_roomId()}/call').get();
      final value = snapshot.value;
      if (value is! Map) return false;
      return value['status']?.toString() == 'connected' ||
          value['connectedAt'] != null;
    } catch (_) {
      return false;
    }
  }

  /// Ends or declines the active call in the current room and logs it in the
  /// chat history.
  ///
  /// [outcome] describes how the call ended when it never connected:
  /// 'missed' (nobody accepted — ring timeout, offline callee, or the caller
  /// cancelled) or 'declined' (the callee rejected). A connected call always
  /// logs as 'completed' with its duration.
  ///
  /// Pass [callInfo] (the local copy of the call node) to skip the read
  /// round-trip — the caller's own screen already knows the facts, and a
  /// `get()` that fails on a flaky network must never leave the call ringing
  /// on the other phone.
  Future<void> endCall({String outcome = 'completed', Map? callInfo}) async {
    if (_roomId() == null || !_firebaseAvailable()) return;
    final room = _database().ref('rooms/${_roomId()}');
    Map? call = callInfo;
    if (call == null) {
      final snapshot = await room.child('call').get();
      if (snapshot.value is! Map) return;
      call = Map.from(snapshot.value as Map);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final connected = (call['connectedAt'] as num?)?.toInt();
    final wasConnected =
        connected != null || call['status']?.toString() == 'connected';
    // The node must always be cleared, even if the timestamp write is still
    // pending — otherwise both sides are stuck on a ringing screen forever.
    final startedRaw = call['startedAt'];
    final startedKey = startedRaw is int ? startedRaw : now;
    const validOutcomes = {'completed', 'missed', 'declined'};
    final resolved = validOutcomes.contains(outcome) ? outcome : 'missed';
    final sender = call['callerId']?.toString() ?? '';
    if (sender.isNotEmpty) {
      try {
        // Log while the call node still exists so the rules can verify this
        // entry against its caller ID and start timestamp.
        await room.child('messages/call_$startedKey').set({
          'senderId': sender,
          'timestamp': now,
          'seen': false,
          'callType': call['type'],
          'callStartedAt': startedKey,
          if (connected != null)
            'callSeconds': max(0, (now - connected) ~/ 1000)
          else if (wasConnected)
            'callSeconds': 0,
          'callOutcome': wasConnected ? 'completed' : resolved,
        });
      } catch (_) {
        // The call must still be cleared if its history entry cannot be saved.
      }
    }
    await room.child('call').remove();
  }

  /// Writes this peer's SDP (offer or answer) under `call/signal/{peerId}`.
  ///
  /// Callers must write this AFTER [startCall]: startCall replaces the whole
  /// `call` node and would wipe an earlier signal.
  Future<void> writeCallSignal(String type, String sdp) async {
    if (_roomId() == null || !_firebaseAvailable()) return;
    await _database()
        .ref()
        .child('rooms')
        .child(_roomId()!)
        .child('call')
        .child('signal')
        .child(_peerId())
        .set({'type': type, 'sdp': sdp, 'ts': ServerValue.timestamp});
  }

  /// Appends one ICE candidate under `call/ice/{peerId}/{pushId}`.
  Future<void> writeCallIceCandidate(
    String candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  ) async {
    if (_roomId() == null || !_firebaseAvailable() || candidate.isEmpty) return;
    await _database()
        .ref()
        .child('rooms')
        .child(_roomId()!)
        .child('call')
        .child('ice')
        .child(_peerId())
        .push()
        .set({
          'candidate': candidate,
          'sdpMid': sdpMid,
          'sdpMLineIndex': sdpMLineIndex,
          'ts': ServerValue.timestamp,
        });
  }

  /// Listens to real-time call state and audio stream in the current room.
  Stream<DatabaseEvent> getCallStream() {
    if (_roomId() == null || !_firebaseAvailable()) {
      return const Stream.empty();
    }
    return _database()
        .ref()
        .child('rooms')
        .child(_roomId()!)
        .child('call')
        .onValue;
  }
}
