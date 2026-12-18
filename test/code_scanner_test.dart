import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/OrderOperationPage.dart';
import 'package:gnsklad/brak.dart';
import 'package:gnsklad/camera_screen_sklad.dart';
import 'package:gnsklad/code_scanner.dart';
import 'package:gnsklad/fotosklad.dart';
import 'package:gnsklad/internal_defects.dart';
import 'package:gnsklad/main.dart' show MyApp;
import 'package:gnsklad/navigation_settings.dart';
import 'package:gnsklad/postavshikir.dart';
import 'package:gnsklad/supplier_documents.dart';
import 'package:gnsklad/tars.dart';
import 'package:gnsklad/tehhclass.dart';
import 'package:gnsklad/warehouse_photos.dart';
import 'package:http/http.dart' as http;
import 'package:qr_code_scanner_plus/qr_code_scanner_plus.dart';

// Drive the plugin's Android channel so these tests exercise the real scanner
// route, including the native format list, without using a camera or Firebird.
class _Camera {
  final _bus =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late MethodChannel _channel;
  int resumeCalls = 0;
  late List formats;
  late Size frame;

  _Camera() {
    _bus.setMockMethodCallHandler(
        const MethodChannel('channels/scan'), (_) async => null);
    _bus.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
      if (call.method == 'resize') return call.arguments;
      if (call.method != 'create') return null;
      final id = call.arguments['id'] as int;
      _channel = MethodChannel('net.touchcapture.qr.flutterqrplus/qrview_$id');
      _bus.setMockMethodCallHandler(_channel, (call) async {
        if (call.method == 'resumeCamera') resumeCalls++;
        if (call.method == 'startScan') formats = call.arguments as List;
        if (call.method == 'changeScanArea') {
          frame = Size(call.arguments['scanAreaWidth'],
              call.arguments['scanAreaHeight']);
        }
        return null;
      });
      return id;
    });
  }

  Future<void> permission(bool granted) async {
    await _bus.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(MethodCall('onPermissionSet', granted)),
        (_) {});
  }

  Future<void> read(String format, String code) async {
    await _bus.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(
            MethodCall('onRecognizeQR', {'type': format, 'code': code})),
        (_) {});
  }

  Future<void> zebra(String code) async {
    await _bus.handlePlatformMessage(
        'channels/scan',
        const StandardMethodCodec().encodeSuccessEnvelope(jsonEncode({
          'EVENT_NAME': 'SCAN_RESULT',
          'scanData': code,
          'labelType': 'LABEL-TYPE-CODE128',
          'source': 'scanner',
        })),
        (_) {});
  }
}

class _Suppliers extends SupplierQueue {
  _Suppliers() : super(Directory('unused'));
  @override
  Future<List<SupplierJob>> jobs({int? supplierId}) async => [];
  @override
  Future<void> refreshCatalog() async {}
  @override
  Future<List<Map<String, dynamic>>> cachedCatalog() async => [
        {'id': 1, 'name': 'Поставщик А', 'inn': '1234567890'},
        {'id': 2, 'name': 'Поставщик Б', 'inn': '9876543210'},
      ];
}

class _Photos extends WarehouseQueue {
  _Photos() : super(Directory('unused'));
  @override
  Future<List<PhotoJob>> jobs({String? order}) async => [];
}

