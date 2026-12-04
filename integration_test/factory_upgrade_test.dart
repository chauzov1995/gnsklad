import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/factory_api.dart';
import 'package:gnsklad/tehhclass.dart';
import 'package:integration_test/integration_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
      'Android keeps the active v3 employee and queue offline across upgrade and restart',
      (_) async {
    // Fixture is a separate application ID on a disposable Android emulator.
    expect((await PackageInfo.fromPlatform()).packageName,
        'com.nchauzov.gn.gnsklad.apifixture');
    const vault = MethodChannel('gnsklad/session');
    expect(await vault.invokeMethod<String>('read', 'active'), isNull);
    expect(await vault.invokeMethod<String>('read', 'retired'), isNull);
    expect(await databaseExists('my_db.db'), isFalse);
    final old =
        await openDatabase('my_db.db', version: 3, onCreate: (db, _) async {
      await db.execute(
          'CREATE TABLE Users(id INTEGER PRIMARY KEY,NIK TEXT,USERGROUP TEXT,FIO TEXT,MUSERGROUPID TEXT,USERPASSWORD TEXT,defoperac INTEGER)');
      await db.insert('Users', {
        'id': 7,
        'NIK': 'fixture',
        'USERGROUP': 'test',
        'FIO': 'Fixture',
        'MUSERGROUPID': '7',
        'USERPASSWORD': 'fixture-only',
        'defoperac': 29
      });
      await db.execute(
          'CREATE TABLE device_journal_queue(seq INTEGER PRIMARY KEY)');
      await db.insert('device_journal_queue', {'seq': 88});
    });
    await old.close();
    FactoryApi.useLoopback(Uri.parse('https://127.0.0.1:1'),
        Uri.parse('https://127.0.0.1:2'), SecurityContext());
    var db = await tehhclass.initbd();
    expect(
        (await db.rawQuery('PRAGMA table_info(Users)')).map((c) => c['name']),
        isNot(contains('USERPASSWORD')));
    expect((await db.query('Users')).single['defoperac'], 29);
    expect((await db.query('device_journal_queue')).single['seq'], 88);
    expect(await FactoryApi.resumeSavedProfile(), isFalse);
    expect(FactoryApi.actor, 7);
    expect(FactoryApi.sessionToken, isNull);
    expect(tehhclass.user_nik, 'fixture');
    expect(tehhclass.FIO, 'Fixture');
    await db.close();
    db = await tehhclass.initbd();
    expect(FactoryApi.actor, 7);
    expect(tehhclass.user_id, 7);
    expect(tehhclass.user_nik, 'fixture');
    expect((await db.query('Users')).single['defoperac'], 29);
    expect((await db.query('device_journal_queue')).single['seq'], 88);
    final session = {
      'token': 'v' * 43,
      'expires':
          DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch,
      'user': {'ID': 7, 'NIK': 'fixture', 'FIO': 'Fixture'}
    };
    await vault.invokeMethod(
        'write', {'slot': 'active', 'value': jsonEncode(session)});
    await db.close();
    db = await tehhclass.initbd();
    expect(FactoryApi.actor, 7);
    expect(FactoryApi.sessionToken, session['token']);
    await db.delete('Users');
    await FactoryApi.signOut();
    await FactoryApi.flushRevocation();
    expect(await vault.invokeMethod<String>('read', 'active'), isNull);
    expect(
        await vault.invokeMethod<String>('read', 'retired'), session['token']);
    await vault.invokeMethod('delete', 'retired');
    await db.close();
    db = await tehhclass.initbd();
    expect(tehhclass.user_nik, isEmpty);
    expect(FactoryApi.actor, isNull);
    expect(await FactoryApi.resumeSavedProfile(), isFalse);
    expect((await db.query('device_journal_queue')).single['seq'], 88);
    await db.close();
  }, skip: !const bool.fromEnvironment('GN_ANDROID_FIXTURE'));
}
