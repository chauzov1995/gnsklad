import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/factory_api.dart';
import 'package:gnsklad/internal_defects.dart';
import 'package:gnsklad/navigation_settings.dart';

const _path = '/v2/internal-defects/details';
Map<String, dynamic> part(int id, String name, {int order = 128371}) => {
      'ID': id,
      'CUSTOMID': order,
      'NAME': name,
      'PRIM': id == 23 ? 'Верхняя' : null,
      'POSITIO_LETTER': 'H ',
      'POSITIO': 0,
    };

void main() {
  test('barcode accepts only the open MKONSTR range', () {
    expect(internalDetailId(' 3000000001\r\n'), 1);
    expect(internalDetailId('3999999999'), 999999999);
    for (final s in [
      '3000000000',
      '4000000000',
      '2999999999',
      '123456',
      '3e9',
      '03000000001',
      '3A00000000',
      '3000000001x',
      ''
    ]) {
      expect(internalDetailId(s), isNull, reason: s);
    }
    expect(appSections.singleWhere((s) => s.id == 6).label, 'Внутренние браки');
    expect(NavigationPreferences.normalize([6, 3]), [6, 3]);
    expect(NavigationPreferences.defaults, [0, 1, 2, 3]);
  });

  late StreamController<String> scanner;
  late List<String> paths;
  late Future<dynamic> Function(String) request;
  late Future<int> Function(Map<String, Object>) save;
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized()
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    scanner = StreamController<String>.broadcast();
    paths = [];
    save = (_) async => fail('Unexpected save');
    request = (path) async => switch (path) {
          '$_path?order=128371' => [
              part(21, 'Боковина'),
              part(22, 'Полка'),
              part(23, 'Полка')
            ],
          '$_path?id=21' => [part(21, 'Боковина')],
          '$_path?id=22' => [part(22, 'Полка')],
          _ => [],
        };
  });
  tearDown(() => scanner.close());

  Widget app({bool active = true, int actor = 1}) => MaterialApp(
        home: InternalDefectsPage(
          key: ValueKey(actor),
          cameras: const [],
          active: active,
          submit: (draft) => save(draft),
          scans: scanner.stream,
          fetch: (path) {
            paths.add(path);
            return request(path);
          },
          pickPhotos: () async =>
              [File('fixture-image-1.jpg'), File('fixture-image-2.jpg')],
        ),
      );

  testWidgets(
      'manual lookup on narrow screen, filter by name, keep equal rows distinct',
      (tester) async {
    tester.view.physicalSize = const Size(320, 570);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app());
    expect(find.byTooltip('Сканировать штрихкод'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '12');
    await tester.tap(find.byTooltip('Найти детали'));
    await tester.pump();
    expect(paths, isEmpty);
    await tester.enterText(find.byType(TextField), '128371');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(paths, ['$_path?order=128371']);
    expect(find.text('H_0   ·   Боковина'), findsOneWidget);
    scanner.add('3000000021');
    await tester.enterText(find.byType(TextField).last, 'никого');
    await tester.pumpAndSettle();
    expect(find.text('Нет подходящих деталей'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, ' ПОЛк ');
    await tester.pumpAndSettle();
    expect(find.text('H_0   ·   Полка'), findsNWidgets(2));
    expect(find.text('H_0   ·   Боковина'), findsNothing);
    expect(paths, hasLength(1));
    await tester.tap(find.text('ID 23 · Верхняя'));
    await tester.pumpAndSettle();
    expect(find.text('ID 23'), findsOneWidget);
    expect(find.textContaining('Позиция H_0'), findsOneWidget);
    expect(
        tester
            .widget<TextFormField>(find.byType(TextFormField))
            .controller!
            .text,
        '');
    await tester.enterText(find.byType(TextFormField), '   ');
    await tester.pump();
    expect(find.text('Опишите брак'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.enterText(find.byType(TextFormField), 'Скол');
    await tester.pump();
    expect(find.text('Опишите брак'), findsNothing);
    await tester.drag(find.byType(ListView).first, const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
    expect(find.textContaining('Сотрудник'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'one submit without photos, frozen draft, no employee or processing fields',
      (tester) async {
    final pending = Completer<int>();
    final sent = <Map<String, Object>>[];
    save = (draft) {
      sent.add(draft);
      return pending.future;
    };
    await tester.pumpWidget(app());
    scanner.add('3000000021');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '  Трещина  ');
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Отправить'));
    await tester.tap(find.text('Отправить'));
    await tester.tap(find.text('Отправить'));
    scanner.add('3000000022');
    await tester.pump();
    expect(paths, ['$_path?id=21']);
    expect(sent, [
      {
        'order': 128371,
        'detailId': 21,
        'comment': 'Трещина',
        'repairable': true
      }
    ]);
    expect(
        tester.widget<TextField>(find.byType(TextField).last).readOnly, true);
    expect(find.text('Отправка…'), findsOneWidget);
    pending.complete(81);
    await tester.pumpAndSettle();
    expect(find.text('Брак №81 зарегистрирован'), findsOneWidget);
    expect(find.text('Отправить'), findsNothing);
    await tester.ensureVisible(find.text('Новый брак'));
    await tester.tap(find.text('Новый брак'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('Боковина'), findsNothing);
  });

  testWidgets(
      'failed request keeps local photos and text, no sending against edited order',
      (tester) async {
    await tester.pumpWidget(app());
    scanner.add('3000000021');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Скол');
    await tester.enterText(find.byType(TextField).first, '123456');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.enterText(find.byType(TextField).first, '128371');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить фото'));
    await tester.pumpAndSettle();
    final sent = <Map<String, Object>>[];
    save = (draft) async {
      sent.add(draft);
      if (sent.length == 1) throw const FactoryException('Повторите отправку');
      return 82;
    };
    for (var i = 0; i < 2; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -250));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();
      if (i == 0) expect(find.text('Повторите отправку'), findsOneWidget);
      expect(find.text('Скол'), findsOneWidget);
      expect(find.byType(Image), findsNWidgets(2));
    }
    expect(sent.first, {
      'order': 128371,
      'detailId': 21,
      'comment': 'Скол',
      'repairable': false
    });
    expect(sent.last, sent.first);
    expect(find.text('Брак №82 зарегистрирован'), findsOneWidget);
  });

  testWidgets('camera action handles the scanner route result and cancellation',
      (tester) async {
    await tester.pumpWidget(app());
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await tester.tap(find.byTooltip('Сканировать штрихкод'));
    expect(navigator.canPop(), isTrue);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(paths, isEmpty);
    await tester.tap(find.byTooltip('Сканировать штрихкод'));
    navigator.pop('3000000021');
    await tester.pumpAndSettle();
    expect(paths, ['$_path?id=21']);
    expect(find.text('Боковина'), findsOneWidget);
  });

  testWidgets(
      'hardware scan, keep draft on rescan or failed lookup and confirm changing part',
      (tester) async {
    await tester.pumpWidget(app());
    scanner.add('3000000000');
    await tester.pumpAndSettle();
    expect(paths, isEmpty);
    expect(find.textContaining('Проверьте этикетку'), findsOneWidget);
    scanner.add('3000000021');
    await tester.pumpAndSettle();
    expect(paths, ['$_path?id=21']);
    expect(find.text('Боковина'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'Скол покрытия');
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    scanner.add('3000000021');
    await tester.pumpAndSettle();
    expect(find.text('Сбросить черновик?'), findsNothing);
    scanner.add('3000000099');
    await tester.pumpAndSettle();
    expect(find.textContaining('не найдена'), findsOneWidget);
    expect(find.text('Скол покрытия'), findsOneWidget);
    scanner.add('3000000022');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Оставить'));
    await tester.pumpAndSettle();
    expect(find.text('Боковина'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        true);
    scanner.add('3000000022');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сбросить'));
    await tester.pumpAndSettle();
    expect(find.text('Полка'), findsOneWidget);
    expect(find.text('Скол покрытия'), findsNothing);
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        false);
  });

  testWidgets(
      'local photos preview and removal do not contact server, logout clears draft',
      (tester) async {
    await tester.pumpWidget(app());
    scanner.add('3000000021');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить фото'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNWidgets(2));
    expect(find.textContaining('Сотрудник'), findsNothing);
    expect(find.textContaining('Фото останутся'), findsNothing);
    expect(find.text('Отправить'), findsOneWidget);
    await tester.tap(find.byType(Image).last);
    await tester.pumpAndSettle();
    expect(find.text('Фото 2 из 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Убрать из черновика'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    await tester.pumpWidget(app(active: false));
    await tester.pumpWidget(app());
    expect(find.byType(Image), findsOneWidget);
    await tester.pumpWidget(app(actor: 2));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    expect(find.text('Боковина'), findsNothing);
    expect(paths, ['$_path?id=21']);
  });

  testWidgets('stale responses cannot select a part after changing tab',
      (tester) async {
    final pending = Completer<dynamic>();
    request = (_) => pending.future;
    await tester.pumpWidget(app());
    scanner.add('3000000021');
    await tester.pump();
    scanner.add('3000000022');
    await tester.pump();
    await tester.pumpWidget(app(active: false));
    scanner.add('3000000022');
    await tester.pump();
    await tester.pumpWidget(app());
    pending.complete([part(21, 'Боковина')]);
    await tester.pumpAndSettle();
    expect(paths, ['$_path?id=21']);
    expect(find.text('Боковина'), findsNothing);
    request = (_) async => throw const FactoryException('Нет связи с фабрикой');
    scanner.add('3000000022');
    await tester.pumpAndSettle();
    expect(find.text('Нет связи с фабрикой'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
}
