import 'factory_api.dart';
import 'dart:math';

import 'package:flutter/material.dart';

import 'navigation_settings.dart';
import 'device_journal.dart';

import 'package:gnsklad/tehhclass.dart';

// Define a custom Form widget.
class profile extends StatefulWidget {
  final ValueChanged<int>? onOpenSection;
  final VoidCallback? onUserChanged;
  final VoidCallback? onConfigureNavigation;
  profile({this.onOpenSection, this.onUserChanged, this.onConfigureNavigation});

  @override
  _profileState createState() => _profileState();
}

class _profileState extends State<profile> {
  _profileState();

  final TextEditingController _controllert = TextEditingController();

  @override
  void initState() {
    // TODO: implement initState
    super.initState();
    // Случайный цвет при запуске
    avatarColor = getRandomDarkColor();
  }

  @override
  void dispose() {
    _controllert.dispose();
    super.dispose();
  }

  String errtext = '';
  bool _signingIn = false;

  Future<void> _login() async {
    if (_signingIn || FactoryApi.user != null) return;
    setState(() {
      _signingIn = true;
      errtext = '';
    });
    bool newSession = false;
    try {
      await FactoryApi.signIn(_controllert.text);
      newSession = true;
      final user = FactoryApi.user!;
      final login = user['NIK'] as String;
      await tehhclass.database.transaction((txn) async {
        final prefs = await txn.query('Users',
            columns: ['defoperac'], where: 'id=?', whereArgs: [user['ID']]);
        await txn.delete('Users');
        await txn.insert('Users', {
          if (prefs.isNotEmpty) 'defoperac': prefs.first['defoperac'],
          for (final key in ['ID', 'NIK', 'USERGROUP', 'FIO', 'MUSERGROUPID'])
            key: user[key],
        });
        await DeviceJournal.current?.record(txn, 'login', login);
      });
      newSession = false;
      tehhclass.user_nik = login;
      tehhclass.user_id = user['ID'];
      tehhclass.FIO = user['FIO'];
      if (mounted) widget.onUserChanged?.call();
    } catch (e) {
      if (newSession) await FactoryApi.signOut();
      if (mounted) {
        setState(() => errtext = e is FactoryException
            ? e.message
            : 'Не удалось выполнить вход. Повторите попытку в сети фабрики.');
      }
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  Color getRandomDarkColor() {
    final random = Random();
    // Генерируем тёмные, но насыщенные цвета (низкая яркость, разная насыщенность)
    int r = 20 + random.nextInt(100); // 20–120
    int g = 20 + random.nextInt(100);
    int b = 20 + random.nextInt(100);
    return Color.fromARGB(255, r, g, b);
  }

  late Color avatarColor;

  @override
  Widget build(BuildContext context) {
    String userNik = tehhclass.user_nik.isNotEmpty
        ? tehhclass.user_nik
        : "U"; // fallback если пусто
    String firstLetter = userNik.characters.first.toUpperCase();

    return Scaffold(
        backgroundColor: Colors.grey[200],
        appBar: AppBar(
          title: Row(
            children: [
              // Аватар с буквой
              CircleAvatar(
                radius: 22,
                backgroundColor: avatarColor,
                child: Text(
                  firstLetter,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 20,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // Имя и фамилия
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    userNik,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    tehhclass.FIO,
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.grey[600],
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.logout, color: Colors.black),
              tooltip: 'Выход',
              onPressed: _signingIn
                  ? null
                  : () async {
                      if (_signingIn) return;
                      setState(() => _signingIn = true);
                      final login = tehhclass.user_nik;
                      try {
                        await tehhclass.database.transaction((txn) async {
                          final removed = await txn.delete('Users');
                          if (removed > 0 && login.isNotEmpty) {
                            await DeviceJournal.current
                                ?.record(txn, 'logout', login);
                          }
                        });
                        try {
                          if (FactoryApi.sessionToken != null)
                            await DeviceJournal.current
                                ?.flush()
                                .timeout(const Duration(seconds: 3));
                        } catch (_) {/* Buffered events remain in SQLite. */}
                        await FactoryApi.signOut();
                        if (!mounted) return;
                        tehhclass.user_id = 0;
                        tehhclass.user_nik = '';
                        tehhclass.FIO = '';
                        setState(() {});
                        widget.onUserChanged?.call();
                      } finally {
                        if (mounted) setState(() => _signingIn = false);
                      }
                    },
            ),
          ],
        ),
        body: Container(
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.only(top: 10),
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(32),
              topRight: Radius.circular(32),
            ),
          ),
          child: ListView(
            children: [
              tehhclass.user_nik == ''
                  ? AlertDialog(
                      title: const Text('Ваш логин'),
                      content: SingleChildScrollView(
                        child: ListBody(
                          children: <Widget>[
                            TextField(
                                controller: _controllert,
                                decoration: InputDecoration(
                                  border: OutlineInputBorder(),
                                )),
                            errtext == ''
                                ? Container()
                                : Text(
                                    errtext,
                                    style: TextStyle(color: Colors.red),
                                  )
                          ],
                        ),
                      ),
                      actions: <Widget>[
                        TextButton(
                          child: const Text('ВХОД'),
                          onPressed: _signingIn ? null : _login,
                        ),
                      ],
                    )
                  : Container(
                      child: Column(
                        children: [
                          for (final section in appSections)
                            ListTile(
                              leading: Icon(section.icon,
                                  color: Theme.of(context).colorScheme.primary),
                              title: Text(section.label),
                              onTap: () =>
                                  widget.onOpenSection?.call(section.id),
                            ),
                          const Divider(),
                          ListTile(
                            leading: const Icon(Icons.tune),
                            title: const Text('Настройка вкладок'),
                            subtitle: const Text(
                                'Выбор и порядок функций на нижней панели'),
                            onTap: widget.onConfigureNavigation,
                          ),
                          // const Divider(),
/*
                  // Озвучка числа 1349
                  ListTile(
                    leading: const Icon(Icons.record_voice_over, size: 28, color: Colors.green),
                    title: const Text(
                      'Сказать 1349',
                      style: TextStyle(fontSize: 18),
                    ),
                    onTap: () {
                      tehhclass.say("1349");
                    },
                  ),
*/
                        ],
                      ),
                    )
            ],
          ),
        ));
  }
}
