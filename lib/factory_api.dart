import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'factory_ca.dart';

class _DirectTls extends HttpOverrides {}

class FactoryException implements Exception {
  final String message;
  const FactoryException(this.message);
  @override
  String toString() => message;
}

enum FactoryAccess {
  signedOut,
  waitingForFactory,
  ready,
  confirmation,
  identityMismatch
}

class FactoryApi {
  static var _lan = Uri.parse('https://172.16.4.104:3444');
  static var _remote = Uri.parse('https://ecad.giulianovars.ru/gn-mobile');
  static SecurityContext? _fixtureTrust;
  @visibleForTesting
  static void useLoopback(Uri lan, Uri remote, SecurityContext ca) {
    assert(() {
      for (final url in [lan, remote]) {
        if (url.scheme != 'https' || url.host != '127.0.0.1') {
          throw ArgumentError('Expected test loopback');
        }
      }
      _lan = lan;
      _remote = remote;
      _fixtureTrust = ca;
      _last = null;
      _until = DateTime(2000);
      _session = null;
      _profile = null;
      _generation++;
      _retryAfter = DateTime(2000);
      access.value = FactoryAccess.signedOut;
      return true;
    }());
  }

  static const _vault = MethodChannel('gnsklad/session');
  static const _identity = MethodChannel('gnsklad/device-journal');
  static final access = ValueNotifier(FactoryAccess.signedOut);
  static Map<String, dynamic>? _session, _profile;
  static Map<String, dynamic>? get user => _profile;
  static int? get actor => _profile?['ID'] as int?;
  static String? get sessionToken => access.value == FactoryAccess.ready
      ? (_session?['token'] as String?)
      : null;

  // Serialize session issuance on shared terminals. Ignore any response
  // belonging to a profile that was signed out while the request was in flight.
  static int _generation = 0;
  static Future<void> _issuance = Future.value();
  static Future<bool>? _resuming;
  static DateTime _retryAfter = DateTime(2000);
  static Uri? _last;
  static DateTime _until = DateTime(2000);
  static Future<Uri>? _choosing;

