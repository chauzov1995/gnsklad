import 'factory_api.dart';
import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import 'package:gnsklad/fotosklad.dart';
import 'package:gnsklad/postavshikir.dart';
import 'package:gnsklad/profile.dart';
import 'package:gnsklad/tars.dart';
import 'package:gnsklad/tehhclass.dart';
import 'package:gnsklad/update_service.dart';

import 'brak.dart';
import 'internal_defects.dart';
import 'device_journal.dart';
import 'defect_photos.dart';
import 'supplier_documents.dart';
import 'warehouse_photos.dart';
import 'OrderOperationPage.dart';
import 'navigation_settings.dart';

int sdkver = 21;
late List<CameraDescription> _cameras;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Obtain a list of the available cameras on the device.
  _cameras = await availableCameras();
  tehhclass.database = await tehhclass.initbd(); //инициализируем бд
  await DeviceJournal.start(tehhclass.database);
  await WarehouseQueue.start();
  await DefectPhotos.start();
  await SupplierQueue.start();
  runApp(MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({Key? key}) : super(key: key);

  // This widget is the root of your application.
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'SKLAD',
      theme: ThemeData(
        // This is the theme of your application.
        //
        // Try running your application with "flutter run". You'll see the
        // application has a blue toolbar. Then, without quitting the app, try
        // changing the primarySwatch below to Colors.green and then invoke
        // "hot reload" (press "r" in the console where you ran "flutter run",
        // or simply save your changes to "hot reload" in a Flutter IDE).
        // Notice that the counter didn't reset back to zero; the application
        // is not restarted.
        primarySwatch: Colors.blue,
        bottomNavigationBarTheme: const BottomNavigationBarThemeData(
          selectedItemColor: Color(0xFFFF283D),
        ),
      ),
      home: MyHomePage(title: 'Склад: Поставщики'),
    );
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({Key? key, required this.title}) : super(key: key);

  final String title;

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> with WidgetsBindingObserver {
  final UpdateService updateService = UpdateService();
  Timer? _journalRetry;

  void _syncJournal() {
    unawaited(FactoryApi.resumeSavedProfile());
    unawaited(FactoryApi.flushRevocation());
    final journal = DeviceJournal.current;
    if (journal != null) {
      unawaited(journal.flush());
    } else {
      unawaited(DeviceJournal.start(tehhclass.database));
    }
  }

  List<int> _sections = List.of(NavigationPreferences.defaults);
  int _preferencesRequest = 0;

  Future<void> _loadNavigation({bool initial = false}) async {
    final request = ++_preferencesRequest;
    final userId = tehhclass.user_id;
    try {
      final sections = await NavigationPreferences.load(userId);
      if (!mounted || request != _preferencesRequest) return;
      setState(() {
        _sections = sections;
        if (initial) {
          final first = sections.first;
          tehhclass.selectedIndex = tehhclass.user_nik.isEmpty ? 4 : first;
        }
      });
    } catch (_) {
      if (!mounted || request != _preferencesRequest) return;
      setState(() => _sections = List.of(NavigationPreferences.defaults));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось загрузить настройки вкладок')),
      );
    }
  }

  void _onUserChanged() {
    _syncJournal();
    setState(() {
      tehhclass.selectedIndex = 4;
      _sections = List.of(NavigationPreferences.defaults);
    });
    _loadNavigation();
    if (tehhclass.user_nik.isNotEmpty) {
      updateService.checkForUpdate(context, force: true);
    }
  }

  Future<void> _configureNavigation() async {
    final userId = tehhclass.user_id;
    final result = await Navigator.push<List<int>>(
      context,
      MaterialPageRoute(
          builder: (_) => NavigationSettingsPage(
                sections: _sections,
                userId: userId,
              )),
    );
    if (!mounted || result == null || userId != tehhclass.user_id) return;
    ++_preferencesRequest;
    setState(() => _sections = result);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _journalRetry =
        Timer.periodic(const Duration(minutes: 1), (_) => _syncJournal());
    FactoryApi.access.addListener(_accessChanged);
    unawaited(FactoryApi.resumeSavedProfile());
    firstinit();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) updateService.checkForUpdate(context);
    });
    _loadNavigation(initial: true);

