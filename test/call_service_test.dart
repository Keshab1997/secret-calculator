import 'dart:io';

import 'package:calculator/services/firebase_service.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_test/flutter_test.dart';

class _Snapshot implements DataSnapshot {
  _Snapshot(this.value);
  @override
  final Object? value;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TransactionResult implements TransactionResult {
  _TransactionResult(this.committed);
  @override
  final bool committed;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Database implements FirebaseDatabase {
  final Map<String, Object?> data = {};
  final List<({String operation, String path, Object? value})> operations = [];
  bool failRead = false;
  bool failMessageWrite = false;
  bool failUpdate = false;
  int pushId = 0;

  @override
  DatabaseReference ref([String? path]) => _Reference(this, path ?? '');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Reference implements DatabaseReference {
  _Reference(this.database, this.path);
  final _Database database;
  @override
  final String path;

  @override
  DatabaseReference child(String childPath) =>
      _Reference(database, path.isEmpty ? childPath : '$path/$childPath');

  @override
  DatabaseReference push() => child('push${++database.pushId}');

  @override
  Future<void> set(Object? value) async {
    database.operations.add((operation: 'set', path: path, value: value));
    if (database.failMessageWrite && path.contains('/messages/')) {
      throw StateError('history write failed');
    }
    database.data[path] = value;
  }

  @override
  Future<void> update(Map<String, Object?> value) async {
    database.operations.add((operation: 'update', path: path, value: value));
    if (database.failUpdate) throw StateError('update failed');
    database.data[path] = {...(database.data[path] as Map), ...value};
  }

  @override
  Future<void> remove() async {
    database.operations.add((operation: 'remove', path: path, value: null));
    database.data.remove(path);
  }

  @override
  Future<DataSnapshot> get() async {
    database.operations.add((operation: 'get', path: path, value: null));
    if (database.failRead) throw StateError('read failed');
    return _Snapshot(database.data[path]);
  }

  @override
  Future<TransactionResult> runTransaction(
    TransactionHandler transactionHandler, {
    bool applyLocally = true,
  }) async {
    final result = transactionHandler(database.data[path]);
    database.operations.add((
      operation: 'transaction',
      path: path,
      value: result.value,
    ));
    if (!result.aborted) database.data[path] = result.value;
    return _TransactionResult(!result.aborted);
  }

  @override
  Stream<DatabaseEvent> get onValue {
    database.operations.add((operation: 'listen', path: path, value: null));
    return const Stream.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('FirebaseService call facade offline', () {
    late Directory dir;
    late FirebaseService firebase;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('call-facade-');
      firebase = FirebaseService.forTesting(File('${dir.path}/state.json'));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test(
      'all calls are inert without Firebase, with and without a room',
      () async {
        for (final room in [null, 'AB23CD']) {
          firebase.setRoomIdForTesting(room);
          await firebase.startCall(isVideo: true);
          expect(await firebase.acceptCall(), isFalse);
          expect(await firebase.isCallConnected(), isFalse);
          await firebase.endCall(
            outcome: 'declined',
            callInfo: {'callerId': 'p'},
          );
          await firebase.writeCallSignal('offer', 'sdp');
          await firebase.writeCallIceCandidate('candidate', null, null);
          expect(await firebase.getCallStream().toList(), isEmpty);
          expect(firebase.getShortCode(), room ?? '');
        }
      },
    );
  });

  group('CallService lifecycle and signaling', () {
    late _Database database;
    late CallService service;
    String? room;
    bool available = true;
    setUp(() {
      database = _Database();
      room = 'AB23CD';
      available = true;
      service = CallService.forTesting(
        roomId: () => room,
        peerId: () => 'peer-1',
        firebaseAvailable: () => available,
        database: () => database,
      );
    });

    test(
      'guards missing room, offline Firebase and empty candidates',
      () async {
        for (final mode in ['no room', 'offline']) {
          room = mode == 'no room' ? null : 'AB23CD';
          available = mode != 'offline';
          await service.startCall(isVideo: false);
          expect(await service.acceptCall(), isFalse);
          expect(await service.isCallConnected(), isFalse);
          await service.endCall(callInfo: {'callerId': 'other'});
          await service.writeCallSignal('answer', 'sdp');
          await service.writeCallIceCandidate('candidate', '0', 0);
          expect(await service.getCallStream().toList(), isEmpty);
        }
        room = 'AB23CD';
        available = true;
        await service.writeCallIceCandidate('', '0', 0);
        expect(database.operations, isEmpty);
      },
    );

    test('writes call, SDP, ICE and stream at the existing paths', () async {
      await service.startCall(isVideo: true);
      expect(database.data['rooms/AB23CD/call'], {
        'callerId': 'peer-1',
        'type': 'video',
        'status': 'ringing',
        'startedAt': ServerValue.timestamp,
      });
      await service.startCall(isVideo: false);
      expect((database.data['rooms/AB23CD/call'] as Map)['type'], 'voice');
      await service.writeCallSignal('offer', 'offer-sdp');
      expect(database.data['rooms/AB23CD/call/signal/peer-1'], {
        'type': 'offer',
        'sdp': 'offer-sdp',
        'ts': ServerValue.timestamp,
      });
      await service.writeCallIceCandidate('ice', null, 2);
      expect(database.data['rooms/AB23CD/call/ice/peer-1/push1'], {
        'candidate': 'ice',
        'sdpMid': null,
        'sdpMLineIndex': 2,
        'ts': ServerValue.timestamp,
      });
      await service.getCallStream().toList();
      expect(database.operations.last.path, 'rooms/AB23CD/call');
      expect(database.operations.last.operation, 'listen');
      room = 'EF45GH';
      await service.writeCallSignal('answer', 'answer-sdp');
      expect(database.data['rooms/EF45GH/call/signal/peer-1'], {
        'type': 'answer',
        'sdp': 'answer-sdp',
        'ts': ServerValue.timestamp,
      });
    });

    test('accept transaction never resurrects a missing call', () async {
      expect(await service.acceptCall(), isFalse);
      expect(database.data, isEmpty);
      expect(database.operations.map((op) => op.operation), ['transaction']);
      database.data['rooms/AB23CD/call'] = {
        'callerId': 'other',
        'status': 'ringing',
        'type': 'voice',
      };
      expect(await service.acceptCall(), isTrue);
      expect(database.data['rooms/AB23CD/call'], {
        'callerId': 'other',
        'status': 'connected',
        'type': 'voice',
        'connectedAt': ServerValue.timestamp,
      });
      expect(database.operations.last.path, 'rooms/AB23CD/call');
      database.failUpdate = true;
      expect(await service.acceptCall(), isTrue);
    });

    test(
      'connection lookup accepts status or timestamp and handles read failure',
      () async {
        expect(await service.isCallConnected(), isFalse);
        database.data['rooms/AB23CD/call'] = {'status': 'ringing'};
        expect(await service.isCallConnected(), isFalse);
        database.data['rooms/AB23CD/call'] = {'status': 'connected'};
        expect(await service.isCallConnected(), isTrue);
        database.data['rooms/AB23CD/call'] = {'connectedAt': 123};
        expect(await service.isCallConnected(), isTrue);
        database.failRead = true;
        expect(await service.isCallConnected(), isFalse);
      },
    );

    test(
      'end logs outcomes before removing the call, even if history fails',
      () async {
        final call = {'callerId': 'other', 'type': 'video', 'startedAt': 42};
        await service.endCall(outcome: 'declined', callInfo: call);
        final entry = database.data['rooms/AB23CD/messages/call_42'] as Map;
        expect(entry, {
          'senderId': 'other',
          'timestamp': isA<int>(),
          'seen': false,
          'callType': 'video',
          'callStartedAt': 42,
          'callOutcome': 'declined',
        });
        expect(database.operations.map((op) => op.operation), [
          'set',
          'remove',
        ]);
        expect(database.operations.last.path, 'rooms/AB23CD/call');

        database.operations.clear();
        await service.endCall(outcome: 'unknown', callInfo: call);
        expect(
          (database.data['rooms/AB23CD/messages/call_42']
              as Map)['callOutcome'],
          'missed',
        );
        database.failMessageWrite = true;
        database.operations.clear();
        await service.endCall(callInfo: call);
        expect(database.operations.map((op) => op.operation), [
          'set',
          'remove',
        ]);
      },
    );

    test(
      'connected calls override missed outcome and record clamped duration',
      () async {
        final future = DateTime.now().millisecondsSinceEpoch + 60000;
        await service.endCall(
          outcome: 'missed',
          callInfo: {
            'callerId': 'other',
            'startedAt': 99,
            'type': 'voice',
            'connectedAt': future,
          },
        );
        final entry = database.data['rooms/AB23CD/messages/call_99'] as Map;
        expect(entry['callOutcome'], 'completed');
        expect(entry['callSeconds'], 0);
        database.data['rooms/AB23CD/call'] = {
          'callerId': 'other',
          'startedAt': 100,
          'type': 'voice',
          'status': 'connected',
        };
        await service.endCall(outcome: 'declined');
        final fromRead = database.data['rooms/AB23CD/messages/call_100'] as Map;
        expect(fromRead['callOutcome'], 'completed');
        expect(fromRead['callSeconds'], 0);
        expect(database.data.containsKey('rooms/AB23CD/call'), isFalse);
      },
    );
  });
}
