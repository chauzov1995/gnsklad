import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/supplier_pdf_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('gnsklad/supplier-pdf');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const path = '/private/supplier-pdf-view/sample.pdf';
  const app =
      MaterialApp(home: SupplierPdfView(path: path, title: 'sample.pdf'));

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('renders one page at a time and respects document bounds',
      (tester) async {
    final requested = <int>[];
    final pixel = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGP4/x8AAwAB//wl3FEAAAAASUVORK5CYII=');
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'renderPage');
      expect(call.arguments['path'], path);
      requested.add(call.arguments['page'] as int);
      return {'count': 2, 'image': pixel};
    });
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    IconButton arrow(String title) => tester.widget<IconButton>(
        find.byWidgetPredicate((w) => w is IconButton && w.tooltip == title));
    expect(arrow('Предыдущая страница').onPressed, isNull);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Следующая страница'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(arrow('Следующая страница').onPressed, isNull);
    await tester.tap(find.byTooltip('Предыдущая страница'));
    await tester.pumpAndSettle();
    expect(requested, [0, 1, 0]);
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  testWidgets('unreadable PDF reports a local read error', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'pdf_read_error');
    });
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(find.textContaining('Не удалось прочитать страницу PDF'),
        findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
