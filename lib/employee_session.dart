import 'device_journal.dart';
import 'factory_api.dart';
import 'tehhclass.dart';

class EmployeeSession {
  static Future<void> signIn(String login) async {
    final previous = FactoryApi.user;
    if (previous != null) {
      if ((previous['NIK'] as String).trim().toLowerCase() ==
          login.toLowerCase()) {
        if (await FactoryApi.resumeSavedProfile(confirm: true)) return;
        throw FactoryException(
            FactoryApi.access.value == FactoryAccess.identityMismatch
                ? 'Сервер не подтвердил сотрудника. Проверьте логин.'
                : 'Для входа подключитесь к Wi-Fi фабрики.');
      }
    }

    await FactoryApi.signIn(login, replaceInactive: previous != null);
    try {
      final user = FactoryApi.user!;
      final nik = user['NIK'] as String;
      await tehhclass.database.transaction((txn) async {
        final prefs = await txn.query('Users',
            columns: ['defoperac'], where: 'id=?', whereArgs: [user['ID']]);
        await txn.delete('Users');
        await txn.insert('Users', {
          if (prefs.isNotEmpty) 'defoperac': prefs.first['defoperac'],
          for (final key in ['ID', 'NIK', 'USERGROUP', 'FIO', 'MUSERGROUPID'])
            key: user[key],
        });
        if (previous != null) {
          await DeviceJournal.current?.record(txn, 'logout', previous['NIK']);
        }
        await DeviceJournal.current?.record(txn, 'login', nik);
      });
      tehhclass.user_nik = nik;
      tehhclass.user_id = user['ID'];
      tehhclass.FIO = user['FIO'];
      tehhclass.selectedIndex = 4;
    } catch (_) {
      await FactoryApi.signOut();
      rethrow;
    }
  }

  static Future<void> signOut() async {
    final login = tehhclass.user_nik;
    await tehhclass.database.transaction((txn) async {
      final removed = await txn.delete('Users');
      if (removed > 0 && login.isNotEmpty) {
        await DeviceJournal.current?.record(txn, 'logout', login);
      }
    });
    try {
      if (FactoryApi.sessionToken != null) {
        await DeviceJournal.current
            ?.flush()
            .timeout(const Duration(seconds: 3));
      }
    } catch (_) {/* Buffered events remain in SQLite. */}
    tehhclass.user_id = 0;
    tehhclass.user_nik = '';
    tehhclass.FIO = '';
    await FactoryApi.signOut();
  }
}
