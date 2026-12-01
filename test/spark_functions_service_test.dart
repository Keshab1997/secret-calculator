import 'package:calculator/services/spark_functions_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only the migrated callable operations are exposed', () {
    final client = SparkFunctionsService();
    for (final method in SparkFunctionsService.methods) {
      expect(client.httpsCallable(method).method, method);
    }
    for (final method in ['admin', 'cleanup', '../rooms', '', 'toString']) {
      expect(() => client.httpsCallable(method), throwsArgumentError);
    }
  });

  test('pairing transport is pinned to the dedicated HTTPS function', () {
    final uri = Uri.parse(SparkFunctionsService.endpoint);
    expect(uri.scheme, 'https');
    expect(uri.host, 'itjjtddqhswhlbzutocy.supabase.co');
    expect(uri.path, '/functions/v1/spark-pairing');
    expect(uri.userInfo, isEmpty);
  });
}
