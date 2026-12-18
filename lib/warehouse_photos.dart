import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'factory_api.dart';

class PhotoProblem implements Exception {
  final String message;
  const PhotoProblem(this.message);
  @override
  String toString() => message;
}

class PhotoCancelled implements Exception {
  final String order, name;
  const PhotoCancelled(this.order, this.name);
}

class PhotoApi {
  @visibleForTesting
  static var transport = FactoryApi.request;
  static Future<Uint8List> request(String path,
      {File? file,
      int? owner,
      Map<String, Object?>? jsonBody,
      String? method,
      ContentType? contentType,
      int maxResponseBytes = 32 * 1024 * 1024,
      Duration deadline = const Duration(seconds: 55)}) async {
    if (owner != null && owner != FactoryApi.actor) {
      throw const PhotoProblem(
          'Снимок ожидает входа сотрудника, который его сделал.');
    }
    final res = await transport(path,
        method: method ?? (file == null ? 'GET' : 'PUT'),
        expectedToken: FactoryApi.sessionToken,
        file: file,
        jsonBody: jsonBody,
        contentType: contentType,
        limit: maxResponseBytes,
        deadline: deadline);
    final bytes = res.bodyBytes;
    if (res.statusCode == 410 && file != null) {
      final r = jsonDecode(utf8.decode(bytes));
      if (r is Map &&
          r['error'] == 'photo_deleted' &&
          r['order'] is String &&
          r['name'] is String) {
        throw PhotoCancelled(r['order'], r['name']);
      }
    }
    if (res.statusCode != 200 && res.statusCode != 201) {
      String code = '';
      try {
        code = jsonDecode(utf8.decode(bytes))['error'] as String;
      } catch (_) {}
      if (code == 'photo_too_old') {
        throw const PhotoProblem(
            'Удалить фото можно только в течение 24 часов после съёмки.');
      }
      if (code == 'photo_date_unknown') {
        throw const PhotoProblem(
            'У этого фото не сохранена дата съёмки, поэтому удалить его нельзя.');
      }
      const reasons = {
        'defect_delete_denied':
            'Для удаления этого фото брака нужно отдельное разрешение.',
        'supplier_catalog_unavailable':
            'справочник поставщиков ещё не подключён на фабрике',
        'supplier_catalog_unverified': 'справочник поставщиков не подтверждён',
        'ambiguous_supplier_catalog':
            'совпадают папки разных поставщиков, требуется проверка справочника',
        'supplier_not_found': 'поставщик отсутствует в справочнике фабрики',
        'supplier_folder_changed':
            'папка поставщика изменилась, требуется проверка',
        'invalid_pdf': 'PDF повреждён или не поддерживается',
        'invalid_document_metadata':
            'неверная дата или идентификатор документа',
        'ambiguous_order': 'несколько папок заказа',
        'order_missing': 'нет папки заказа',
        'storage_unavailable': 'хранилище недоступно',
        'invalid_image': 'неподдерживаемое изображение',
        'file_conflict': 'конфликт архивной копии',
        'id_conflict': 'конфликт идентификатора',
        'order_moved': 'папка заказа перемещена',
        'upload_busy': 'снимок ещё обрабатывается, повторите удаление',
        'not_found': 'снимок не найден',
        'too_large': 'слишком большой файл'
      };
      throw PhotoProblem(
          'HTTP ${res.statusCode}: ${reasons[code] ?? 'нет подтверждения'}');
    }
    return bytes;
  }

  static String listPath(String order, {bool cutting = false}) =>
      '/v1/warehouse/$order/${cutting ? 'cutting-photos' : 'photos'}';
  static Future<void> delete(String order, String name) async {
    final r = jsonDecode(utf8.decode(await request(
        '${listPath(order)}/${Uri.encodeComponent(name)}',
        method: 'DELETE')));
    if (r is! Map ||
        r['deleted'] != true ||
        r['order'] != order ||
        r['name'] != name) {
      throw const PhotoProblem('Сервер не подтвердил удаление снимка');
    }
  }

