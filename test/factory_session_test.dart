import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/factory_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'an existing employee survives offline upgrade, LAN enrolment, network changes, refusal and explicit logout',
      () async {
    final cert = Platform.environment['WAREHOUSE_TEST_CERT']!;
    final serverContext = SecurityContext()
      ..useCertificateChain(cert)
      ..usePrivateKey(Platform.environment['WAREHOUSE_TEST_KEY']!);
    final trust = SecurityContext()
      ..setTrustedCertificates(
          Platform.environment['WAREHOUSE_TEST_CA'] ?? cert);
    final local = await HttpServer.bindSecure('127.0.0.1', 0, serverContext);
    final public = await HttpServer.bindSecure('127.0.0.1', 0, serverContext);
    addTearDown(() => public.close(force: true));
    final lan = Uri.parse('https://127.0.0.1:${local.port}');
    final wan = Uri.parse('https://127.0.0.1:${public.port}/gn-mobile');
    FactoryApi.useLoopback(lan, wan, trust);
    final store = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('gnsklad/session'),
        (call) async {
      switch (call.method) {
        case 'read':
          return store[call.arguments];
        case 'write':
          store[call.arguments['slot']] = call.arguments['value'];
          return null;
        case 'delete':
          store.remove(call.arguments);
          return null;
        default:
          throw UnsupportedError(call.method);
      }
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('gnsklad/device-journal'),
        (_) async => {'installation': '00000000-0000-4000-8000-000000000033'});
    final token = 't' * 43;
    const saved = {'ID': 33, 'NIK': 'fixture', 'FIO': 'Fixture'};
    int publicLogins = 0, publicWrites = 0, logouts = 0, localLogins = 0;
    var servingId = 33;
    var refused = false;
    Completer<void>? releaseLogin;
    final pendingLogin = Completer<void>();
    void serve(HttpServer server, bool internal) {
      server.listen((req) async {
        final path = req.uri.path.replaceFirst('/gn-mobile', '');
        final body = await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        dynamic reply;
        if (path == '/v2/health') {
          reply = {'service': 'gn-factory-api'};
        } else if (path == '/v2/session' && req.method == 'POST') {
          if (!internal) publicLogins++;
          final login = jsonDecode(body)['login'];
          if (login == 'other' || login == 'wrong') {
            expect(internal, isTrue);
            expect(jsonDecode(body).containsKey('expectedUserId'), isFalse);
            req.response.statusCode = login == 'other' ? 201 : 403;
            req.response.write(jsonEncode(login == 'other'
                ? {
                    'token': 'u' * 43,
                    'expires': DateTime.now()
                        .add(const Duration(days: 1))
                        .millisecondsSinceEpoch,
                    'user': {'ID': 44, 'NIK': 'other'}
                  }
                : {'error': 'employee_unavailable'}));
            await req.response.close();
            return;
          }
          expect(login, 'fixture');
          if (internal) {
            localLogins++;
            expect(jsonDecode(body)['expectedUserId'], saved['ID']);
            if (releaseLogin != null) {
              pendingLogin.complete();
              await releaseLogin.future;
            }
          }
          req.response.statusCode = internal ? 201 : 403;
          reply = {
            'token': token,
            'expires': DateTime.now()
                .add(const Duration(days: 1))
                .millisecondsSinceEpoch,
            'user': {'ID': servingId, 'NIK': 'fixture'}
          };
        } else {
          expect(req.headers.value('Authorization'), 'Bearer $token');
          if (req.method == 'DELETE') logouts++;
          if (req.method == 'POST') publicWrites++;
          if (req.method == 'GET' && refused) {
            req.response.statusCode = 401;
            reply = {'error': 'session_expired'};
          } else {
            reply = {'ok': true};
          }
        }
        req.response.write(jsonEncode(reply));
        await req.response.close();
      });
    }

    serve(local, true);
    serve(public, false);
    final unavailable = Uri.parse('https://127.0.0.1:1');
    FactoryApi.useLoopback(unavailable, wan, trust);
    await FactoryApi.restore(saved);
    await expectLater(
        FactoryApi.data('/v2/operations'), throwsA(isA<FactoryException>()));
    expect(FactoryApi.user, saved);
    expect(FactoryApi.sessionToken, isNull);
    expect(FactoryApi.access.value, FactoryAccess.waitingForFactory);
    expect(publicLogins, 0);

    FactoryApi.useLoopback(lan, wan, trust);
    await FactoryApi.restore(saved);
    await FactoryApi.signIn('other', replaceInactive: true);
    expect(FactoryApi.actor, 44);
    expect(FactoryApi.access.value, FactoryAccess.ready);
    // Simulate reopening the original installation without a stored session.
    store.clear();
    await FactoryApi.restore(saved);
    servingId = 34;
    expect(await FactoryApi.resumeSavedProfile(), isFalse);
    expect(FactoryApi.access.value, FactoryAccess.identityMismatch);
    expect(FactoryApi.actor, 33);
    expect(FactoryApi.sessionToken, isNull);
    servingId = 33;
    expect(
        await Future.wait([
          FactoryApi.resumeSavedProfile(confirm: true),
          FactoryApi.resumeSavedProfile(confirm: true)
        ]),
        [true, true]);
    expect(localLogins, 2);
    final persisted = store['active'];
    await FactoryApi.restore(saved);
    expect(FactoryApi.sessionToken, token);
    expect(store['active'], persisted);
    expect(localLogins, 2);
    expect(() => FactoryApi.signIn('other', replaceInactive: true),
        throwsA(isA<FactoryException>()));
    refused = true;
    await expectLater(
        FactoryApi.data('/v2/operations'), throwsA(isA<FactoryException>()));
    await FactoryApi.restore(saved);
    expect(FactoryApi.access.value, FactoryAccess.confirmation);
    expect(await FactoryApi.resumeSavedProfile(), isFalse);
    expect(FactoryApi.actor, 33);
    expect(localLogins, 2);
    await expectLater(FactoryApi.signIn('wrong', replaceInactive: true),
        throwsA(isA<FactoryException>()));
    expect(FactoryApi.access.value, FactoryAccess.confirmation);
    expect(FactoryApi.actor, 33);
    expect(FactoryApi.sessionToken, isNull);
    refused = false;
    expect(await FactoryApi.resumeSavedProfile(confirm: true), isTrue);
    expect(localLogins, 3);

    // A reply arriving after a user-initiated logout must not revive the account.
    await FactoryApi.signOut();
    await FactoryApi.flushRevocation();
    await FactoryApi.restore(saved);
    releaseLogin = Completer<void>();
    final delayed = FactoryApi.resumeSavedProfile();
    await pendingLogin.future;
    await FactoryApi.signOut();
    releaseLogin.complete();
    expect(await delayed, isFalse);
    releaseLogin = null;
    expect(FactoryApi.actor, isNull);
    expect(store['active'], isNull);
    await FactoryApi.restore(saved);
    expect(await FactoryApi.resumeSavedProfile(), isTrue);
    expect(FactoryApi.actor, 33);
    final logoutCount = logouts;
    await local.close(force: true);
    expect((await FactoryApi.data('/v2/operations'))['ok'], true);
    await FactoryApi.restore(saved);
    expect(FactoryApi.actor, 33);
    await FactoryApi.data('/v2/assignments',
        method: 'POST', body: {'package': 1, 'container': 2});
    await FactoryApi.signOut();
    await FactoryApi.flushRevocation();
    expect(store, isEmpty);
    expect(FactoryApi.actor, isNull);
    expect(publicWrites, 1);
    expect(logouts, logoutCount + 1);
    await FactoryApi.restore(null);
    expect(await FactoryApi.resumeSavedProfile(confirm: true), isFalse);
    await expectLater(
        FactoryApi.signIn('fixture'), throwsA(isA<FactoryException>()));
    expect(publicLogins, 0);
  }, skip: Platform.environment['WAREHOUSE_TEST_CERT'] == null);
}
