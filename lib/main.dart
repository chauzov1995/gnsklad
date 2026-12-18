import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import 'package:gnsklad/fotosklad.dart';
import 'package:gnsklad/postavshikir.dart';
import 'package:gnsklad/profile.dart';
import 'package:gnsklad/tars.dart';
import 'package:gnsklad/tehhclass.dart';
import 'package:gnsklad/update_action.dart';
import 'package:gnsklad/update_service.dart';

import 'brak.dart';
import 'employee_session.dart';
import 'factory_api.dart';
import 'login_page.dart';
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
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  static const _brandColor = Color(0xFFFF283D);
  static final theme = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: _brandColor,
      primary: _brandColor,
      onPrimary: Colors.white,
    ),
  );

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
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

  bool _signingIn = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _journalRetry =
        Timer.periodic(const Duration(minutes: 1), (_) => _syncJournal());
    FactoryApi.access.addListener(_accessChanged);
    unawaited(FactoryApi.resumeSavedProfile());
    if (Platform.isAndroid) unawaited(_startScanner());
  }

  Future<void> _startScanner() async {
    await tehhclass.dw.initialize();
    if (mounted) await tehhclass.receiver.start();
  }

  Future<void> _signIn(String login) async {
    // FactoryApi signals ready before the local profile transaction finishes.
    if (_signingIn) return;
    _signingIn = true;
    try {
      await EmployeeSession.signIn(login);
    } finally {
      _signingIn = false;
      if (mounted) _accessChanged();
    }
  }

  void _accessChanged() {
    if (_signingIn) return;
    setState(() {});
    if (FactoryApi.access.value == FactoryAccess.ready) {
      WarehouseQueue.instance.kick();
      WarehouseQueue.cutting.kick();
      DefectPhotos.queue.kick();
      SupplierQueue.instance.kick();
      unawaited(DeviceJournal.current?.flush());
    }
  }

  @override
  void dispose() {
    FactoryApi.access.removeListener(_accessChanged);
    _journalRetry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) tehhclass.receiver.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _syncJournal();
      WarehouseQueue.instance.kick();
      WarehouseQueue.cutting.kick();
      DefectPhotos.queue.kick();
      SupplierQueue.instance.kick();
    }
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = !_signingIn &&
        FactoryApi.access.value == FactoryAccess.ready &&
        FactoryApi.actor == tehhclass.user_id &&
        tehhclass.user_nik.isNotEmpty;
    return MaterialApp(
      // Replace the entire navigator, including open detail pages and dialogs.
      key: ValueKey<int?>(signedIn ? tehhclass.user_id : null),
      debugShowCheckedModeBanner: false,
      title: 'SKLAD',
      theme: MyApp.theme,
      home: signedIn ? const MyHomePage() : LoginPage(onContinue: _signIn),
    );
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key});

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> with WidgetsBindingObserver {
  // The downloaded package belongs to the device, even after a shift change.
  static final _updates = UpdateService();
  Timer? _updateTimer;
  List<int> _sections = List.of(NavigationPreferences.defaults);
  int _preferencesRequest = 0;

  Future<void> _loadNavigation() async {
    final request = ++_preferencesRequest;
    final userId = tehhclass.user_id;
    try {
      final sections = await NavigationPreferences.load(userId);
      if (!mounted || request != _preferencesRequest) return;
      setState(() {
        _sections = sections;
        if (tehhclass.selectedIndex != 4) {
          tehhclass.selectedIndex = sections.first;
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
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_updates.checkForUpdate());
      });
      _updateTimer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          unawaited(_updates.checkForUpdate());
        }
      });
    }
    _loadNavigation();
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (Platform.isAndroid && state == AppLifecycleState.resumed && mounted) {
      unawaited(_updates.checkForUpdate());
    }
  }

  void _onItemTapped(int index) {
    setState(() => tehhclass.selectedIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    // «Брак стекла» занимает около 6 em. Учитываем и вкладку «Меню».
    final tabWidth = MediaQuery.sizeOf(context).width / (_sections.length + 1);
    final labelSize = _sections.contains(glassDefectsSection.id)
        ? (tabWidth / 6).clamp(10.0, 14.0)
        : 14.0;
    final home = Scaffold(
      body: IndexedStack(
        index: tehhclass.selectedIndex,
        children: [
          postavshikir(_cameras),
          WarehousePhotosPage(_cameras),
          tars(active: tehhclass.selectedIndex == 2, userId: tehhclass.user_id),
          brak(_cameras),
          ProfilePage(
            onOpenSection: _onItemTapped,
            onConfigureNavigation: _configureNavigation,
          ),
          if (tehhclass.selectedIndex == 5)
            OrderOperationPage()
          else
            const SizedBox.shrink(),
          InternalDefectsPage(
            active: tehhclass.selectedIndex == 6,
            cameras: _cameras,
          ),
          if (tehhclass.selectedIndex == cuttingSection.id)
            WarehousePhotosPage.cutting(_cameras)
          else
            const SizedBox.shrink(),
        ],
      ),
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
    return UpdateScope(notifier: _updates, child: home);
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