  static Future<List<String>> list(String order,
          {bool cutting = false}) async =>
      (jsonDecode(utf8.decode(await request(listPath(order, cutting: cutting))))
              as List)
          .cast<String>();
  static Future<void> upload(PhotoJob j, {bool cutting = false}) async {
    if (cutting && j.politon != 0) {
      throw const PhotoProblem('Неверная папка для фото раскроя');
    }
    int? capturedAt, owner;
    try {
      final metadata = jsonDecode(await j.source.readAsString());
      owner = metadata['actor'] as int?;
      if (metadata['capturedAt'] is int) capturedAt = metadata['capturedAt'];
    } catch (_) {/* Older queue entries have no verified capture timestamp. */}
    final expected = (await sha256.bind(j.file.openRead()).first).toString();
    final params = {
      if (!cutting) 'politon': j.politon.toString(),
      if (capturedAt != null) 'capturedAt': capturedAt.toString(),
    };
    final uri = Uri(
        path: '${listPath(j.order, cutting: cutting)}/${j.id}',
        queryParameters: params.isEmpty ? null : params);
    final r = jsonDecode(
        utf8.decode(await request(uri.toString(), file: j.file, owner: owner)));
    if (r is! Map ||
        r['saved'] != true ||
        r['id'] != j.id ||
        r['order'] != j.order ||
        (cutting && r['collection'] != 'cutting-photos') ||
        r['politon'] != j.politon ||
        r['sourceSha256'] != expected ||
        r['name'] != '${j.order}_${j.id}.jpg' ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(r['jpegSha256'].toString())) {
      throw const PhotoProblem('Сервер не подтвердил сохранение файла');
    }
  }
}

class PhotoJob {
  final Directory dir;
  final String order, id;
  final int politon, created;
  PhotoJob(this.dir, this.order, this.id, this.politon, this.created);
  File get file => File('${dir.path}/photo');
  File get draft => File('${dir.path}/draft');
  File get attempt => File('${dir.path}/attempt.json');
  File get source => File('${dir.path}/source.json');
  Future<void> record(Map data) async {
    final tmp = File('${dir.path}/attempt.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(attempt.path);
  }

  Future<Map> state() async {
    try {
      return jsonDecode(await attempt.readAsString()) as Map;
    } catch (_) {
      return {};
    }
  }
}

class WarehouseQueue extends ChangeNotifier {
  final Directory root;
  final Future<void> Function(PhotoJob) deliver;
  WarehouseQueue(this.root, {this.deliver = PhotoApi.upload});
  WarehouseQueue.forCutting(this.root)
      : deliver = ((job) => PhotoApi.upload(job, cutting: true));
  static late WarehouseQueue instance;
  static late WarehouseQueue cutting;
  static Future<void> start() async {
    final base = (await getApplicationSupportDirectory()).path;
    instance = WarehouseQueue(Directory('$base/warehouse-v1'));
    // Keep the destination across restarts, including recovery of drafts.
    cutting = WarehouseQueue.forCutting(Directory('$base/cutting-v1'));
    await instance.startDelivery();
    await cutting.startDelivery();
  }

  Future<void> startDelivery() async {
    await recover();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => kick());
    kick();
  }

  Timer? _timer;
  bool _busy = false;
  final _rng = Random.secure();
  static final orderPattern = RegExp(r'^\d{5,6}$');
  Future<List<PhotoJob>> jobs({String? order}) async {
    final out = <PhotoJob>[];
    await for (final e in root.list()) {
      if (e is! Directory) continue;
      final m = RegExp(r'^(\d{5,6})_(\d+)_(0|1)_([0-9a-f]{32})$')
          .firstMatch(e.uri.pathSegments.where((s) => s.isNotEmpty).last);
      if (m == null || (order != null && order != m[1])) continue;
      final j = PhotoJob(e, m[1]!, m[4]!, int.parse(m[3]!), int.parse(m[2]!));
      if (await j.file.exists() ||
          await j.draft.exists() ||
          await j.source.exists()) {
        out.add(j);
      }
    }
    return out..sort((a, b) => a.created.compareTo(b.created));
  }

