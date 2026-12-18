import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/code_scanner.dart';
import 'package:gnsklad/profile.dart';
import 'package:gnsklad/tehhclass.dart';
import 'package:gnsklad/update_action.dart';
import 'package:gnsklad/update_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _Updates extends UpdateService {
  UpdateRelease? _release;
  int taps = 0;

  @override
  UpdateRelease? get ready => _release;

  void finishDownload() {
    _release = const UpdateRelease('1.0.35', 35);
    notifyListeners();
  }

  @override
  Future<String?> install() async {
    taps++;
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const apk = MethodChannel('gnsklad/apk');
  const permissions = MethodChannel('gnsklad/updates');
  final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('Preparing an update', () {
    late Directory cache;
    late bool allowed, valid, offline;
    late int downloads, permissionRequests, verifications;
    late List<String> opened;
    late String manifest;

    UpdateService createService() => UpdateService(
        cacheDirectory: () async => cache,
        createClient: () => MockClient((request) async {
              if (offline) throw const SocketException('offline');
              if (request.url.path.endsWith('release.json')) {
                return http.Response(manifest, 200);
              }
              downloads++;
              return http.Response.bytes([1, 2, 3], 200);
            }),
        openInstaller: (path) async => opened.add(path));

    setUp(() async {
      PackageInfo.setMockInitialValues(
        appName: 'Склад',
        packageName: 'com.nchauzov.gn.gnsklad',
        version: '1.0.34',
        buildNumber: '34',
        buildSignature: 'test',
      );
      cache = await Directory.systemTemp.createTemp('gnsklad_update_');
      allowed = valid = true;
      offline = false;
      downloads = permissionRequests = verifications = 0;
      opened = [];
      manifest =
          '{"applicationId":"com.nchauzov.gn.gnsklad","version":"1.0.35","build":35}';
      bus.setMockMethodCallHandler(apk, (call) async {
        verifications++;
        if (!valid) throw PlatformException(code: 'invalid_apk');
        return 35;
      });
      bus.setMockMethodCallHandler(permissions, (call) async {
        permissionRequests++;
        return allowed;
      });
    });

    tearDown(() async {
      bus.setMockMethodCallHandler(apk, null);
      bus.setMockMethodCallHandler(permissions, null);
      await cache.delete(recursive: true);
    });

    test(
        'only advertises a verified APK, never auto-installs or downloads twice',
        () async {
      final service = createService();
      final checking = Completer<MethodCall>();
      final verified = Completer<int>();
      bus.setMockMethodCallHandler(apk, (call) async {
        checking.complete(call);
        return verified.future;
      });
      final check = service.checkForUpdate();
      final call = await checking.future;
      expect(call.method, 'validateApk');
      expect(call.arguments['build'], 35);
      expect(call.arguments['version'], '1.0.35');
      final pending = File(call.arguments['path']);
      expect(await pending.readAsBytes(), [1, 2, 3]);
      expect(service.ready, isNull);
      await service.install();
      await service.checkForUpdate(force: true);
      expect(downloads, 1);
      verified.complete(35);
      await check;
      expect(await pending.exists(), isFalse);
      expect(service.ready?.build, 35);
      await service.checkForUpdate(force: true);
      expect(downloads, 1);
      expect(permissionRequests, 0);
      expect(opened, isEmpty);
    });

    test('revalidates cached release offline, retries after permission denial',
        () async {
      await createService().checkForUpdate();
      offline = true;
      final restarted = createService();
      await restarted.checkForUpdate();
      expect(restarted.ready?.version, '1.0.35');
      expect(verifications, 2);
      allowed = false;
      expect(await restarted.install(), contains('Разрешите'));
      expect(opened, isEmpty);
      expect(restarted.ready, isNotNull);
      allowed = true;
      await Future.wait([restarted.install(), restarted.install()]);
      expect(verifications, 3);
      expect(permissionRequests, 2);
      expect(downloads, 1);
      expect(opened.single, endsWith('1.0.35-35.apk'));
      expect(await File(opened.single).readAsBytes(), [1, 2, 3]);
    });

    test('rejects invalid files both before showing and before installing',
        () async {
      final service = createService();
      valid = false;
      await service.checkForUpdate();
      expect(service.ready, isNull);
      expect(await cache.list(recursive: true).where((f) => f is File).isEmpty,
          isTrue);
      valid = true;
      await service.checkForUpdate(force: true);
      expect(service.ready, isNotNull);
      valid = false;
      expect(await service.install(), contains('заново'));
      expect(service.ready, isNull);
      expect(opened, isEmpty);
      valid = true;
      await service.checkForUpdate();
      expect(downloads, 3);
      expect(service.ready?.build, 35);
    });

    test('removes partial and already installed packages without prompting',
        () async {
      final dir = await cache.createTemp('staging-');
      final folder = await dir.rename('${cache.path}/sklad-updates');
      for (final name in ['pending.apk', '1.0.34-34.apk']) {
        await File('${folder.path}/$name').writeAsBytes([1]);
      }
      manifest =
          '{"applicationId":"com.nchauzov.gn.gnsklad","version":"1.0.34","build":34}';
      final service = createService();
      await service.checkForUpdate();
      expect(service.ready, isNull);
      expect(downloads, 0);
      expect(permissionRequests, 0);
      expect(await folder.list().isEmpty, isTrue);
    });
  });

  testWidgets('update appears left of scan without interrupting work',
      (tester) async {
    tester.view.physicalSize = const Size(320, 533);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = _Updates();
    var scans = 0;
    const title = 'Раскрой керамики + стекло';
    await tester.pumpWidget(MaterialApp(
      home: UpdateScope(
        notifier: service,
        child: Scaffold(
          appBar: AppBar(
            title:
                const Text(title, maxLines: 2, style: TextStyle(fontSize: 18)),
            actions: [ScanButton(onPressed: () => scans++)],
          ),
          body: const TextField(),
        ),
      ),
    ));
    final update = find.byIcon(Icons.system_update_rounded);
    final scan = find.byTooltip('Сканировать код');
    expect(update, findsNothing);
    await tester.tap(scan);
    await tester.enterText(find.byType(TextField), '123456');
    service.finishDownload();
    await tester.pumpAndSettle();
    expect(find.text('123456'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    expect(find.text(title), findsOneWidget);
    expect(find.text('Обновить'), findsNothing);
    expect(find.byTooltip('Обновить «Склад» до 1.0.35'), findsOneWidget);
    expect(tester.getCenter(update).dx, lessThan(tester.getCenter(scan).dx));
    await tester.tap(scan);
    expect(scans, 2);
    expect(service.taps, 0);
    await tester.tap(update);
    expect(service.taps, 1);
    tester.view.physicalSize = const Size(600, 800);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Обновить'));
    expect(service.taps, 2);
  });

  testWidgets('menu keeps update and logout accessible on a small terminal',
      (tester) async {
    tester.view.physicalSize = const Size(320, 533);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tehhclass.user_nik = 'operator';
    tehhclass.FIO = 'Сотрудник с очень длинным именем и фамилией';
    final service = _Updates()..finishDownload();
    await tester.pumpWidget(MaterialApp(
      home: UpdateScope(
        notifier: service,
        child: ProfilePage(onOpenSection: (_) {}, onConfigureNavigation: () {}),
      ),
    ));
    expect(find.byTooltip('Выход'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.system_update_rounded));
    expect(service.taps, 1);
  });
}
