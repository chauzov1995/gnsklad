import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';

import 'navigation_settings.dart';
import 'device_journal.dart';

import 'package:gnsklad/tehhclass.dart';
import 'package:gnsklad/gn_api_config.dart';
import 'package:http/http.dart' as http;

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
    if (_signingIn) return;
    setState(() {
      _signingIn = true;
      errtext = '';
    });
    try {
      final response = await http.get(
        Uri.parse(apiUrl).replace(queryParameters: {
          'endpoint': 'getuser',
          'nik': _controllert.text,
        }),
        headers: {'X-GN-Api-Key': apiKey},
      );
      if (response.statusCode != 200) throw const FormatException();
      final users = jsonDecode(response.body) as List;
      if (!mounted) return;
      if (users.isEmpty) {
        setState(() => errtext = 'Пользователь не найден');
        return;
      }
      final user = users.first as Map<String, dynamic>;
      final login = user['NIK'] as String;
      await tehhclass.database.transaction((txn) async {
        await txn.insert('Users', {
          for (final key in [
            'ID',
            'NIK',
            'USERGROUP',
            'FIO',
            'MUSERGROUPID',
            'USERPASSWORD'
          ])
            key: user[key],
        });
        await DeviceJournal.current?.record(txn, 'login', login);
      });
      tehhclass.user_nik = login;
      tehhclass.user_id = user['ID'];
      tehhclass.FIO = user['FIO'];
      tehhclass.user_pass = user['USERPASSWORD'];
      if (mounted) widget.onUserChanged?.call();
    } catch (_) {
      if (mounted) {
        setState(
            () => errtext = 'Не удалось выполнить вход. Повторите попытку.');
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
                      final login = tehhclass.user_nik;
                      await tehhclass.database.transaction((txn) async {
                        final removed = await txn.delete('Users');
                        if (removed > 0 && login.isNotEmpty) {
                          await DeviceJournal.current
                              ?.record(txn, 'logout', login);
                        }
                      });
                      if (!mounted) return;
                      tehhclass.user_id = 0;
                      tehhclass.user_nik = '';
                      tehhclass.user_pass = '';
                      tehhclass.FIO = '';
                      setState(() {});
                      widget.onUserChanged?.call();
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
                              leading: Icon(section.icon, color: Colors.blue),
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
