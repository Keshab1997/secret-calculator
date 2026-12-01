import 'dart:convert';
import 'dart:io';

import 'package:calculator/services/encryption_service.dart';
import 'package:calculator/services/firebase_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FirebaseService room codes & peer identity', () {
    test('generateRoomCode returns 6-char uppercase unambiguous code', () {
      for (var i = 0; i < 50; i++) {
        final code = FirebaseService.generateRoomCode();
        expect(code.length, equals(6));
        expect(code, equals(code.toUpperCase()));
        expect(code.contains('0'), isFalse);
        expect(code.contains('O'), isFalse);
        expect(code.contains('1'), isFalse);
        expect(code.contains('I'), isFalse);
        expect(FirebaseService.isValidRoomCode(code), isTrue);
      }
    });

    test('isValidRoomCode validates length and character set', () {
      expect(FirebaseService.isValidRoomCode('AB23CD'), isTrue);
      expect(FirebaseService.isValidRoomCode('  ab23cd '), isTrue);
      expect(FirebaseService.isValidRoomCode('ABC'), isFalse);
      expect(FirebaseService.isValidRoomCode('ABCD123'), isFalse);
      expect(FirebaseService.isValidRoomCode('AB-123'), isFalse);
    });

    test(
      'Personal IDs normalize for display and reject ambiguous characters',
      () {
        expect(FirebaseService.isValidPersonalId('ABCDEFGHJK'), isTrue);
        expect(
          FirebaseService.normalizePersonalId('abcde-fghjk'),
          'ABCDEFGHJK',
        );
        expect(FirebaseService.formatPersonalId('abcde-fghjk'), 'ABCDE-FGHJK');
        expect(FirebaseService.isValidPersonalId('ABCDE0GHJK'), isFalse);
        expect(FirebaseService.isValidPersonalId('ABCDE1GHJK'), isFalse);
        expect(FirebaseService.isValidPersonalId('ABCDEIGHJK'), isFalse);
        expect(FirebaseService.isValidPersonalId('ABCDEOGHJK'), isFalse);
        expect(FirebaseService.isValidPersonalId('ABCDEF'), isFalse);
      },
    );

    test('secure invitations include a separate 256-bit secret', () {
      for (var i = 0; i < 10; i++) {
        final room = FirebaseService.generateRoomCode();
        final secret = FirebaseService.generateRoomSecret();
        expect(secret.length, 43);
        expect(FirebaseService.isValidInviteCode('$room.$secret'), isTrue);
        final parsed = FirebaseService.parseInviteCode(
          '${room.toLowerCase()}.$secret',
        );
        expect(parsed?.roomId, room);
        expect(parsed?.secret, secret);
        expect(FirebaseService.isValidInviteCode(room), isFalse);
      }
    });

    test('getShortCode returns full 6-character room code', () {
      final service = FirebaseService();
      service.setRoomIdForTesting('k7m9p2');
      expect(service.getShortCode(), equals('K7M9P2'));
      service.setRoomIdForTesting(null);
      expect(service.getShortCode(), isEmpty);
    });

    test(
      'peerId is a non-empty 16-character identifier distinct from roomId',
      () {
        final service = FirebaseService();
        service.setRoomIdForTesting('K7M9P2');
        expect(service.peerId.length, equals(16));
        expect(service.myPeerId, equals(service.peerId));
        expect(service.peerId, isNot(equals(service.getShortCode())));
      },
    );
  });
  group('ProfileService facade', () {
    late Directory directory;
    late File state;
    late FirebaseService service;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('profile-service-test-');
      state = File('${directory.path}/state.json');
      service = FirebaseService.forTesting(state);
    });
    tearDown(() => directory.deleteSync(recursive: true));

    test(
      'validates, copies and persists a profile through the facade',
      () async {
        final input = {'name': '  Alice  ', 'about': 'Hello'};
        await service.saveProfile(input);
        input['name'] = 'Changed';
        expect(service.profile, {'name': 'Alice', 'about': 'Hello'});
        await expectLater(
          service.saveProfile({'name': ' '}),
          throwsArgumentError,
        );
        await expectLater(
          service.saveProfile({'name': 'x' * 41}),
          throwsArgumentError,
        );
        await expectLater(
          service.saveProfile({'name': 'Alice', 'about': 'x' * 141}),
          throwsArgumentError,
        );
        expect(service.profile['name'], 'Alice');
        final restored = FirebaseService.forTesting(state);
        await restored.loadSavedState();
        expect(restored.profile, {'name': 'Alice', 'about': 'Hello'});
      },
    );

    test('decrypts room previews and partner profiles with the right key', () {
      const secret = 'unit-test-room-secret';
      service.setRoomIdForTesting('AB23CD', secret: secret);
      final cipher = EncryptionService.withPassphrase(secret);
      final text = cipher.encrypt('Hello');
      expect(service.decryptTextForRoom('AB23CD', text), 'Hello');
      expect(
        () => service.decryptTextForRoom('EF45GH', text),
        throwsFormatException,
      );
      final encoded = cipher.encrypt(
        jsonEncode({'name': 'Partner', 'about': 'Hi'}),
      );
      expect(
        service.partnerProfile('AB23CD', {'peer': encoded})['name'],
        'Partner',
      );
      expect(
        service.partnerProfile('AB23CD', {service.peerId: encoded}),
        isEmpty,
      );
      expect(service.partnerProfile('EF45GH', {'peer': encoded}), isEmpty);
      expect(
        service.partnerProfile('AB23CD', {'peer': 'bad ciphertext'}),
        isEmpty,
      );
    });

    test('contact facade rejects malformed request IDs offline', () async {
      await expectLater(
        service.acceptContactRequest('bad'),
        throwsFormatException,
      );
      await expectLater(
        service.rejectContactRequest('bad'),
        throwsFormatException,
      );
      await service.discardContactRequestKey('bad');
      await expectLater(
        service.sendContactRequest('bad'),
        throwsFormatException,
      );
      expect(await service.incomingContactRequests().toList(), isEmpty);
      expect(await service.sentContactRequests().toList(), isEmpty);
    });
  });
}
