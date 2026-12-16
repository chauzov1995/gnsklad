import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/factory_api.dart';
import 'package:gnsklad/login_page.dart';
import 'package:gnsklad/main.dart' show MyApp, MyHomePage;
import 'package:gnsklad/tehhclass.dart';

void main() {
  testWidgets('a saved name alone never opens the workspace', (tester) async {
    addTearDown(() {
      tehhclass.user_id = 0;
      tehhclass.user_nik = '';
      FactoryApi.access.value = FactoryAccess.signedOut;
    });
    await tester.pumpWidget(const MyApp());
    expect(find.text('Введи свой логин'), findsOneWidget);
    expect(find.text('Продолжить'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    tehhclass.user_id = 42;
    tehhclass.user_nik = 'fixture';
    for (final state in [
      FactoryAccess.waitingForFactory,
      FactoryAccess.confirmation,
      FactoryAccess.identityMismatch,
      FactoryAccess.signedOut,
    ]) {
      FactoryApi.access.value = state;
      await tester.pump();
      expect(find.byType(LoginPage), findsOneWidget);
      expect(find.byType(MyHomePage, skipOffstage: false), findsNothing);
      expect(
          find.byType(BottomNavigationBar, skipOffstage: false), findsNothing);
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('fixture'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'trim login, reject blank and submit once using keyboard or button',
      (tester) async {
    final calls = <String>[];
    final pending = Completer<void>();
    await tester.pumpWidget(MaterialApp(
      theme: MyApp.theme,
      home: LoginPage(onContinue: (login) {
        calls.add(login);
        return pending.future;
      }),
    ));
    final field = find.byType(TextField);
    final button = find.byType(FilledButton);
    await tester.enterText(field, '  ');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(find.text('Введи логин'), findsOneWidget);
    await tester.enterText(field, '  employee  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('Введи логин'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.tap(button);
    expect(calls, ['employee']);
    pending
        .completeError(const FactoryException('Проверьте логин сотрудника.'));
    await tester.pumpAndSettle();
    expect(find.text('Проверьте логин сотрудника.'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, '  employee  ');
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    await tester.enterText(field, 'other');
    await tester.pumpAndSettle();
    expect(find.text('Проверьте логин сотрудника.'), findsNothing);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(calls, ['employee', 'other']);
  });

  testWidgets('button stays reachable on a scanner with the keyboard open',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    tester.view.viewInsets = const FakeViewPadding(bottom: 230);
    addTearDown(tester.view.reset);
    String? submitted;
    await tester.pumpWidget(MaterialApp(
      theme: MyApp.theme,
      home: LoginPage(onContinue: (login) async {
        submitted = login;
      }),
    ));
    await tester.enterText(find.byType(TextField), 'employee');
    await tester.pumpAndSettle();
    final button = find.byType(FilledButton);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(button).dy, lessThanOrEqualTo(250));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(submitted, 'employee');
    expect(tester.takeException(), isNull);
  });
}
