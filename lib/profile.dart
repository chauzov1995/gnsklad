import 'dart:math';

import 'package:flutter/material.dart';

import 'employee_session.dart';
import 'navigation_settings.dart';
import 'tehhclass.dart';
import 'update_action.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage(
      {super.key,
      required this.onOpenSection,
      required this.onConfigureNavigation});

  final ValueChanged<int> onOpenSection;
  final VoidCallback onConfigureNavigation;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  bool _signingOut = false;
  late final Color avatarColor = getRandomDarkColor();

  Future<void> _signOut() async {
    if (_signingOut) return;
    setState(() => _signingOut = true);
    try {
      await EmployeeSession.signOut();
    } finally {
      if (mounted) setState(() => _signingOut = false);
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

  @override
  Widget build(BuildContext context) {
    final userNik = tehhclass.user_nik;
    final firstLetter = userNik.characters.first.toUpperCase();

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
              Expanded(
                  child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    userNik,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    tehhclass.FIO,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.grey[600],
                    ),
                  ),
                ],
              )),
            ],
          ),
          actions: [
            const UpdateAction(),
            IconButton(
              icon: const Icon(Icons.logout, color: Colors.black),
              tooltip: 'Выход',
              onPressed: _signingOut ? null : _signOut,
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
          child: Material(
            type: MaterialType.transparency,
            child: ListView(
              children: [
                for (final section in appSections)
                  ListTile(
                    leading: Icon(section.icon,
                        color: Theme.of(context).colorScheme.primary),
                    title: Text(section.label),
                    onTap: () => widget.onOpenSection(section.id),
                  ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.tune),
                  title: const Text('Настройка вкладок'),
                  subtitle:
                      const Text('Выбор и порядок функций на нижней панели'),
                  onTap: widget.onConfigureNavigation,
                ),
              ],
            ),
          ),
        ));
  }
}