void main() {
  const handoff = MethodChannel('gnsklad/camera');
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(handoff, (call) async {
      expect(call.method, 'releasePhotos');
      return null;
    });
  });

  test('intent values keep leading zeroes and tolerate terminal suffixes', () {
    expect(broadcastCode({'value': ' 001234\r\n'}), '001234');
    expect(broadcastCode({'scandata': 3000000123}), '3000000123');
    expect(broadcastCode({'SCAN_BARCODE1': 12000001}), '12000001');
    expect(broadcastCode({'SCAN_BARCODE1': '', 'value': '01234'}), '01234');
    expect(broadcastCode({'value': false}), isNull);
    expect(broadcastCode(null), isNull);
  });

  test('order filters reject part IDs, packaging and malformed labels', () {
    expect(validateOrderCode('128371'), isNull);
    expect(validateOrderCode('00123'), isNull);
    for (final code in ['3000000123', '12000001', '123', '12x345', '00000']) {
      expect(validateOrderCode(code), isNotNull);
    }
  });

  test('glass labels require the original order and article together', () {
    expect(parseGlassCode('{"number":"03_128371_2","article":" SZ4B_123 "}'),
        (order: '128371', article: 'SZ4B_123'));
    for (final text in [
      '3000000001',
      'not JSON',
      '[]',
      'null',
      '{"number":"03_128371"}',
      '{"number":123456,"article":"X"}',
      '{"number":"03_123","article":"X"}',
      '{"number":"03_128371","article":" "}',
      '{"number":"03_128371","article":"X\nY"}',
      '{"number":"03_128371","article":12}',
    ]) {
      expect(parseGlassCode(text), isNull, reason: text);
    }
  });

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Сканировать код'));
    await tester.pumpAndSettle();
    expect(find.byType(QRView), findsOneWidget);
  }

  testWidgets('supplier search accepts a known INN and rejects unknown labels',
      (tester) async {
    final camera = _Camera();
    tehhclass.selectedIndex = 0;
    SupplierQueue.instance = _Suppliers();
    await tester.pumpWidget(const MaterialApp(home: postavshikir([])));
    await tester.pumpAndSettle();
    await open(tester);
    await camera.read('QR_CODE', '3000000001');
    await tester.pumpAndSettle();
    expect(find.textContaining('Поставщик не найден'), findsOneWidget);
    await camera.read('CODE_128', '1234567890');
    await tester.pumpAndSettle();
    expect(find.text('Поставщик А'), findsOneWidget);
    expect(find.text('Поставщик Б'), findsNothing);
  });

  Future<List<String>> showCutting(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tehhclass.selectedIndex = cuttingSection.id;
    addTearDown(() => tehhclass.selectedIndex = 0);
    WarehouseQueue.instance = _Photos();
    WarehouseQueue.cutting = _Photos();
    final requests = <String>[];
    final transport = PhotoApi.transport;
    addTearDown(() => PhotoApi.transport = transport);
    PhotoApi.transport = (path,
        {method = 'GET',
        file,
        jsonBody,
        contentType,
        limit = 8192,
        deadline = const Duration(seconds: 30),
        expectedToken}) async {
      requests.add('$method $path');
      return http.Response('[]', 200);
    };
    await tester.pumpWidget(MaterialApp(
        theme: MyApp.theme, home: const WarehousePhotosPage.cutting([])));
    await tester.pumpAndSettle();
    expect(find.text('Раскрой керамики + стекло'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Добавить фото'), findsNothing);
    return requests;
  }

  testWidgets('cutting validates manual orders and resets photos on edit',
      (tester) async {
    _Camera();
    final requests = await showCutting(tester);
    final field = find.byType(TextField);
    final search = find.byTooltip('Открыть заказ');
    for (final invalid in ['123', '000000', '3000000001', '03_128371']) {
      await tester.enterText(field, invalid);
      await tester.tap(search);
      await tester.pumpAndSettle();
      expect(find.text(validateOrderCode(invalid)!), findsOneWidget);
      expect(find.text('Добавить фото'), findsNothing);
      expect(requests, isEmpty);
    }

    await tester.enterText(field, '00123');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(requests, ['GET /v1/warehouse/00123/cutting-photos']);
    expect(find.text('Заказ № 00123'), findsOneWidget);
    final label = tester.element(find.text('Добавить фото'));
    expect(DefaultTextStyle.of(label).style.color, Colors.white);
    final icon = tester.element(find.byIcon(Icons.add_a_photo_outlined));
    expect(IconTheme.of(icon).color, Colors.white);

    await tester.tap(find.byTooltip('Изменить номер заказа'));
    await tester.pumpAndSettle();
    expect(find.text('Добавить фото'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, '00123');
    await tester.enterText(field, '126433');
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(find.text('Заказ № 126433'), findsOneWidget);
    expect(requests.last, 'GET /v1/warehouse/126433/cutting-photos');
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.text('Добавить фото'));
    await tester.pumpAndSettle();
    final page =
        tester.widget<camera_screen_sklad>(find.byType(camera_screen_sklad));
    expect(page.name, '126433');
    expect(page.photoQueue, same(WarehouseQueue.cutting));
    expect(tester.takeException(), isNull);
  });

  testWidgets('cutting scans bind the photo camera to the selected order only',
      (tester) async {
    final camera = _Camera();
    final requests = await showCutting(tester);
    await open(tester);
    await camera.read('QR_CODE', '3000000001');
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.byType(QRView), findsOneWidget);
    await camera.read('CODE_128', '128371');
    await tester.pumpAndSettle();
    expect(requests, ['GET /v1/warehouse/128371/cutting-photos']);
    expect(find.text('Заказ № 128371'), findsOneWidget);
    await tester.tap(find.text('Добавить фото'));
    await tester.pumpAndSettle();
    final page =
        tester.widget<camera_screen_sklad>(find.byType(camera_screen_sklad));
    expect(page.name, '128371');
    expect(page.photoQueue, same(WarehouseQueue.cutting));
    expect(page.brak, isFalse);
    expect(page.politon, 0);
    expect(find.byIcon(Icons.photo_library), findsOneWidget);
    await camera.zebra('126433');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Заказ № 128371'), findsOneWidget);
    expect(requests, everyElement('GET /v1/warehouse/128371/cutting-photos'));
    await camera.zebra('126433');
    await tester.pumpAndSettle();
    expect(find.text('Заказ № 126433'), findsOneWidget);
    expect(requests.last, 'GET /v1/warehouse/126433/cutting-photos');
    expect(tester.takeException(), isNull);
  });

  testWidgets('scanner waits for photo camera release and can be restarted',
      (tester) async {
    final camera = _Camera();
    final requests = await showCutting(tester);
    final closing = Completer<void>();
    var prepares = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(handoff, (call) async {
      expect(call.method, 'releasePhotos');
      if (++prepares == 1) {
        await closing.future;
        throw PlatformException(code: 'busy');
      }
      return null;
    });
    await tester.tap(find.byTooltip('Сканировать код'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(QRView), findsNothing);
    closing.complete();
    await tester.pumpAndSettle();
    expect(find.byType(QRView), findsNothing);
    await tester.tap(find.text('Камера занята. Повторить'));
    await tester.pumpAndSettle();
    expect(find.byType(QRView), findsOneWidget);
    final first = camera._channel.name;
    await tester.tap(find.byTooltip('Перезапустить камеру'));
    await tester.pumpAndSettle();
    expect(prepares, 3);
    expect(find.byType(QRView), findsOneWidget);
    expect(camera._channel.name, isNot(first));
    await camera.read('CODE_128', '128371');
    await tester.pumpAndSettle();
    expect(requests, ['GET /v1/warehouse/128371/cutting-photos']);
  });

  testWidgets('hardware scanner still works while the photo camera is closing',
      (tester) async {
    final camera = _Camera();
    final requests = await showCutting(tester);
    final closing = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(handoff, (_) => closing.future);
    await tester.tap(find.byTooltip('Сканировать код'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await camera.zebra('128371');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    closing.complete();
    await tester.pumpAndSettle();
    expect(find.byType(QRView), findsNothing);
    expect(requests, ['GET /v1/warehouse/128371/cutting-photos']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'preview recovery is bounded and respects lifecycle and permission',
      (tester) async {
    final camera = _Camera();
    await showCutting(tester);
    await open(tester);
    await camera.permission(false);
    await tester.pump(const Duration(seconds: 7));
    expect(camera.resumeCalls, 0);
    await camera.permission(true);
    await tester.pump(const Duration(seconds: 10));
    expect(camera.resumeCalls, 2);
    await tester.pump(const Duration(seconds: 10));
    expect(camera.resumeCalls, 2);
    final transition = tester.binding.handleAppLifecycleStateChanged;
    void pause() {
      transition(AppLifecycleState.inactive);
      transition(AppLifecycleState.hidden);
      transition(AppLifecycleState.paused);
    }

    void resume() {
      transition(AppLifecycleState.hidden);
      transition(AppLifecycleState.inactive);
      transition(AppLifecycleState.resumed);
    }

    pause();
    resume();
    await tester.pump(const Duration(seconds: 3));
    expect(camera.resumeCalls, 3);
    pause();
    await tester.pump(const Duration(seconds: 6));
    expect(camera.resumeCalls, 3);
    resume();
    await camera.read('QR_CODE', '12345');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 7));
    expect(camera.resumeCalls, 3);
    expect(find.text('Заказ № 12345'), findsOneWidget);
  });

  testWidgets('order scans only reach the active tab and never submit a batch',
      (tester) async {
    final camera = _Camera();
    WarehouseQueue.instance = _Photos();
    addTearDown(() => tehhclass.selectedIndex = 0);
    Future<void> show(int tab) async {
      tehhclass.selectedIndex = tab;
      await tester.pumpWidget(MaterialApp(
        home: IndexedStack(
          index: tab == 1 ? 0 : 1,
          children: [const WarehousePhotosPage([]), OrderOperationPage()],
        ),
      ));
      await tester.pumpAndSettle();
    }

    await show(1);
    await open(tester);
    await camera.read('QR_CODE', '128371');
    await tester.pumpAndSettle();
    expect(find.text('128371'), findsOneWidget);
    await show(5);
    expect(find.text('128371'), findsNothing);
    await open(tester);
    await camera.read('CODE_128', '3000000123');
    await tester.pumpAndSettle();
    expect(find.byType(QRView), findsOneWidget);
    await camera.read('CODE_128', '126433');
    await tester.pumpAndSettle();
    expect(find.text('126433'), findsOneWidget);
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull);
    await camera.zebra('128410');
    await tester.pumpAndSettle();
    expect(find.text('128410'), findsOneWidget);
    await show(1);
    expect(find.text('128371'), findsOneWidget);
  });

  for (final format in ['CODE_128', 'QR_CODE']) {
    testWidgets('part via $format after wrong label, with duplicate frame',
        (tester) async {
      final camera = _Camera();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 480);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final paths = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: InternalDefectsPage(
          active: true,
          cameras: const [],
          fetch: (path) async {
            paths.add(path);
            return [
              {'ID': 123, 'CUSTOMID': 128371, 'NAME': 'Полка'}
            ];
          },
        ),
      ));
      await open(tester);
      expect(
          camera.formats,
          containsAll([
            BarcodeFormat.qrcode.index,
            BarcodeFormat.code128.index,
            BarcodeFormat.code39.index,
            BarcodeFormat.ean13.index,
          ]));
      expect(camera.frame.width, greaterThan(camera.frame.height));
      expect(camera.frame.width, greaterThan(250));
      await camera.read('QR_CODE', '{"number":"03_128371","article":"A"}');
      await tester.pumpAndSettle();
      expect(find.textContaining('Проверьте этикетку'), findsOneWidget);
      expect(find.byType(QRView), findsOneWidget);
      expect(paths, isEmpty);
      await camera.read(format, ' 3000000123\r\n');
      await camera.read(format, '3000000123');
      await tester.pumpAndSettle();
      expect(paths, ['/v2/internal-defects/details?id=123']);
      expect(find.text('Полка'), findsOneWidget);
      expect(find.byType(QRView), findsNothing);
    });
  }

  testWidgets('camera preserves tara selection and accepts either scan order',
      (tester) async {
    final camera = _Camera();
    final writes = <(int, int)>[];
    await tester.pumpWidget(MaterialApp(
      home: tars(
        loadCatalog: () async => {1: 'А', 2: 'Б'},
        sendAssignment: (package, container) async {
          writes.add((package, container));
          return http.Response(
              '[{"ID":$package,"MAGAZINE_ID":128371,"CONCATENATION":"U"}]',
              200);
        },
      ),
    ));
    await tester.pumpAndSettle();
    await camera.zebra('1500000001');
    await tester.pumpAndSettle();
    expect(find.text('А'), findsOneWidget);
    await open(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('А'), findsOneWidget);
    await open(tester);
    await camera.read('CODE_128', '12000001');
    await tester.pumpAndSettle();
    expect(writes, [(1, 1)]);
    await tester.tap(find.text('Завершить'));
    await tester.pumpAndSettle();
    await open(tester);
    await camera.read('QR_CODE', '12000002');
    await tester.pumpAndSettle();
    await open(tester);
    await camera.read('CODE_128', '12000003');
    await tester.pumpAndSettle();
    expect(find.byType(QRView), findsOneWidget);
    await camera.read('CODE_128', '1500000999');
    await tester.pumpAndSettle();
    expect(find.byType(QRView), findsOneWidget);
    expect(writes, [(1, 1)]);
    await camera.zebra('1500000002');
    await tester.pumpAndSettle();
    expect(writes, [(1, 1), (2, 2)]);
    expect(find.byType(QRView), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('expired tara selection never receives a camera assignment',
      (tester) async {
    final camera = _Camera();
    var writes = 0;
    await tester.pumpWidget(MaterialApp(
      home: tars(
        loadCatalog: () async => {1: 'А'},
        sendAssignment: (_, __) async {
          writes++;
          return http.Response('[]', 200);
        },
      ),
    ));
    await tester.pumpAndSettle();
    await camera.zebra('1500000001');
    await tester.pumpAndSettle();
    await open(tester);
    await tester.pump(const Duration(seconds: 61));
    await camera.read('CODE_128', '12000001');
    await tester.pumpAndSettle();
    expect(writes, 0);
    expect(find.textContaining('Выбор сброшен'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
