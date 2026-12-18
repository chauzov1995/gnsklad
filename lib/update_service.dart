import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

class UpdateRelease {
  final String version;
  final int? build;
  const UpdateRelease(this.version, this.build);

  factory UpdateRelease.parse(String body, {bool factoryManifest = false}) {
    final text = body.trim();
    String version;
    int? build;
    if (text.startsWith('{')) {
      final data = jsonDecode(text);
      if (data is! Map<String, dynamic> ||
          data['version'] is! String ||
          (factoryManifest &&
              data['applicationId'] != 'com.nchauzov.gn.gnsklad')) {
        throw const FormatException('Некорректное описание обновления');
      }
      version = data['version'] as String;
      build = int.tryParse('${data['build']}');
      if (build == null || build <= 0) {
        throw const FormatException('Некорректный номер сборки');
      }
    } else {
      if (factoryManifest) {
        throw const FormatException('Ожидался манифест Склада');
      }
      version = text;
    }
    if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
      throw const FormatException('Некорректная версия на сервере');
    }
    return UpdateRelease(version, build);
  }

  bool isNewerThan(String currentVersion, int currentBuild) {
    if (build != null) return build! > currentBuild;
    final latest = version.split('.').map(int.parse).toList();
    final current = currentVersion.split('.').map(int.parse).toList();
    if (current.length != 3) return false;
    for (var i = 0; i < 3; i++) {
      if (latest[i] != current[i]) return latest[i] > current[i];
    }
    return false;
  }
}

enum UpdateSource {
  factory('http://172.16.4.104/apps/release.json',
      'http://172.16.4.104/apps/sklad.apk'),
  ecad('https://ecad.giulianovars.ru/appsklad/version.php?format=json',
      'https://ecad.giulianovars.ru/appsklad/app-release.apk');

  const UpdateSource(this.manifestUrl, this.apkUrl);
  final String manifestUrl;
  final String apkUrl;
}

Uri _freshUri(String url) {
  final uri = Uri.parse(url);
  return uri.replace(queryParameters: {
    ...uri.queryParameters,
    't': DateTime.now().millisecondsSinceEpoch.toString(),
  });
}

Future<UpdateRelease> _fetchRelease(
    http.Client client, UpdateSource source) async {
  final request = http.Request('GET', _freshUri(source.manifestUrl))
    ..followRedirects = false
    ..headers['Cache-Control'] = 'no-cache';
  final response = await client.send(request);
  if (response.statusCode != 200) {
    throw HttpException('HTTP ${response.statusCode}');
  }
  final bytes = <int>[];
  await for (final chunk in response.stream) {
    if (bytes.length + chunk.length > 4096) {
      throw const FormatException('Слишком большой манифест');
    }
    bytes.addAll(chunk);
  }
  return UpdateRelease.parse(utf8.decode(bytes),
      factoryManifest: source == UpdateSource.factory);
}

typedef AvailableUpdate = ({UpdateSource source, UpdateRelease release});

Future<AvailableUpdate> findUpdate(http.Client Function() createClient,
    {Duration factoryTimeout = const Duration(seconds: 3)}) async {
  for (final source in UpdateSource.values) {
    final client = createClient();
    try {
      final release = await _fetchRelease(client, source).timeout(
          source == UpdateSource.factory
              ? factoryTimeout
              : const Duration(seconds: 15));
      return (source: source, release: release);
    } on Exception {
      if (source == UpdateSource.ecad) rethrow;
    } finally {
      client.close();
    }
  }
  throw StateError('Не задан источник обновлений');
}

// Streaming keeps large APKs out of memory. Failed transfers leave no partial file.
Future<void> downloadUpdate(http.Client client, Uri uri, File file,
    void Function(double?) onProgress) async {
  try {
    final response = await client
        .send(http.Request('GET', uri)..followRedirects = false)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw HttpException('Сервер вернул ${response.statusCode}');
    }
    final length = response.contentLength;
    var received = 0;
    final sink = await file.open(mode: FileMode.write);
    try {
      await for (final chunk
          in response.stream.timeout(const Duration(seconds: 30))) {
        await sink.writeFrom(chunk);
        received += chunk.length;
        onProgress(length != null && length > 0
            ? (received / length).clamp(0.0, 1.0)
            : null);
      }
    } finally {
      await sink.close();
    }
    if (received == 0 || (length != null && received != length)) {
      throw const FormatException('APK скачан не полностью');
    }
  } catch (_) {
    if (await file.exists()) await file.delete();
    rethrow;
  }
}

class UpdateService extends ChangeNotifier {
  UpdateService({
    http.Client Function()? createClient,
    Future<Directory> Function()? cacheDirectory,
    Future<void> Function(String)? openInstaller,
  })  : _client = createClient ?? _createClient,
        _cache = cacheDirectory ?? getTemporaryDirectory,
        _open = openInstaller ?? _openInstaller;

  static const _apk = MethodChannel('gnsklad/apk');
  static const _permissions = MethodChannel('gnsklad/updates');
  static const checkInterval = Duration(minutes: 15);
  static http.Client _createClient() => IOClient(
      HttpClient()..badCertificateCallback = (cert, host, port) => false);

