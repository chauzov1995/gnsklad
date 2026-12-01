import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/device_journal.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('offline user changes survive restart and lost receipts',
      (_) async {
    const identity = MethodChannel('gnsklad/device-journal');
    final terminal = await identity.invokeMapMethod<String, String>('identity');
    expect(
        await identity.invokeMapMethod<String, String>('identity'), terminal);
    final id = terminal!['installation']!;
    final model = terminal['model']!;
    final dir = await Directory.systemTemp.createTemp('journal-test-');
    final path = '${dir.path}/fixture.db';
    var db = await openDatabase(path);
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    final offline = DeviceJournal(db, id, model, '1.0.29', 29,
        (_) async => throw const SocketException('test offline'));
    await db.execute('CREATE TABLE Users (NIK TEXT)');
    await offline.initialize();
    await db.transaction((txn) async {
      await txn.insert('Users', {'NIK': 'Смена А'});
      await offline.record(txn, 'login', 'Смена А');
    });
    await expectLater(db.transaction((txn) async {
      await offline.record(txn, 'login', 'rolled-back');
      throw StateError('abort');
    }), throwsStateError);
    await db.transaction((txn) async {
      await txn.delete('Users');
      await offline.record(txn, 'logout', 'Смена А');
    });
    await db.transaction((txn) async {
      await txn.insert('Users', {'NIK': 'Смена Б'});
      await offline.record(txn, 'login', 'Смена Б');
    });
    await offline.flush();
    await db.close();
    db = await openDatabase(path);
    final received = <Map<String, Object?>>[];
    var wrongReceipt = true;
    final online = DeviceJournal(db, id, model, '1.0.30', 30, (event) async {
      received.add(event);
      return {'installation': id, 'seq': wrongReceipt ? -1 : event['seq']};
    });
    await online.initialize();
    await online.flush();
    expect((await db.query('device_journal_queue')).length, 5);
    wrongReceipt = false;
    await Future.wait([online.flush(), online.flush()]);
    expect(received[0], received[1]);
    final events = received.skip(1).toList();
    expect(events.map((e) => e['kind']),
        ['launch', 'login', 'logout', 'login', 'launch']);
    expect(events.map((e) => e['login']),
        [null, 'Смена А', 'Смена А', 'Смена Б', 'Смена Б']);
    expect(events.map((e) => e['build']), [29, 29, 29, 29, 30]);
    expect(events.map((e) => e['seq']), [1, 2, 3, 4, 5]);
    expect(await db.query('device_journal_queue'), isEmpty);
  });
}
