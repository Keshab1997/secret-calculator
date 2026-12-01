import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Transports encrypted photos only. Firebase tokens are sent exclusively to
/// this pinned endpoint; never to URLs supplied in received messages.
class PhotoStorageService {
  static const endpoint =
      'https://itjjtddqhswhlbzutocy.supabase.co/functions/v1/chat-media';
  static const maxBytes = 5 * 1024 * 1024 + 28;
  static final _roomPattern = RegExp(r'^[A-Z0-9]{6}$');
  static final _objectPattern = RegExp(r'^[a-f0-9]{32}\.bin$');

  static Uri mediaUri(String room, String object) {
    if (!_roomPattern.hasMatch(room) || !_objectPattern.hasMatch(object)) {
      throw const FormatException('Invalid photo reference.');
    }
    return Uri.parse(endpoint)
        .replace(queryParameters: {'room': room, 'object': object});
  }

  static bool isMediaUrl(String value) {
    final uri = Uri.tryParse(value);
    final base = Uri.parse(endpoint);
    return uri != null &&
        uri.scheme == base.scheme &&
        uri.host == base.host &&
        uri.port == base.port &&
        uri.userInfo.isEmpty &&
        uri.path == base.path &&
        uri.fragment.isEmpty;
  }

  static Uri checkedUri(String value, {String? expectedRoom}) {
    if (!isMediaUrl(value)) {
      throw const FormatException('Untrusted photo service.');
    }
    final uri = Uri.parse(value);
    final room = uri.queryParameters['room'] ?? '';
    if (expectedRoom != null && room != expectedRoom) {
      throw const FormatException('Photo belongs to another room.');
    }
    final result = mediaUri(room, uri.queryParameters['object'] ?? '');
    final message = uri.queryParameters['message'];
    if (message != null &&
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(message)) {
      throw const FormatException('Invalid photo message reference.');
    }
    return message == null
        ? result
        : result.replace(
            queryParameters: {...result.queryParameters, 'message': message},
          );
  }

  /// Binds a completed upload to the immutable Firebase message key.
  static String bindMessage(String url, String room, String message) {
    final uri = checkedUri(url, expectedRoom: room);
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(message)) {
      throw const FormatException('Invalid photo message reference.');
    }
    return uri
        .replace(queryParameters: {...uri.queryParameters, 'message': message})
        .toString();
  }

  /// Keeps the message schema compatible with existing room path checks.
  /// This is a logical message path, not the private bucket's physical key.
  static String messagePath(String url, String room) {
    final uri = checkedUri(url, expectedRoom: room);
    return 'images/$room/${uri.queryParameters['object']}';
  }

  Future<({String url, String path})> upload(
    Uint8List encrypted, {
    required String room,
    required String token,
    void Function(double)? onProgress,
  }) async {
    if (encrypted.length < 28 || encrypted.length > maxBytes) {
      throw const FormatException('Choose a photo smaller than 5 MB.');
    }
    final random = Random.secure();
    final object = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final uri = mediaUri(room, '$object.bin');
    onProgress?.call(0);
    await _request('PUT', uri, token, body: encrypted);
    onProgress?.call(1);
    return (url: uri.toString(), path: messagePath(uri.toString(), room));
  }

  Future<Uint8List> download(String url, String token, String room) =>
      _request('GET', checkedUri(url, expectedRoom: room), token);

  Future<void> delete(String url, String token) async {
    await _request('DELETE', checkedUri(url), token);
  }

  Future<Uint8List> _request(
    String method,
    Uri uri,
    String token, {
    Uint8List? body,
  }) async {
    if (token.isEmpty) throw const HttpException('Secure sign-in required.');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      return await (() async {
        final request = await client.openUrl(method, uri);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        if (body != null) {
          request.headers.set(
            HttpHeaders.contentTypeHeader,
            'application/octet-stream',
          );
          request.contentLength = body.length;
          request.add(body);
        }
        final response = await request.close();
        if (response.statusCode < 200 || response.statusCode >= 300) {
          final reason = switch (response.statusCode) {
            401 || 403 => 'Secure room access required. Reopen the chat.',
            404 || 410 => 'This photo is no longer available.',
            409 => 'This photo needs an updated message reference.',
            413 => 'Choose a photo smaller than 5 MB.',
            429 => 'Photo quota reached. Try again later.',
            _ => 'Photo service unavailable. Try again later.',
          };
          throw HttpException(reason);
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (bytes.length + chunk.length > maxBytes) {
            throw const FormatException('Photo exceeds the download limit.');
          }
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      })().timeout(const Duration(seconds: 60));
    } finally {
      client.close(force: true);
    }
  }
}