  final http.Client Function() _client;
  final Future<Directory> Function() _cache;
  final Future<void> Function(String) _open;
  bool _checking = false;
  bool _installing = false;
  DateTime? _lastCheck;
  ({File file, UpdateRelease release})? _ready;

  UpdateRelease? get ready => _ready?.release;
  bool get installing => _installing;

  // Android verifies package name, signer, version and upgrade direction.
  // Legacy manifests omit the build number, so use the one from the APK.
  Future<UpdateRelease> _verify(File file, UpdateRelease expected) async {
    final build = await _apk.invokeMethod<int>('validateApk', {
      'path': file.path,
      'version': expected.version,
      'build': expected.build,
    });
    if (build == null ||
        build <= 0 ||
        (expected.build != null && build != expected.build)) {
      throw const FormatException('Не удалось проверить сборку');
    }
    return UpdateRelease(expected.version, build);
  }

  static Future<void> _remove(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (error) {
      debugPrint('Не удалось очистить кэш обновлений: $error');
    }
  }

  Future<void> _restore(Directory dir, int installed) async {
    // Only completed downloads have a versioned name. A terminated process
    // can leave a partial APK, but it can never become an install candidate.
    final pattern = RegExp(r'^(\d+\.\d+\.\d+)-(\d+)\.apk$');
    await for (final file in dir.list(followLinks: false)) {
      if (file is! File) continue;
      final match = pattern.firstMatch(file.uri.pathSegments.last);
      if (match == null) continue;
      final build = int.tryParse(match[2]!);
      if (build == null || build <= (ready?.build ?? installed)) {
        await _remove(file);
        continue;
      }
      try {
        final verified = await _verify(file, UpdateRelease(match[1]!, build));
        final previous = _ready;
        _ready = (file: file, release: verified);
        if (previous != null) await _remove(previous.file);
      } on PlatformException {
        await _remove(file);
      } on FormatException {
        await _remove(file);
      }
    }
    if (_ready != null) notifyListeners();
  }

  Future<void> checkForUpdate({bool force = false}) async {
    if (_checking || _installing) return;
    if (!force &&
        _lastCheck != null &&
        DateTime.now().difference(_lastCheck!) < checkInterval) {
      return;
    }
    _checking = true;
    _lastCheck = DateTime.now();
    try {
      final info = await PackageInfo.fromPlatform();
      final installed = int.parse(info.buildNumber);
      final dir = Directory('${(await _cache()).path}/sklad-updates');
      await dir.create(recursive: true);
      final partial = File('${dir.path}/pending.apk');
      await _remove(partial);
      if (_ready != null && !await _ready!.file.exists()) {
        _ready = null;
        notifyListeners();
      }
      if (_ready == null) await _restore(dir, installed);

      final update = await findUpdate(_client);
      final release = update.release;
      final previous = _ready;
      if (_installing ||
          !release.isNewerThan(info.version, installed) ||
          (previous != null &&
              !release.isNewerThan(
                  previous.release.version, previous.release.build!))) {
        return;
      }

      final client = _client();
      try {
        await downloadUpdate(
            client, _freshUri(update.source.apkUrl), partial, (_) {});
        final verified = await _verify(partial, release);
        if (_installing || verified.build! <= (ready?.build ?? installed)) {
          return;
        }
        final target = await partial
            .rename('${dir.path}/${verified.version}-${verified.build}.apk');
        _ready = (file: target, release: verified);
        notifyListeners();
        if (previous != null && !_installing) await _remove(previous.file);
      } finally {
        client.close();
        await _remove(partial);
      }
    } catch (e) {
      // Connectivity and download errors must not interrupt an operator.
      debugPrint('Не удалось подготовить обновление: $e');
    } finally {
      _checking = false;
    }
  }

  static Future<void> _openInstaller(String path) async {
    final result = await OpenFilex.open(path,
        type: 'application/vnd.android.package-archive');
    if (result.type != ResultType.done) {
      throw FormatException('Не удалось открыть установщик: ${result.message}');
    }
  }

  // This is the only path to Android's permission UI and package installer.
  Future<String?> install() async {
    final selected = _ready;
    if (selected == null || _installing) return null;
    _installing = true;
    notifyListeners();
    try {
      final allowed =
          await _permissions.invokeMethod<bool>('requestInstallPermission');
      if (allowed != true) {
        return 'Разрешите установку обновлений для приложения «Склад» и повторите попытку.';
      }
      try {
        if (!await selected.file.exists()) throw const FormatException();
        await _verify(selected.file, selected.release);
      } catch (_) {
        if (_ready == selected) _ready = null;
        await _remove(selected.file);
        _lastCheck = null;
        return 'Файл обновления недоступен. Приложение скачает его заново.';
      }
      await _open(selected.file.path);
      return null;
    } catch (e) {
      return 'Не удалось открыть установщик. Повторите попытку.';
    } finally {
      _installing = false;
      notifyListeners();
    }
  }
}
