import 'factory_api.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:sqflite/sqflite.dart';

import 'warehouse_photos.dart';

typedef JournalSender = Future<Map<String, dynamic>> Function(
    Map<String, Object?> event);

class DeviceJournal {
  DeviceJournal(this.db, this.installation, this.model, this.version,
      this.build, this.send);

  final Database db;
  final String installation, model, version;
  final int build;
  final JournalSender send;
  static DeviceJournal? current;
  static Future<void>? _starting;
  Future<void>? _sending;

  static Future<void> start(Database db) =>
      _starting ??= _start(db).whenComplete(() => _starting = null);

  static Future<void> _start(Database db) async {
    if (current != null) return;
    try {
      final identity = await const MethodChannel('gnsklad/device-journal')
          .invokeMapMethod<String, String>('identity');
      final app = await PackageInfo.fromPlatform();
      final journal = DeviceJournal(
          db,
          identity!['installation']!,
          identity['model']!,
          app.version,
          int.parse(app.buildNumber),
          sendEvent);
      await journal.initialize(
          currentLogin: FactoryApi.user?['NIK'] as String? ?? '');
      current = journal;
      unawaited(journal.flush());
    } catch (_) {
      debugPrint('Журнал устройств: не удалось открыть локальную очередь');
    }
  }

  Future<void> initialize({String? currentLogin}) async {
    await db.transaction((txn) async {
      await txn.execute('''CREATE TABLE IF NOT EXISTS device_journal_queue (
        seq INTEGER PRIMARY KEY AUTOINCREMENT, installation TEXT NOT NULL,
        model TEXT NOT NULL, version TEXT NOT NULL, build INTEGER NOT NULL,
        kind TEXT NOT NULL, login TEXT, occurredAt INTEGER NOT NULL)''');
      final users = currentLogin == null
          ? await txn.query('Users', columns: ['NIK'], limit: 1)
          : const [];
      await record(txn, 'launch',
          currentLogin ?? (users.isEmpty ? '' : users.first['NIK'] as String));
    });
  }

  // Called inside the same SQLite transaction that changes the Users row.
  Future<void> record(DatabaseExecutor txn, String kind, String login) async {
    await txn.insert('device_journal_queue', {
      'installation': installation,
      'model': model,
      'version': version,
      'build': build,
      'kind': kind,
      'login': login.isEmpty ? null : login,
      'occurredAt': DateTime.now().millisecondsSinceEpoch,
    });
  }

  static Future<Map<String, dynamic>> sendEvent(
      Map<String, Object?> event) async {
    final bytes = await PhotoApi.request('/v1/device-events',
        method: 'POST',
        jsonBody: event,
        maxResponseBytes: 1024,
        deadline: const Duration(seconds: 12));
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  }

  Future<void> flush() =>
      _sending ??= _drain().whenComplete(() => _sending = null);

  Future<void> _drain() async {
    try {
      while (true) {
        final rows =
            await db.query('device_journal_queue', orderBy: 'seq', limit: 32);
        if (rows.isEmpty) return;
        for (final row in rows) {
          final ack = await send(row);
          if (ack['installation'] != row['installation'] ||
              ack['seq'] != row['seq']) {
            return;
          }
          await db.delete('device_journal_queue',
              where: 'seq = ?', whereArgs: [row['seq']]);
        }
      }
    } catch (_) {
      // A lost response, an older service or a LAN outage leaves the row pending.
      debugPrint('Журнал устройств: отправка отложена');
    }
  }
}
