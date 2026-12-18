import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/tars.dart';

import 'package:http/http.dart' as http;

http.Response assignmentResponse(int id) => http.Response(
    jsonEncode([
      {'ID': id, 'MAGAZINE_ID': 15, 'CONCATENATION': 'U$id'}
    ]),
    200);

void main() {
  test('barcode ranges, invalid input and scanner suffixes', () {
    expect(taraBarcode('1500000001\r\n'), 1500000001);
    expect(taraBarcode('12000001\t'), 12000001);
    for (final value in [
      '',
      'abc',
      '1500000000',
      '1600000000',
      '12000000',
      '99000000'
    ]) {
      expect(taraBarcode(value), isNull);
    }
  });
  testWidgets(
      'failed catalog retries while scanner remains subscribed; repeated scans',
      (tester) async {
    final scans = StreamController<String>.broadcast();
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
        home: tars(
            scans: scans.stream,
            loadCatalog: () async {
              if (++calls == 1) throw const FormatException();
              return {1: 'Test A', 2: 'Test B'};
            })));
    await tester.pumpAndSettle();
    expect(scans.hasListener, true);
    expect(find.textContaining('Не удалось загрузить'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(calls, 2);
    for (final entry
        in {'1500000001': 'Test A', '1500000002\r\n': 'Test B'}.entries) {
      scans.add(entry.key);
      await tester.pumpAndSettle();
      expect(find.text(entry.value), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
    expect(scans.hasListener, false);
    await scans.close();
  });
  testWidgets('hidden tab ignores scans; returning retries initialization',
      (tester) async {
    final scans = StreamController<String>.broadcast();
    var calls = 0;
    Future<Map<int, String>> load() async {
      if (++calls == 1) throw const FormatException();
      return {1: 'Test A', 2: 'Test B'};
    }

    Future<void> show(bool active) => tester.pumpWidget(MaterialApp(
        home: tars(
            key: const ValueKey('tars'),
            active: active,
            scans: scans.stream,
            loadCatalog: load)));
    await show(false);
    expect(calls, 0);
    await show(true);
    await tester.pumpAndSettle();
    expect(calls, 1);
    await show(false);
    scans.add('1500000001');
    await tester.pumpAndSettle();
    expect(calls, 1);
    await show(true);
    await tester.pumpAndSettle();
    expect(calls, 2);
    scans.add('1500000001');
    await tester.pumpAndSettle();
    expect(find.text('Test A'), findsOneWidget);
    await show(false);
    scans.add('1500000002');
    await tester.pumpAndSettle();
    expect(find.text('Test B'), findsNothing);
    await show(true);
    scans.add('1500000002');
    await tester.pumpAndSettle();
    expect(find.text('Test B'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });
  testWidgets(
      'resume retries; background and other-route scans cannot trigger operations',
      (tester) async {
    final scans = StreamController<String>.broadcast();
    var calls = 0;
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: nav,
        home: tars(
            scans: scans.stream,
            loadCatalog: () async {
              if (++calls == 1) throw const FormatException();
              return {1: 'Test A', 2: 'Test B'};
            })));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    scans.add('1500000001');
    await tester.pumpAndSettle();
    expect(calls, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(calls, 2);
    scans.add('1500000001');
    await tester.pumpAndSettle();
    expect(find.text('Test A'), findsOneWidget);
    nav.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other'))));
    await tester.pumpAndSettle();
    scans.add('1500000002');
    await tester.pumpAndSettle();
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('Test A'), findsNothing);
    expect(find.text('Отсканируйте тару или упаковку'), findsOneWidget);
    scans.add('invalid');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });
  testWidgets('rapid scans keep their original container and submission order',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final requests = <String>[];
    final first = Completer<http.Response>();
    await tester.pumpWidget(MaterialApp(
        home: tars(
      scans: scans.stream,
      loadCatalog: () async => {1: 'A', 2: 'B'},
      sendAssignment: (package, container) {
        requests.add('$package->$container');
        return requests.length == 1
            ? first.future
            : Future.value(assignmentResponse(package));
      },
    )));
    await tester.pumpAndSettle();
    // Include a duplicate delivery of one scan while the first write is pending.
    for (final code in [
      '1500000001',
      '12000001',
      '12000001',
      '12000002',
      '1500000002',
      '12000003'
    ]) {
      scans.add(code);
    }
    await tester.pump();
    expect(requests, ['1->1']);
    expect(find.text('B'), findsOneWidget);
    first.complete(assignmentResponse(1));
    await tester.pumpAndSettle();
    expect(requests, ['1->1', '2->1', '3->2']);
    expect(find.text('U3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  testWidgets(
      'idle limit restarts on package scan; late reply cannot reopen selection',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final requests = <(int, int)>[];
    final delayed = Completer<http.Response>();
    await tester.pumpWidget(MaterialApp(
        home: tars(
      scans: scans.stream,
      loadCatalog: () async => {1: 'A'},
      sendAssignment: (package, container) async {
        requests.add((package, container));
        return requests.length == 1 ? assignmentResponse(1) : delayed.future;
      },
    )));
    await tester.pumpAndSettle();
    scans.add('1500000001');
    await tester.pump();
    await tester.pump(const Duration(seconds: 59));
    scans.add('12000001');
    await tester.pump();
    await tester.pump(const Duration(seconds: 59));
    expect(find.text('A'), findsOneWidget);
    scans.add('unrelated');
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Минута без сканов'), findsOneWidget);
    scans.add('12000002');
    await tester.pump();
    expect(requests.length, 1);
    expect(find.text('12000002'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pump();
    scans.add('1500000001');
    scans.add('12000002');
    await tester.pump();
    expect(requests.length, 2);
    await tester.tap(find.text('Завершить'));
    await tester.pump();
    delayed.complete(assignmentResponse(2));
    await tester.pumpAndSettle();
    expect(find.text('U2'), findsNothing);
    scans.add('12000003');
    await tester.pump();
    expect(requests.length, 2);
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  testWidgets(
      'handoff, tab change, logout and unknown tara require a fresh scan',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final requests = <(int, int)>[];
    Future<void> show({bool active = true, int user = 1}) async {
      await tester.pumpWidget(MaterialApp(
          home: tars(
        active: active,
        userId: user,
        scans: scans.stream,
        loadCatalog: () async => {1: 'A'},
        sendAssignment: (package, container) async {
          requests.add((package, container));
          return assignmentResponse(1);
        },
      )));
      await tester.pumpAndSettle();
    }

    Future<void> select() async {
      scans.add('1500000001');
      await tester.pump();
      expect(find.text('A'), findsOneWidget);
    }

    Future<void> expectNoSelectedContainer() async {
      scans.add('12000001');
      await tester.pump();
      expect(find.text('Теперь отсканируйте тару'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.tap(find.text('Отмена'));
      await tester.pump();
    }

    await show();
    await select();
    await show(active: false);
    await show();
    await expectNoSelectedContainer();
    await select();
    await show(user: 2);
    await expectNoSelectedContainer();
    await select();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await expectNoSelectedContainer();
    await select();
    scans.add('1500000002');
    await tester.pump();
    expect(find.textContaining('Тара не найдена'), findsOneWidget);
    await expectNoSelectedContainer();
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  testWidgets('failed assignment identifies its original package and container',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final delayed = Completer<http.Response>();
    await tester.pumpWidget(MaterialApp(
        home: tars(
      scans: scans.stream,
      loadCatalog: () async => {1: 'A', 2: 'B'},
      sendAssignment: (package, container) =>
          package == 1 ? delayed.future : Future.value(assignmentResponse(2)),
    )));
    await tester.pumpAndSettle();
    for (final code in ['1500000001', '12000001', '1500000002', '12000002']) {
      scans.add(code);
    }
    await tester.pump();
    delayed.complete(http.Response('[]', 200));
    await tester.pumpAndSettle();
    expect(find.textContaining('12000001 в таре «A»'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    expect(find.text('U2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  testWidgets(
      'package first assigns one pair and duplicate scans do not open bulk mode',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final pairs = <(int, int)>[];
    final first = Completer<http.Response>();
    await tester.pumpWidget(MaterialApp(
        home: tars(
      scans: scans.stream,
      loadCatalog: () async => {1: 'А-12', 2: 'Б-04'},
      sendAssignment: (package, container) async {
        final id = package;
        pairs.add((id, container));
        return pairs.length == 1 ? first.future : assignmentResponse(id);
      },
    )));
    await tester.pumpAndSettle();
    scans.add('12000001\r\n');
    scans.add('12000001');
    await tester.pump();
    expect(find.text('12000001'), findsOneWidget);
    expect(pairs, isEmpty);

    scans.add('1500000001');
    scans.add('1500000001');
    await tester.pump();
    expect(find.text('Завершить'), findsNothing);
    expect(find.textContaining('Ответ сервера получен'), findsNothing);
    expect(pairs, [(1, 1)]);
    scans.add('12000002');
    await tester.pump();
    expect(find.text('12000002'), findsOneWidget);
    first.complete(assignmentResponse(1));
    await tester.pump();
    expect(find.text('Упаковка 12000001 → тара «А-12». Ответ сервера получен.'),
        findsOneWidget);
    expect(find.text('12000002'), findsOneWidget);
    scans.add('1500000002');
    await tester.pump();
    expect(pairs, [(1, 1), (2, 2)]);
    expect(find.text('Упаковка 12000002 → тара «Б-04». Ответ сервера получен.'),
        findsOneWidget);
    // An intentional later scan of the same container can start bulk mode.
    await tester.pump(const Duration(seconds: 1));
    scans.add('1500000002');
    scans.add('12000003');
    await tester.pump();
    expect(find.text('Завершить'), findsOneWidget);
    expect(pairs, [(1, 1), (2, 2), (3, 2)]);
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  testWidgets(
      'unknown container and second package keep the first package; cancellation and idle discard it',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final requests = <(int, int)>[];
    await tester.pumpWidget(MaterialApp(
        home: tars(
      scans: scans.stream,
      loadCatalog: () async => {1: 'А-12'},
      sendAssignment: (package, container) async {
        requests.add((package, container));
        return assignmentResponse(package);
      },
    )));
    await tester.pumpAndSettle();
    scans.add('12000001');
    scans.add('12000002');
    await tester.pump();
    expect(find.textContaining('Сначала назначьте тару для упаковки 12000001'),
        findsOneWidget);
    scans.add('1500000009');
    await tester.pump();
    expect(find.textContaining('Тара не найдена'), findsOneWidget);
    expect(find.text('12000001'), findsOneWidget);
    expect(requests, isEmpty);
    scans.add('1500000001');
    await tester.pump();
    expect(requests.single.$1, 1);

    scans.add('12000002');
    await tester.pump();
    await tester.tap(find.text('Отмена'));
    await tester.pump();
    expect(find.text('Отсканируйте тару или упаковку'), findsOneWidget);
    scans.add('12000003');
    await tester.pump(const Duration(seconds: 59));
    scans.add('1500000009');
    await tester.pump(const Duration(seconds: 59));
    expect(find.text('12000003'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(
        find.textContaining('Упаковка 12000003 не назначена'), findsOneWidget);
    scans.add('1500000001');
    await tester.pump();
    expect(find.text('Завершить'), findsOneWidget);
    expect(requests, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  testWidgets(
      'waiting package is cleared on tab change, user change or pause; timeout does not retry a write',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final requests = <(int, int)>[];
    final delayed = Completer<http.Response>();
    Future<void> show({bool active = true, int user = 1}) async {
      await tester.pumpWidget(MaterialApp(
          home: tars(
        active: active,
        userId: user,
        scans: scans.stream,
        loadCatalog: () async => {1: 'А-12'},
        sendAssignment: (package, container) {
          requests.add((package, container));
          return delayed.future;
        },
      )));
      await tester.pumpAndSettle();
    }

    Future<void> checkReset() async {
      scans.add('1500000001');
      await tester.pump();
      expect(find.text('Завершить'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.tap(find.text('Завершить'));
      await tester.pump();
    }

    await show();
    scans.add('12000001');
    await show(active: false);
    await show();
    await checkReset();
    scans.add('12000002');
    await show(user: 2);
    await checkReset();
    scans.add('12000003');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await checkReset();
    scans.add('12000004');
    scans.add('1500000001');
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    expect(find.textContaining('12000004 в таре «А-12»'), findsOneWidget);
    expect(find.textContaining('Ответ сервера получен'), findsNothing);
    delayed.complete(assignmentResponse(4));
    await tester.pump(const Duration(minutes: 1));
    expect(requests, hasLength(1));
    expect(find.textContaining('Ответ сервера получен'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  testWidgets(
      'rapid one-off pairs keep their destinations and late replies respect cancellation',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final first = Completer<http.Response>(),
        second = Completer<http.Response>();
    final pairs = <(String?, String?)>[];
    await tester.pumpWidget(MaterialApp(
        home: tars(
      scans: scans.stream,
      loadCatalog: () async => {1: 'А', 2: 'Б'},
      sendAssignment: (package, container) {
        pairs.add(('$package', '$container'));
        return pairs.length == 1 ? first.future : second.future;
      },
    )));
    await tester.pumpAndSettle();
    for (final code in [
      '12000001',
      '1500000001',
      '12000002',
      '1500000002',
      '12000003'
    ]) {
      scans.add(code);
    }
    await tester.pump();
    expect(pairs, [('1', '1')]);
    expect(find.text('12000003'), findsOneWidget);
    first.complete(assignmentResponse(99)); // Response for a different package.
    await tester.pump();
    expect(pairs, [('1', '1'), ('2', '2')]);
    expect(find.textContaining('12000001 в таре «А»'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pump();
    second.complete(assignmentResponse(2));
    await tester.pumpAndSettle();
    expect(find.text('Отсканируйте тару или упаковку'), findsOneWidget);
    expect(find.textContaining('Ответ сервера получен'), findsNothing);
    expect(find.text('Завершить'), findsNothing);
    expect(pairs, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  for (final reduceMotion in [false, true]) {
    testWidgets(
        'a lost reply shows the exact pair, never celebrates or retries (reduce motion: $reduceMotion)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 533);
      addTearDown(tester.view.reset);
      final scans = StreamController<String>.broadcast(sync: true);
      final late = Completer<http.Response>();
      var attempts = 0;
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: tars(
            scans: scans.stream,
            loadCatalog: () async => {1: 'ФМ 001'},
            sendAssignment: (package, container) {
              attempts++;
              return late.future;
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();
      Color background() => tester
          .widget<ColoredBox>(find
              .ancestor(
                  of: find.byType(Scaffold), matching: find.byType(ColoredBox))
              .first)
          .color;
      final idle = background();
      scans.add('12890401');
      scans.add('1500000001');
      await tester.pump();
      await tester.pump(const Duration(seconds: 14));
      expect(background(), idle);
      expect(find.byType(Card), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 165));
      expect(background(), reduceMotion ? idle : const Color(0xFFFF747C));
      expect(find.text('Ответ сервера не получен'), findsOneWidget);
      expect(find.textContaining('12890401 в таре «ФМ 001»').hitTestable(),
          findsOneWidget);
      expect(find.text('🎅'), findsNothing);
      late.complete(assignmentResponse(890401));
      await tester.pumpAndSettle();
      expect(background(), idle);
      expect(attempts, 1);
      expect(find.textContaining('Ответ сервера получен'), findsNothing);
      expect(find.text('Ответ сервера не получен'), findsOneWidget);
      await tester.tap(find.byTooltip('Скрыть сообщение'));
      await tester.pumpAndSettle();
      expect(find.byType(Card), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await scans.close();
    });

    testWidgets('receipt feedback on a handheld (reduce motion: $reduceMotion)',
        (tester) async {
      tester.view.devicePixelRatio = 1.5;
      tester.view.physicalSize = const Size(480, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final scans = StreamController<String>.broadcast(sync: true);
      final first = Completer<http.Response>();
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: tars(
            scans: scans.stream,
            loadCatalog: () async => {1: 'А-12'},
            sendAssignment: (package, container) => package == 1
                ? first.future
                : Future.value(assignmentResponse(2)),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final background = find
          .ancestor(
              of: find.byType(Scaffold), matching: find.byType(ColoredBox))
          .first;
      Color screenColor() => tester.widget<ColoredBox>(background).color;
      final idle = screenColor();
      expect(tester.getRect(background), tester.getRect(find.byType(Scaffold)));
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          Colors.transparent);
      expect(tester.widget<AppBar>(find.byType(AppBar)).backgroundColor,
          Colors.transparent);
      scans.add('1500000001');
      scans.add('12000001');
      await tester.pump();
      expect(find.text('U1'), findsNothing);
      expect(screenColor(), idle);
      first.complete(assignmentResponse(1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 165));
      final peak = screenColor();
      expect(peak, reduceMotion ? idle : const Color(0xFF9EE2B5));
      final santa = find.text('🎅');
      expect(santa, reduceMotion ? findsNothing : findsOneWidget);
      final center = tester.getCenter(background);
      final distance =
          reduceMotion ? 0.0 : (tester.getCenter(santa) - center).distance;
      expect(find.text('U1'), findsOneWidget);
      expect(
          find.ancestor(
              of: find.text('U1'), matching: find.byType(DecoratedBox)),
          findsNothing);
      await tester.pump(const Duration(milliseconds: 385));
      if (!reduceMotion) {
        expect(screenColor(), isNot(peak));
        expect(
            (tester.getCenter(santa) - center).distance, greaterThan(distance));
      }
      scans.add('12000002');
      await tester.pump();
      expect(find.text('U2'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 165));
      expect(screenColor(), peak);
      await tester.pumpAndSettle();
      expect(screenColor(), idle);
      expect(santa, findsNothing);
      expect(find.text('Заказ 15'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await scans.close();
    });
  }

  testWidgets(
      'bulk scanning replaces stale success with red on invalid receipts',
      (tester) async {
    final scans = StreamController<String>.broadcast(sync: true);
    final replies = [
      assignmentResponse(1),
      http.Response('unavailable', 503),
      http.Response('[]', 200),
      assignmentResponse(123),
      http.Response('[{"ID":2,"MAGAZINE_ID":128203,"CONCATENATION":""}]', 200),
      assignmentResponse(2),
    ].iterator;
    await tester.pumpWidget(MaterialApp(
      home: tars(
        scans: scans.stream,
        loadCatalog: () async => {1: 'ФМ 001'},
        sendAssignment: (package, container) async {
          replies.moveNext();
          return replies.current;
        },
      ),
    ));
    await tester.pumpAndSettle();
    scans.add('1500000001');
    scans.add('12000001');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 165));
    expect(find.text('U1'), findsOneWidget);
    expect(find.text('🎅'), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      scans.add('12000002');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 165));
      final screen = find
          .ancestor(
              of: find.byType(Scaffold), matching: find.byType(ColoredBox))
          .first;
      expect(tester.widget<ColoredBox>(screen).color, const Color(0xFFFF747C));
      expect(find.text('Привязка не подтверждена'), findsOneWidget);
      expect(find.textContaining('12000002 в таре «ФМ 001»'), findsOneWidget);
      expect(find.text('U1'), findsNothing);
      expect(find.text('🎅'), findsNothing);
      await tester.pumpAndSettle();
    }
    scans.add('12000002');
    await tester.pump();
    expect(find.text('U2'), findsOneWidget);
    expect(find.text('Привязка не подтверждена'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await scans.close();
  });

  for (final (size, fontScale) in [
    (const Size(240, 320), 1.0),
    (const Size(320, 240), 1.0),
    (const Size(320, 480), 1.0),
    (const Size(320, 480), 2.0),
    (const Size(640, 360), 1.3),
    (const Size(800, 1280), 1.0),
    (const Size(1280, 800), 1.0),
  ]) {
    testWidgets(
        'tara and receipt fit above navigation at $size, font $fontScale',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final scans = StreamController<String>.broadcast(sync: true);
      final next = Completer<http.Response>();
      final page = tars(
        scans: scans.stream,
        loadCatalog: () async => {1: 'К 210'},
        sendAssignment: (package, _) async => package == 35
            ? http.Response(
                '[{"ID":35,"MAGAZINE_ID":128007,"CONCATENATION":"U35"}]', 200)
            : next.future,
      );
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.only(top: 24, bottom: 16),
            textScaler: TextScaler.linear(fontScale),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: page,
          bottomNavigationBar: BottomNavigationBar(items: const [
            BottomNavigationBarItem(icon: Icon(Icons.inventory), label: 'Тары'),
            BottomNavigationBarItem(icon: Icon(Icons.menu), label: 'Меню'),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      final nav = tester.getRect(find.byType(BottomNavigationBar));
      void expectVisible(String text) {
        final finder = find.text(text);
        final rect = tester.getRect(finder);
        expect(rect.top, greaterThanOrEqualTo(24), reason: text);
        expect(rect.left, greaterThanOrEqualTo(-.01), reason: text);
        expect(rect.right, lessThanOrEqualTo(size.width + .01), reason: text);
        expect(rect.bottom, lessThanOrEqualTo(nav.top + .01), reason: text);
        expect(finder.hitTestable(), findsOneWidget, reason: text);
      }

      scans.add('1500000001');
      scans.add('12000035');
      await tester.pumpAndSettle();
      scans.add('12000036');
      await tester.pump();
      for (final text in [
        'К 210',
        'Завершить',
        'Заказ 128007',
        'U35',
        'В очереди: 1'
      ]) {
        expectVisible(text);
      }
      expect(
          tester
              .state<ScrollableState>(find.descendant(
                  of: find.byType(tars), matching: find.byType(Scrollable)))
              .position
              .maxScrollExtent,
          0);
      next.complete(assignmentResponse(36));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Завершить'));
      await tester.pump();
      scans.add('12000035');
      await tester.pump();
      expectVisible('12000035');
      expectVisible('Теперь отсканируйте тару');
      expectVisible('Отмена');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await scans.close();
    });
  }

  testWidgets('late catalog completion after disposal is harmless',
      (tester) async {
    final scans = StreamController<String>.broadcast(),
        pending = Completer<Map<int, String>>();
    await tester.pumpWidget(MaterialApp(
        home: tars(scans: scans.stream, loadCatalog: () => pending.future)));
    await tester.pumpWidget(const SizedBox());
    pending.complete({1: 'Test A'});
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(scans.hasListener, false);
    await scans.close();
  });
}