  static String newRequestId() {
    final random = Random.secure();
    return List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static bool _sameUser(Map? a, Map? b) =>
      a != null &&
      b != null &&
      a['ID'] == b['ID'] &&
      a['NIK'] is String &&
      b['NIK'] is String &&
      (a['NIK'] as String).trim().toLowerCase() ==
          (b['NIK'] as String).trim().toLowerCase();

  static Future<void> restore(Map<String, dynamic>? savedProfile) async {
    _generation++;
    _resuming = null;
    _session = null;
    _profile = savedProfile;
    _retryAfter = DateTime(2000);
    access.value = savedProfile == null
        ? FactoryAccess.signedOut
        : FactoryAccess.waitingForFactory;
    try {
      final value = await _vault.invokeMethod<String>('read', 'active');
      if (value != null) {
        final stored = jsonDecode(value);
        if (stored is! Map<String, dynamic> ||
            stored['user'] is! Map ||
            stored['expires'] is! int ||
            stored['token'] is! String ||
            !RegExp(r'^[\w-]{43}$').hasMatch(stored['token'])) {
          throw const FormatException('Invalid stored session');
        }
        final token = stored['token'] as String;
        final retired = await _vault.invokeMethod<String>('read', 'retired');
        if (_sameUser(stored['user'] as Map?, savedProfile) &&
            token != retired) {
          _session = stored;
          if (stored['refused'] == true) {
            access.value = FactoryAccess.confirmation;
          } else if ((stored['expires'] as int) >
              DateTime.now().millisecondsSinceEpoch) {
            access.value = FactoryAccess.ready;
          }
        } else {
          // A committed logout (empty Users) must survive a crash before vault cleanup.
          await _vault
              .invokeMethod('write', {'slot': 'retired', 'value': token});
          await _vault.invokeMethod('delete', 'active');
        }
      }
    } on PlatformException {
      if (savedProfile != null) access.value = FactoryAccess.confirmation;
    } on FormatException {
      if (savedProfile != null) access.value = FactoryAccess.confirmation;
    }
    unawaited(flushRevocation());
  }

  static Future<void> signIn(String login, {bool replaceInactive = false}) {
    if (_profile == null) return _scheduleLogin(login, null);
    if (!replaceInactive ||
        access.value == FactoryAccess.ready ||
        (_profile!['NIK'] as String).trim().toLowerCase() ==
            login.trim().toLowerCase()) {
      throw const FactoryException('На устройстве уже выбран сотрудник.');
    }
    // Keep the previous profile if the new login fails. Prevent its background
    // renewal from racing this explicit switch on a shared terminal.
    final generation = ++_generation;
    _resuming = Future.value(false);
    return _scheduleLogin(login, null).whenComplete(() {
      if (generation == _generation) _resuming = null;
    });
  }

  static Future<void> _scheduleLogin(
      String login, Map<String, dynamic>? expected) {
    final generation = _generation;
    final work = _issuance.then((_) async {
      if (generation != _generation) {
        throw const FactoryException('Сотрудник сменился.');
      }
      await _loginOnLan(login, expected, generation);
    });
    _issuance = work.catchError((Object _) {});
    return work;
  }

  static Future<bool> resumeSavedProfile({bool confirm = false}) {
    final profile = _profile;
    if (profile == null) return Future.value(false);
    if (access.value == FactoryAccess.ready) {
      if ((_session!['expires'] as int) >
          DateTime.now().millisecondsSinceEpoch) {
        return Future.value(true);
      }
      access.value = FactoryAccess.waitingForFactory;
    }
    final pending = _resuming;
    if (pending != null) return pending;
    if (!confirm &&
        (access.value != FactoryAccess.waitingForFactory ||
            DateTime.now().isBefore(_retryAfter))) {
      return Future.value(false);
    }
    final generation = _generation;
    _retryAfter = DateTime.now().add(const Duration(seconds: 15));
    final future = _scheduleLogin(profile['NIK'] as String, profile)
        .then((_) => true, onError: (Object _) => false)
        .whenComplete(() {
      if (generation == _generation) _resuming = null;
    });
    return _resuming = future;
  }

  static Future<void> _loginOnLan(
      String login, Map<String, dynamic>? expected, int generation) async {
    const message = 'Для входа подключитесь к Wi-Fi фабрики.';
    final identity =
        await _identity.invokeMapMethod<String, String>('identity');
    if (generation != _generation) {
      throw const FactoryException('Сотрудник сменился.');
    }
    late http.Response res;
    try {
      res = await wire(_lan, '/v2/session', 'POST',
          jsonBody: {
            'login': login.trim(),
            'device': identity!['installation'],
            if (expected != null) 'expectedUserId': expected['ID'],
          },
          deadline: const Duration(seconds: 15));
    } on IOException {
      throw const FactoryException(message);
    } on TimeoutException {
      throw const FactoryException(message);
    }
    if (res.statusCode != 201) {
      final code = jsonDecode(utf8.decode(res.bodyBytes))['error'];
      if (expected != null &&
          generation == _generation &&
          (code == 'employee_changed' || code == 'employee_unavailable')) {
        access.value = FactoryAccess.identityMismatch;
      }
      throw FactoryException(code == 'employee_unavailable'
          ? 'Проверьте логин сотрудника.'
          : code == 'login_rate_limited'
              ? 'Много попыток входа. Повторите через минуту.'
              : message);
    }
    final session =
        jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final employee = session['user'];
    if (employee is! Map<String, dynamic> ||
        employee['ID'] is! int ||
        employee['NIK'] is! String ||
        session['expires'] is! int ||
        session['expires'] <= DateTime.now().millisecondsSinceEpoch ||
        session['token'] is! String ||
        !RegExp(r'^[\w-]{43}$').hasMatch(session['token'])) {
      throw const FormatException();
    }
    if (generation != _generation ||
        expected != null && !_sameUser(employee, expected)) {
      if (generation == _generation) {
        access.value = FactoryAccess.identityMismatch;
      }
      try {
        await wire(_lan, '/v2/session', 'DELETE',
            token: session['token'], deadline: const Duration(seconds: 5));
      } catch (_) {}
      throw const FactoryException(
          'Не удалось подтвердить прежнего сотрудника.');
    }
    await _vault.invokeMethod(
        'write', {'slot': 'active', 'value': jsonEncode(session)});
    if (generation != _generation) {
      await _vault.invokeMethod(
          'write', {'slot': 'retired', 'value': session['token']});
      await _vault.invokeMethod('delete', 'active');
      unawaited(flushRevocation());
      throw const FactoryException('Сотрудник сменился.');
    }
    _session = session;
    _profile = employee;
    _last = _lan;
    _until = DateTime.now().add(const Duration(seconds: 15));
    access.value = FactoryAccess.ready;
  }

  static Future<void> signOut() async {
    ++_generation;
    _resuming = null;
    final token = _session?['token'] as String?;
    _profile = null;
    _session = null;
    access.value = FactoryAccess.signedOut;
    if (token != null) {
      await _vault.invokeMethod('write', {'slot': 'retired', 'value': token});
    }
    await _vault.invokeMethod('delete', 'active');
    unawaited(flushRevocation());
  }

  static Future<void>? _flushing;
  static Future<void> flushRevocation() =>
      _flushing ??= _flush().whenComplete(() => _flushing = null);
  static Future<void> _flush() async {
    try {
      final retired = await _vault.invokeMethod<String>('read', 'retired');
      if (retired == null) return;
      final r =
          await wire(await _origin(), '/v2/session', 'DELETE', token: retired);
      if ((r.statusCode == 200 || r.statusCode == 401) &&
          await _vault.invokeMethod<String>('read', 'retired') == retired) {
        await _vault.invokeMethod('delete', 'retired');
      }
    } catch (_) {/* Retry after connectivity returns. */}
  }

  static Future<Uri> _origin() {
    if (_last != null && DateTime.now().isBefore(_until)) {
      return Future.value(_last);
    }
    return _choosing ??= _probe().whenComplete(() => _choosing = null);
  }

  static Future<Uri> _probe() async {
    final choices = _last == _remote ? [_remote, _lan] : [_lan, _remote];
    for (final origin in choices) {
      try {
        final r = await wire(origin, '/v2/health', 'GET',
            limit: 512, deadline: Duration(seconds: origin == _lan ? 2 : 5));
        if (r.statusCode != 200 ||
            jsonDecode(r.body)['service'] != 'gn-factory-api') {
          continue;
        }
        _last = origin;
        _until = DateTime.now().add(const Duration(seconds: 15));
        return origin;
      } catch (_) {
        continue;
      }
    }
    throw const FactoryException(
        'Нет связи с фабрикой. Проверьте Wi-Fi или мобильный интернет.');
  }

  static Future<http.Response> request(String path,
      {String method = 'GET',
      File? file,
      Map<String, Object?>? jsonBody,
      ContentType? contentType,
      int limit = 8 * 1024 * 1024,
      Duration deadline = const Duration(seconds: 30),
      String? expectedToken}) async {
    final generation = _generation;
    if (!await resumeSavedProfile() || generation != _generation) {
      throw FactoryException(_profile == null
          ? 'Войдите под своим логином в сети фабрики.'
          : 'Профиль сохранён. Для доступа к серверу подключитесь к сети фабрики.');
    }
    final token = sessionToken;
    if (token == null || expectedToken != null && token != expectedToken) {
      throw const FactoryException('Сессия сотрудника изменилась.');
    }
    Future<http.Response> send() async {
      final origin = await _origin();
      if (sessionToken != token) {
        throw const FactoryException('Сотрудник сменился.');
      }
      return wire(origin, path, method,
          token: token,
          file: file,
          jsonBody: jsonBody,
          contentType: contentType,
          limit: limit,
          deadline: deadline);
    }

    late http.Response r;
    try {
      r = await send();
    } catch (e) {
      _until = DateTime(2000);
      if (method != 'GET' || (e is! IOException && e is! TimeoutException)) {
        rethrow;
      }
      r = await send();
    }
    if (r.statusCode == 401 &&
        generation == _generation &&
        sessionToken == token) {
      String? code;
      try {
        code = jsonDecode(utf8.decode(r.bodyBytes))['error'] as String?;
      } catch (_) {}
      if (code == 'session_expired' || code == 'session_required') {
        // Keep the employee's profile. An explicitly refused token must never
        // trigger a background sign-in on the same terminal.
        final refused = {..._session!, 'refused': true};
        _session = refused;
        access.value = FactoryAccess.confirmation;
        await _vault.invokeMethod(
            'write', {'slot': 'active', 'value': jsonEncode(refused)});
        throw const FactoryException(
            'Профиль сохранён. Подтвердите доступ в сети фабрики.');
      }
    }
    return r;
  }

  static Future<dynamic> data(String path,
      {String method = 'GET', Map<String, Object?>? body}) async {
    final r = await request(path, method: method, jsonBody: body);
    if (r.statusCode != 200) {
      throw FactoryException(
          'Фабрика не подтвердила запрос (HTTP ${r.statusCode}).');
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  static Future<http.Response> wire(Uri origin, String path, String method,
      {String? token,
      File? file,
      Map<String, Object?>? jsonBody,
      ContentType? contentType,
      int limit = 8192,
      Duration deadline = const Duration(seconds: 30),
      SecurityContext? testContext}) async {
    final relative = Uri.parse(path);
    if (origin.scheme != 'https' ||
        relative.hasScheme ||
        relative.hasAuthority ||
        !path.startsWith('/') ||
        relative.pathSegments.contains('..')) {
      throw const FormatException();
    }
    final ctx = testContext ??
        _fixtureTrust ??
        (origin == _lan
            ? (SecurityContext()
              ..setTrustedCertificatesBytes(base64Decode(factoryCa)))
            : SecurityContext(withTrustedRoots: true));
    final client = _DirectTls().createHttpClient(ctx)
      ..findProxy = (_) => 'DIRECT';
    client.connectionTimeout = const Duration(seconds: 5);
    try {
      return await (() async {
        final req = await client.openUrl(method, Uri.parse('$origin$path'));
        req.followRedirects = false;
        if (token != null) req.headers.set('Authorization', 'Bearer $token');
        if (file != null) {
          req.headers.contentType = contentType ?? ContentType.binary;
          req.contentLength = await file.length();
          await req.addStream(file.openRead());
        } else if (jsonBody != null) {
          final bytes = utf8.encode(jsonEncode(jsonBody));
          req.headers.contentType = ContentType.json;
          req.contentLength = bytes.length;
          req.add(bytes);
        }
        final res = await req.close();
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in res) {
          if (bytes.length + chunk.length > limit) {
            throw const FactoryException('Ответ слишком большой');
          }
          bytes.add(chunk);
        }
        return http.Response.bytes(bytes.takeBytes(), res.statusCode,
            headers: {'content-type': res.headers.contentType.toString()});
      })()
          .timeout(deadline);
    } finally {
      client.close(force: true);
    }
  }
}
