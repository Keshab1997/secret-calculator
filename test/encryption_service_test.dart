import 'dart:convert';
import 'dart:typed_data';

import 'package:calculator/services/encryption_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('EncryptionService', () {
    late EncryptionService service;

    setUp(() {
      service = EncryptionService()..resetKey();
    });

    test('uses a 256-bit (32-byte) AES key', () {
      expect(service.keyLengthBytes, 32);
    });

    test('round-trips plaintext including emojis and unicode', () {
      const samples = [
        'Hello, secret world!',
        '1997',
        '😀😂❤️🔥 গোপন বার্তা',
        '   leading and trailing spaces   ',
      ];

      for (final sample in samples) {
        final cipher = service.encrypt(sample);
        expect(cipher, isNot(equals(sample)));
        expect(service.decrypt(cipher), equals(sample));
      }
    });

    test('round-trips empty string', () {
      final cipher = service.encrypt('');
      expect(service.decrypt(cipher), equals(''));
    });

    test(
      'produces different ciphertexts for identical plaintexts (random IV)',
      () {
        const message = 'same plaintext twice';
        final first = service.encrypt(message);
        final second = service.encrypt(message);

        expect(first, isNot(equals(second)));
        expect(service.decrypt(first), equals(message));
        expect(service.decrypt(second), equals(message));
      },
    );

    test('raw media encryption authenticates and round-trips bytes', () {
      final room = EncryptionService.withPassphrase('separate-room-secret');
      final plain = Uint8List.fromList(
        List.generate(512, (index) => index % 256),
      );
      final encrypted = room.encryptBytes(plain);
      expect(encrypted.length, plain.length + 28);
      expect(room.decryptBytes(encrypted), plain);
      encrypted[encrypted.length - 1] ^= 0x01;
      expect(() => room.decryptBytes(encrypted), throwsFormatException);
      expect(
        () =>
            EncryptionService.withPassphrase('wrong-secret')
                .decryptBytes(room.encryptBytes(plain)),
        throwsFormatException,
      );
    });

    test('throws FormatException on malformed or tampered ciphertext', () {
      expect(() => service.decrypt('not-encrypted'), throwsFormatException);
      expect(() => service.decrypt('bad:base64!'), throwsFormatException);

      final valid = service.encrypt('secret message');
      final parts = valid.split(':');
      final tampered = '${parts[0]}:AAAA${parts[1].substring(4)}';
      expect(() => service.decrypt(tampered), throwsFormatException);
    });

    test('room key rotation and reset preserve access boundaries', () {
      final original = service.encrypt('default-key message');
      service.setRoomKey('  room-secret  ');
      final roomCipher = service.encrypt('room message');
      final sameRoom = EncryptionService.withPassphrase('room-secret');
      expect(sameRoom.decrypt(roomCipher), 'room message');
      expect(() => service.decrypt(original), throwsFormatException);

      service.resetKey();
      expect(service.decrypt(original), 'default-key message');
      expect(() => service.decrypt(roomCipher), throwsFormatException);
    });

    test('rejecting an empty room key leaves the current key intact', () {
      final room = EncryptionService.withPassphrase('existing-room');
      final cipher = room.encrypt('still accessible');
      for (final invalid in ['', '   ', '\n\t']) {
        expect(() => room.setRoomKey(invalid), throwsArgumentError);
        expect(room.decrypt(cipher), 'still accessible');
      }
    });

    test('rejects malformed text payload boundaries', () {
      final nonce = base64Encode(Uint8List(12));
      final tag = base64Encode(Uint8List(16));
      for (final payload in [
        '',
        ':',
        ':$tag',
        '$nonce:',
        '$nonce:$tag:extra',
        '${base64Encode(Uint8List(11))}:$tag',
        '${base64Encode(Uint8List(13))}:$tag',
        '$nonce:${base64Encode(Uint8List(15))}',
      ]) {
        expect(
          () => service.decrypt(payload),
          throwsFormatException,
          reason: payload,
        );
      }
    });

    test('rejects every truncated media header or authentication tag', () {
      for (var length = 0; length < 28; length++) {
        expect(
          () => service.decryptBytes(Uint8List(length)),
          throwsFormatException,
          reason: 'length $length',
        );
      }
      final emptyMedia = service.encryptBytes(Uint8List(0));
      expect(emptyMedia.length, 28);
      expect(service.decryptBytes(emptyMedia), isEmpty);
    });

    test('authenticates nonce, ciphertext and tag for text and media', () {
      final encrypted = service.encrypt('authenticated message').split(':');
      final nonce = base64Decode(encrypted[0]);
      final body = base64Decode(encrypted[1]);
      nonce[0] ^= 1;
      expect(
        () => service.decrypt('${base64Encode(nonce)}:${encrypted[1]}'),
        throwsFormatException,
      );
      for (final index in [0, body.length - 1]) {
        final changed = Uint8List.fromList(body)..[index] ^= 1;
        expect(
          () => service.decrypt('${encrypted[0]}:${base64Encode(changed)}'),
          throwsFormatException,
        );
      }

      final media = service.encryptBytes(Uint8List.fromList([1, 2, 3]));
      for (final index in [0, 12, media.length - 1]) {
        final changed = Uint8List.fromList(media)..[index] ^= 1;
        expect(() => service.decryptBytes(changed), throwsFormatException);
      }
    });

    test('room-specific keys isolate messages between rooms', () {
      final roomA = EncryptionService.withPassphrase('ROOM2A');
      final roomB = EncryptionService.withPassphrase('ROOM3B');

      final cipher = roomA.encrypt('only for room A');
      expect(roomA.decrypt(cipher), equals('only for room A'));
      expect(() => roomB.decrypt(cipher), throwsFormatException);
    });
  });
}
