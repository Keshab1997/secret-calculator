import 'dart:typed_data';

import 'package:calculator/services/photo_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const object = '0123456789abcdef0123456789abcdef.bin';
  test('photo references stay pinned to the authenticated service', () {
    final uri = PhotoStorageService.mediaUri('ABC123', object);
    expect(PhotoStorageService.isMediaUrl(uri.toString()), isTrue);
    expect(
      PhotoStorageService.checkedUri(uri.toString(), expectedRoom: 'ABC123'),
      uri,
    );
    for (final value in [
      'https://evil.example/functions/v1/chat-media?room=ABC123&object=$object',
      'http://itjjtddqhswhlbzutocy.supabase.co/functions/v1/chat-media',
      'https://itjjtddqhswhlbzutocy.supabase.co.evil.example/functions/v1/chat-media',
      '${PhotoStorageService.endpoint}/other',
      '${PhotoStorageService.endpoint}#fragment',
    ]) {
      expect(
        () => PhotoStorageService.checkedUri(value),
        throwsFormatException,
      );
    }
    expect(
      () => PhotoStorageService.checkedUri(
        uri.toString(),
        expectedRoom: 'DEF456',
      ),
      throwsFormatException,
    );
  });

  test('upload references match the existing message room path schema', () {
    final url = PhotoStorageService.mediaUri('ABC123', object).toString();
    final path = PhotoStorageService.messagePath(url, 'ABC123');
    expect(path, 'images/ABC123/$object');
    expect(path.startsWith('images/ABC123/'), isTrue);
    expect(
      () => PhotoStorageService.messagePath(url, 'DEF456'),
      throwsFormatException,
    );
  });

  test('message binding survives download URI validation', () {
    final url = PhotoStorageService.mediaUri('ABC123', object).toString();
    final bound = PhotoStorageService.bindMessage(
      url,
      'ABC123',
      '-message_key123',
    );
    expect(
      PhotoStorageService.checkedUri(bound).queryParameters['message'],
      '-message_key123',
    );
    expect(
      PhotoStorageService.messagePath(bound, 'ABC123'),
      'images/ABC123/$object',
    );
    for (final key in ['', '../other', 'key/child', 'key.json']) {
      expect(
        () => PhotoStorageService.bindMessage(url, 'ABC123', key),
        throwsFormatException,
      );
    }
    expect(
      () => PhotoStorageService.bindMessage(url, 'DEF456', 'valid'),
      throwsFormatException,
    );
  });

  test('rejects invalid rooms and storage path traversal', () {
    for (final room in ['', '../ABC', 'abc123', 'ABC123/DEF456']) {
      expect(
        () => PhotoStorageService.mediaUri(room, object),
        throwsFormatException,
      );
    }
    for (final name in ['', '../secret.bin', '/$object', 'photo.jpg']) {
      expect(
        () => PhotoStorageService.mediaUri('ABC123', name),
        throwsFormatException,
      );
    }
  });

  test(
    'rejects invalid encrypted upload sizes before network access',
    () async {
      final storage = PhotoStorageService();
      for (final size in [0, 27, PhotoStorageService.maxBytes + 1]) {
        await expectLater(
          storage.upload(Uint8List(size), room: 'ABC123', token: 'unused'),
          throwsFormatException,
        );
      }
    },
  );
}
