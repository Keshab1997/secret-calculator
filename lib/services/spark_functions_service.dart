import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// Callable-compatible client for the no-Blaze pairing backend.
class SparkFunctionsService {
  static const endpoint =
      'https://itjjtddqhswhlbzutocy.supabase.co/functions/v1/spark-pairing';
  static const methods = {
    'getOrCreatePersonalId',
    'createRoomSecure',
    'joinRoomSecure',
    'sendContactRequest',
    'acceptContactRequest',
    'rejectContactRequest',
    'leaveContactRoom',
  };

  SparkCallable httpsCallable(String method) {
    if (!methods.contains(method)) {
      throw ArgumentError.value(method, 'method', 'Unsupported operation');
    }
    return SparkCallable._(method);
  }
}

class SparkCallable {
  SparkCallable._(this.method);
  final String method;

  Future<SparkCallableResult<T>> call<T>([Object? data]) async {
    final user = FirebaseAuth.instance.currentUser;
    final token = await user?.getIdToken();
    if (token == null) {
      throw FirebaseFunctionsException(
        code: 'unauthenticated',
        message: 'Sign in to pair devices.',
      );
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      return await (() async {
        final request = await client.postUrl(
          Uri.parse(SparkFunctionsService.endpoint),
        );
        request.followRedirects = false;
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode({'method': method, 'data': data ?? {}}));
        final response = await request.close();
        final bytes = <int>[];
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 1024 * 1024) {
            throw const FormatException('Response too large');
          }
          bytes.addAll(chunk);
        }
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is! Map) throw const FormatException('Invalid response');
        final error = decoded['error'];
        if (error is Map) {
          throw FirebaseFunctionsException(
            code: error['code'] is String
                ? error['code'] as String
                : 'internal',
            message: error['message'] is String
                ? error['message'] as String
                : 'Pairing could not be completed.',
          );
        }
        if (response.statusCode != 200 || !decoded.containsKey('data')) {
          throw const FormatException('Invalid response');
        }
        return SparkCallableResult<T>(decoded['data'] as T);
      })().timeout(const Duration(seconds: 90));
    } on FirebaseFunctionsException {
      rethrow;
    } on TimeoutException {
      throw FirebaseFunctionsException(
        code: 'deadline-exceeded',
        message: 'The server took too long. Retry safely.',
      );
    } catch (_) {
      throw FirebaseFunctionsException(
        code: 'unavailable',
        message: 'Pairing server unavailable. Check your connection and retry.',
      );
    } finally {
      client.close(force: true);
    }
  }
}

class SparkCallableResult<T> {
  const SparkCallableResult(this.data);
  final T data;
}
