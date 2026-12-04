import 'factory_api.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_broadcasts/flutter_broadcasts.dart';
import 'package:flutter_datawedge/flutter_datawedge.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite/sqlite_api.dart';

class tehhclass {
  static String user_nik = '';
  static int user_id = 0;
  static String FIO = "";
  static late Database database;
  static int selectedIndex = 0;

  static final _audioPlayer = AudioPlayer();

  static FlutterDataWedge dw = FlutterDataWedge();

  static BroadcastReceiver receiver = BroadcastReceiver(
    names: <String>[
      "com.android.scanner.broadcast",
      "android.intent.action.SCANRESULT",
      "nlscan.action.SCANNER_RESULT"
    ],
  );

  static Future<Database> initbd() async {
    const schema =
        "CREATE TABLE Users (id INTEGER PRIMARY KEY, NIK TEXT NOT NULL, USERGROUP TEXT NOT NULL, FIO TEXT NOT NULL, MUSERGROUPID TEXT NOT NULL, defoperac INTEGER NOT NULL DEFAULT 0)";
    database =
        await openDatabase('my_db.db', version: 4, onConfigure: (db) async {
      await db.rawQuery('PRAGMA secure_delete=ON');
    }, onCreate: (db, version) async {
      await db.execute(
          'CREATE TABLE Test (id INTEGER PRIMARY KEY, sort INTEGER NOT NULL DEFAULT 1)');
      await db.execute(schema);
    }, onUpgrade: (db, oldVersion, newVersion) async {
      if (oldVersion < 2) {
        await db.execute(schema);
      } else if (oldVersion < 4) {
        // Keep the profile and preferred operation. Legacy Firebird credentials stay out of the new table.
        await db.execute('ALTER TABLE Users RENAME TO old_users_v3');
        await db.execute(schema);
        final preferred = oldVersion >= 3 ? 'defoperac' : '0';
        await db.execute(
            'INSERT INTO Users SELECT id,NIK,USERGROUP,FIO,MUSERGROUPID,$preferred FROM old_users_v3');
        await db.execute('DROP TABLE old_users_v3');
      }
    });
    await database.execute(
        'CREATE TABLE IF NOT EXISTS pending_defects (draft TEXT PRIMARY KEY, request_id TEXT NOT NULL)');
    // Older releases used the first Users row as the active profile and
    // removed it on explicit logout. Read it without the legacy DB password.
    final rows = await database.query('Users',
        columns: ['id', 'NIK', 'FIO', 'USERGROUP', 'MUSERGROUPID'],
        orderBy: 'id ASC',
        limit: 1);
    final row = rows.isEmpty ? null : rows.first;
    final nik = row?['NIK'] as String?;
    final saved =
        row != null && row['id'] is int && nik != null && nik.trim().isNotEmpty
            ? <String, dynamic>{
                'ID': row['id'],
                'NIK': nik,
                'FIO': row['FIO'] ?? '',
                'USERGROUP': row['USERGROUP'],
                'MUSERGROUPID': row['MUSERGROUPID']
              }
            : null;
    await FactoryApi.restore(saved);
    user_nik = saved?['NIK'] as String? ?? '';
    user_id = saved?['ID'] as int? ?? 0;
    FIO = saved?['FIO'] as String? ?? '';
    return database;
  }

  static Future<void> say(String s) async {
    await _audioPlayer.play(AssetSource('sounds/woman/cells/${s}.mp3'));
  }
}