//com.android.scanner.broadcast

    // tehhclass.receiver.isListening
  }

  void _accessChanged() {
    if (FactoryApi.access.value == FactoryAccess.ready) {
      WarehouseQueue.instance.kick();
      DefectPhotos.queue.kick();
      SupplierQueue.instance.kick();
      unawaited(DeviceJournal.current?.flush());
    }
  }

  Future<void> firstinit() async {
    await tehhclass.dw.initialize();
    //  await tehhclass.dw.createDefaultProfile(profileName: "gnprof");

    // print('asdasdasdsaasdasdassda');
    //print(  (await tehhclass.dw.requestActiveProfile()).flatMap(transform));

    await tehhclass.receiver.start();

    // await  tehhclass.receiver.stop();
    //await tehhclass.initbd();
  }

  @override
  void dispose() {
    FactoryApi.access.removeListener(_accessChanged);
    _journalRetry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    tehhclass.receiver.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _syncJournal();
      WarehouseQueue.instance.kick();
      DefectPhotos.queue.kick();
      SupplierQueue.instance.kick();
      updateService.checkForUpdate(context);
    }
  }

  void _onItemTapped(int index) {
    if (tehhclass.user_nik.isEmpty) {
      index = 4;
    }

    setState(() {
      tehhclass.selectedIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    // «Брак стекла» занимает около 6 em. Учитываем и вкладку «Меню».
    final tabWidth = MediaQuery.sizeOf(context).width / (_sections.length + 1);
    final labelSize = _sections.contains(glassDefectsSection.id)
        ? (tabWidth / 6).clamp(10.0, 14.0)
        : 14.0;
    return Scaffold(
      body: Column(children: [
        ValueListenableBuilder<FactoryAccess>(
            valueListenable: FactoryApi.access,
            builder: (context, state, _) {
              if (state == FactoryAccess.ready ||
                  state == FactoryAccess.signedOut)
                return const SizedBox.shrink();
              final text = switch (state) {
                FactoryAccess.confirmation =>
                  'Профиль сохранён. Подтвердите доступ в сети фабрики.',
                FactoryAccess.identityMismatch =>
                  'Сервер не подтвердил прежнего сотрудника. Профиль сохранён.',
                _ =>
                  'Профиль сохранён. Для подключения к серверу нужен Wi-Fi фабрики.',
              };
              return Material(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  child: SafeArea(
                      bottom: false,
                      child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(children: [
                            Expanded(child: Text(text)),
                            TextButton(
                                onPressed: () => FactoryApi.resumeSavedProfile(
                                    confirm: true),
                                child: Text(state == FactoryAccess.confirmation
                                    ? 'Подтвердить'
                                    : 'Повторить'))
                          ]))));
            }),
        Expanded(
            child: IndexedStack(
                key: ValueKey(tehhclass.user_id),
                children: <Widget>[
                  tehhclass.user_nik.isEmpty
                      ? const SizedBox.shrink()
                      : postavshikir(_cameras),
                  tehhclass.user_nik.isEmpty
                      ? const SizedBox.shrink()
                      : WarehousePhotosPage(_cameras),
                  tehhclass.user_nik.isEmpty
                      ? const SizedBox.shrink()
                      : tars(
                          active: tehhclass.selectedIndex == 2,
                          userId: tehhclass.user_id),
                  tehhclass.user_nik.isEmpty
                      ? const SizedBox.shrink()
                      : brak(_cameras),
                  profile(
                      onOpenSection: _onItemTapped,
                      onUserChanged: _onUserChanged,
                      onConfigureNavigation: _configureNavigation),
                  if (tehhclass.selectedIndex == 5 &&
                      tehhclass.user_nik.isNotEmpty)
                    KeyedSubtree(
                        key: ValueKey(tehhclass.user_id),
                        child: OrderOperationPage())
                  else
                    const SizedBox.shrink(),
                  if (tehhclass.user_nik.isNotEmpty)
                    InternalDefectsPage(
                      active: tehhclass.selectedIndex == 6,
                      cameras: _cameras,
                    )
                  else
                    const SizedBox.shrink(),
                ],
                index:
                    tehhclass.user_nik.isEmpty ? 4 : tehhclass.selectedIndex)),
      ]),
      bottomNavigationBar: BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        selectedFontSize: labelSize,
        unselectedFontSize: labelSize.clamp(10.0, 12.0),
        items: <BottomNavigationBarItem>[
          for (final id in _sections)
            BottomNavigationBarItem(
              icon: Icon(appSections.firstWhere((s) => s.id == id).icon),
              label: appSections.firstWhere((s) => s.id == id).panelLabel,
            ),
          const BottomNavigationBarItem(
            icon: Icon(Icons.menu),
            label: 'Меню',
          )
        ],
        currentIndex: _sections.contains(tehhclass.selectedIndex)
            ? _sections.indexOf(tehhclass.selectedIndex)
            : _sections.length,
        onTap: (index) =>
            _onItemTapped(index == _sections.length ? 4 : _sections[index]),
      ),
    );
  }
}

class postav {
  int? id;
  String? cod;
  String? name;
  String? inn;

  postav({this.id, this.cod, this.name, this.inn});

  postav.fromJson(Map<String, dynamic> json) {
    id = json['id'];
    cod = json['cod'];
    name = json['name'];
    inn = json['inn'];
  }

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> data = <String, dynamic>{};
    data['id'] = id;
    data['cod'] = cod;
    data['name'] = name;
    data['inn'] = inn;
    return data;
  }
}