  Future<void> recover() async {
    await root.create(recursive: true);
    for (final j in await jobs()) {
      try {
        if (await j.file.exists()) continue;
        if (!await j.draft.exists()) {
          final meta = jsonDecode(await j.source.readAsString());
          final tmp = File('${j.dir.path}/writing');
          if (!await tmp.exists() || await tmp.length() != meta['size']) {
            final original = File(meta['path'] as String);
            await _copy(original, tmp);
          }
          if (await tmp.length() != meta['size']) {
            throw const PhotoProblem('Неполная локальная копия');
          }
          await tmp.rename(j.draft.path);
        }
        await j.draft.rename(j.file.path);
      } catch (_) {
        await j.record({
          'error': 'Прервана локальная запись: нужен исходный снимок'
        }).catchError((_) {});
      }
    }
  }

  Future<void> _copy(File source, File tmp) async {
    final h = await tmp.open(mode: FileMode.write);
    try {
      await for (final b in source.openRead()) {
        await h.writeFrom(b);
      }
      await h.flush();
    } finally {
      await h.close();
    }
  }

  Future<PhotoJob> stage(String order, int politon, File source,
      {int? capturedAt, String? detail}) async {
    if (!orderPattern.hasMatch(order) || (politon != 0 && politon != 1)) {
      throw const PhotoProblem('Неверный заказ');
    }
    final owner = FactoryApi.actor;
    final id = List.generate(
        16, (_) => _rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final time = DateTime.now().millisecondsSinceEpoch;
    final j = PhotoJob(
        Directory('${root.path}/${order}_${time}_${politon}_$id'),
        order,
        id,
        politon,
        time);
    await j.dir.create();
    final tmp = File('${j.dir.path}/writing');
    await j.source.writeAsString(
        jsonEncode({
          if (owner != null) 'actor': owner,
          'path': source.path,
          'size': await source.length(),
          'capturedAt': capturedAt,
          if (detail != null) 'detail': detail
        }),
        flush: true);
    await _copy(source, tmp);
    if (await tmp.length() != await source.length()) {
      throw const PhotoProblem('Неполная локальная копия');
    }
    await tmp.rename(j.draft.path);
    notifyListeners();
    return j;
  }

  Future<void> confirm(Iterable<PhotoJob> items) async {
    for (final j in items) {
      if (await j.draft.exists()) await j.draft.rename(j.file.path);
    }
    notifyListeners();
    kick();
  }

  Future<void> discardDraft(PhotoJob job) async {
    final parent = await job.dir.parent.resolveSymbolicLinks();
    if (parent != await root.resolveSymbolicLinks() ||
        await FileSystemEntity.isLink(job.dir.path) ||
        await job.file.exists() ||
        !await job.draft.exists()) {
      throw const PhotoProblem('Этот снимок уже передан в очередь отправки');
    }
    // Atomic rename makes the user's choice survive a crash during cleanup.
    final discarded = await job.dir.rename('${job.dir.path}.discarded');
    notifyListeners();
    try {
      await discarded.delete(recursive: true);
    } on FileSystemException {
      // This directory is deliberately excluded from recovery and uploads.
    }
  }

  void kick() {
    unawaited(drain().catchError((Object e) {
      debugPrint('warehouse queue: ${e.runtimeType}');
    }));
  }

  Future<void> drain() async {
    if (_busy) return;
    _busy = true;
    try {
      for (final j in await jobs()) {
        if (!await j.file.exists()) continue;
        final prev = await j.state();
        final now = DateTime.now().millisecondsSinceEpoch;
        if ((prev['next'] ?? 0) > now) continue;
        try {
          await j.record({...prev, 'last': now, 'status': 'sending'});
          await deliver(j);
          await j.dir.delete(recursive: true);
          debugPrint('warehouse saved ${j.order} ${j.id}');
        } catch (e) {
          if (e is PhotoCancelled &&
              e.order == j.order &&
              e.name == '${j.order}_${j.id}.jpg') {
            await j.dir.delete(recursive: true);
            debugPrint('warehouse deletion confirmed ${j.order} ${j.id}');
            notifyListeners();
            continue;
          }
          final count = (prev['count'] as int? ?? 0) + 1;
          final message = e is PhotoProblem
              ? e.message
              : 'Нет связи или подтверждения сервера';
          await j.record({
            'status': 'error',
            'count': count,
            'last': now,
            'next': now + min(120, 5 * (1 << min(count, 5))) * 1000,
            'error': message
          }).catchError((_) {});
          debugPrint('warehouse retained ${j.order} ${j.id}: $message');
        }
        notifyListeners();
      }
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
