import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'QRScanPage.dart';
import 'camera_screen_sklad.dart';
import 'factory_api.dart';
import 'internal_defect_submission.dart';
import 'tehhclass.dart';

int? internalDetailId(String scan) {
  final text = scan.trim();
  if (!RegExp(r'^3[0-9]{9}$').hasMatch(text)) return null;
  final id = int.parse(text) - 3000000000;
  return id > 0 ? id : null;
}

class _Detail {
  final int id, order;
  final String name, position, note;

  _Detail(Map row)
      : id = row['ID'] as int,
        order = row['CUSTOMID'] as int,
        name = (row['NAME'] as String? ?? '').trim(),
        note = (row['PRIM'] as String? ?? '').trim(),
        position = [
          (row['POSITIO_LETTER'] as String? ?? '').trim(),
          if (row['POSITIO'] != null) row['POSITIO'].toString(),
        ].where((part) => part.isNotEmpty).join('_');

  String get title => name.isEmpty ? 'Без названия' : name;
  String get label => position.isEmpty ? '—' : position;
}

class InternalDefectsPage extends StatefulWidget {
  const InternalDefectsPage({
    super.key,
    required this.active,
    required this.cameras,
    this.scans,
    this.fetch = FactoryApi.data,
    this.submit = submitInternalDefect,
    this.pickPhotos,
  });

  final bool active;
  final List<CameraDescription> cameras;
  final Stream<String>? scans;
  final Future<dynamic> Function(String) fetch;
  final Future<int> Function(Map<String, Object>) submit;
  final Future<List<File>?> Function()? pickPhotos;

  @override
  State<InternalDefectsPage> createState() => _InternalDefectsPageState();
}

class _InternalDefectsPageState extends State<InternalDefectsPage> {
  final _order = TextEditingController();
  final _comment = TextEditingController();
  final _photos = <File>[];
  final _subscriptions = <StreamSubscription<dynamic>>[];
  _Detail? _detail;
  bool _repairable = false;
  bool _loading = false;
  bool _saving = false;
  int? _savedId;
  String? _submitError;
  bool get _busy => _loading || _saving;
  bool get _orderMatches => int.tryParse(_order.text.trim()) == _detail?.order;

  String? _commentError(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Опишите брак';
    if (text.length > 255) return 'Максимум 255 символов';
    return null;
  }

  String? _error;
  int _request = 0;

  bool get _visible =>
      mounted && widget.active && ModalRoute.of(context)?.isCurrent == true;
  bool get _dirty =>
      _repairable || _comment.text.trim().isNotEmpty || _photos.isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (widget.scans != null) {
      _subscriptions.add(widget.scans!.listen(_onScan));
    } else {
      _subscriptions.add(tehhclass.receiver.messages.listen((event) {
        final data = event.data;
        final code =
            data?['SCAN_BARCODE1'] ?? data?['scandata'] ?? data?['value'];
        if (code is String || code is int) _onScan(code.toString());
      }));
      _subscriptions
          .add(tehhclass.dw.onScanResult.listen((e) => _onScan(e.data)));
    }
  }

  @override
  void didUpdateWidget(InternalDefectsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active && oldWidget.active) {
      ++_request;
      _loading = false;
    }
  }

  @override
  void dispose() {
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _order.dispose();
    _comment.dispose();
    super.dispose();
  }

  void _onScan(String value) {
    if (!_visible ||
        _busy ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final id = internalDetailId(value);
    if (id == null) {
      setState(() => _error = 'Это не штрихкод детали. Проверьте этикетку.');
      return;
    }
    _lookup(id: id);
  }

  Future<void> _scanCamera() async {
    FocusScope.of(context).unfocus();
    final value = await Navigator.push<String>(
        context,
        MaterialPageRoute(
            builder: (_) => const QRScanPage(title: 'Штрихкод детали')));
    if (value != null) _onScan(value);
  }

  Future<void> _lookup({int? id}) async {
    if (!_visible || _busy) return;
    final order = _order.text.trim();
    if (id == null &&
        (!RegExp(r'^\d{5,6}$').hasMatch(order) || int.parse(order) == 0)) {
      setState(() => _error = 'Введите номер заказа из 5 или 6 цифр.');
      return;
    }
    FocusScope.of(context).unfocus();
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final path = Uri(
          path: '/v2/internal-defects/details',
          queryParameters:
              id == null ? {'order': order} : {'id': id.toString()});
      final rows = await widget.fetch(path.toString());
      if (!mounted || !_visible || request != _request) return;
      setState(() => _loading = false);
      final details = (rows as List).map((row) => _Detail(row as Map)).toList();
      if (details.isEmpty) {
        setState(() => _error = id == null
            ? 'По заказу $order детали не найдены.'
            : 'Деталь с ID $id не найдена.');
        return;
      }
      if (id != null
          ? details.length != 1 || details.single.id != id
          : details.any((d) => d.order != int.parse(order))) {
        throw const FormatException();
      }
      final selected = id != null
          ? details.single
          : await showDialog<_Detail>(
              context: context,
              builder: (_) => _DetailDialog(order: order, details: details),
            );
      if (selected == null || !_visible || request != _request) return;
      await _select(selected);
    } on FactoryException catch (e) {
      if (mounted && request == _request) setState(() => _error = e.message);
    } catch (_) {
      if (mounted && request == _request) {
        setState(
            () => _error = 'Не удалось загрузить детали. Повторите поиск.');
      }
    } finally {
      if (mounted && request == _request && _loading) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _select(_Detail? next) async {
    if (_saving) return;
    if (next != null && next.id == _detail?.id && _savedId == null) {
      setState(() => _order.text = next.order.toString());
      return;
    }
    if (_dirty && (_savedId == null || _photos.isNotEmpty)) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
              _savedId == null ? 'Сбросить черновик?' : 'Убрать фотографии?'),
          content: Text(_savedId == null
              ? 'Примечание, отметка и фотографии текущей детали будут убраны из формы.'
              : 'Брак уже зарегистрирован. Фото хранятся только в форме и будут убраны.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Оставить')),
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Сбросить')),
          ],
        ),
      );
      if (discard != true || !_visible) return;
    }
    setState(() {
      _detail = next;
      _order.text = next?.order.toString() ?? '';
      _comment.clear();
      _photos.clear();
      _repairable = false;
      _error = null;
      _savedId = null;
      _submitError = null;
    });
  }

  Future<void> _send() async {
    final detail = _detail;
    final comment = _comment.text.trim();
    if (!_visible ||
        _busy ||
        _savedId != null ||
        detail == null ||
        !_orderMatches ||
        _commentError(comment) != null) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _submitError = null;
    });
    try {
      final id = await widget.submit({
        'order': detail.order,
        'detailId': detail.id,
        'comment': comment,
        'repairable': _repairable,
      });
      if (id <= 0) throw const FormatException();
      if (mounted) setState(() => _savedId = id);
    } catch (e) {
      if (mounted) {
        setState(() => _submitError = e is FactoryException
            ? e.message
            : 'Нет подтверждения. Повторите отправку с теми же данными.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<List<File>?> _capture() async {
    if (widget.cameras.isEmpty) {
      final files = await FilePicker.platform
          .pickFiles(type: FileType.image, allowMultiple: true);
      return files?.paths.whereType<String>().map(File.new).toList();
    }
    return Navigator.push<List<File>>(
        context,
        MaterialPageRoute(
          builder: (_) => camera_screen_sklad(
            name: _detail!.order.toString(),
            cameras: widget.cameras,
            draftOnly: true,
          ),
        ));
  }

  Future<void> _addPhotos() async {
    FocusScope.of(context).unfocus();
    final current = _detail;
    try {
      final files = await (widget.pickPhotos ?? _capture)();
      if (!mounted || current != _detail || files == null) return;
      setState(() => _photos.addAll(files));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Не удалось добавить фото. Повторите попытку.')));
      }
    }
  }

  Future<void> _preview(int index) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            title: Text('Фото ${index + 1} из ${_photos.length}'),
            actions: [
              IconButton(
                tooltip: 'Убрать из черновика',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => Navigator.pop(context, true),
              ),
            ],
          ),
          body: Center(
              child: InteractiveViewer(
            child: Image.file(_photos[index],
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Text('Фото недоступно',
                    style: TextStyle(color: Colors.white))),
          )),
        ),
      ),
    );
    if (remove == true && mounted) setState(() => _photos.removeAt(index));
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Внутренние браки', style: TextStyle(fontSize: 20)),
        actions: [
          IconButton(
            tooltip: 'Сканировать штрихкод',
            icon: const Icon(CupertinoIcons.barcode_viewfinder, size: 28),
            onPressed: _busy ? null : _scanCamera,
          ),
        ],
      ),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _order,
            readOnly: _busy,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.search,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) {
              if (detail != null || _error != null) {
                setState(() => _error = null);
              }
            },
            onSubmitted: (_) => _lookup(),
            decoration: InputDecoration(
              labelText: 'Номер заказа',
              errorText: _error,
              errorMaxLines: 3,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: 'Найти детали',
                onPressed: _busy ? null : () => _lookup(),
                icon: const Icon(Icons.search),
              ),
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (detail == null && !_loading) ...[
            const SizedBox(height: 52),
            Center(
              child: IconButton(
                icon: const Icon(CupertinoIcons.barcode_viewfinder),
                iconSize: 56,
                color: theme.colorScheme.primary,
                tooltip: 'Открыть камеру',
                onPressed: _scanCamera,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
                'Отсканируйте штрихкод детали или найдите её по номеру заказа.',
                textAlign: TextAlign.center),
          ],
          if (detail != null) ...[
            const SizedBox(height: 16),
            Card(
              margin: EdgeInsets.zero,
              elevation: 0,
              color: theme.colorScheme.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 6, 14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Expanded(
                            child: Text(
                                'Заказ ${detail.order}   ·   Позиция ${detail.label}',
                                style: theme.textTheme.labelLarge)),
                        IconButton(
                            tooltip: 'Сбросить выбор',
                            icon: const Icon(Icons.close),
                            onPressed: _busy ? null : () => _select(null)),
                      ]),
                      Text(detail.title, style: theme.textTheme.titleMedium),
                      Text('ID ${detail.id}', style: theme.textTheme.bodySmall),
                      if (detail.note.isNotEmpty) Text(detail.note),
                    ]),
              ),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: ValueKey(detail.id),
              controller: _comment,
              maxLength: 255,
              readOnly: _busy || _savedId != null,
              onChanged: (_) => setState(() => _submitError = null),
              minLines: 2,
              maxLines: 5,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: _commentError,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: 'Примечание *',
                hintText: 'Например, скол на кромке',
                alignLabelWithHint: true,
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('Исправимый брак'),
              value: _repairable,
              onChanged: _busy || _savedId != null
                  ? null
                  : (value) => setState(() {
                        _repairable = value == true;
                        _submitError = null;
                      }),
            ),
            OutlinedButton.icon(
              onPressed: _busy || _savedId != null ? null : _addPhotos,
              icon: const Icon(Icons.add_a_photo_outlined),
              label: const Text('Добавить фото'),
            ),
            if (_photos.isNotEmpty)
              SizedBox(
                  height: 90,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    scrollDirection: Axis.horizontal,
                    itemCount: _photos.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) => InkWell(
                      onTap: _saving ? null : () => _preview(i),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(_photos[i],
                            width: 74,
                            height: 74,
                            cacheWidth: 240,
                            fit: BoxFit.cover,
                            semanticLabel: 'Фото ${i + 1}',
                            errorBuilder: (_, __, ___) => const SizedBox.square(
                                dimension: 74,
                                child: Icon(Icons.broken_image_outlined))),
                      ),
                    ),
                  )),
            const SizedBox(height: 12),
            if (_savedId != null) ...[
              Text('Брак №$_savedId зарегистрирован',
                  style: theme.textTheme.titleMedium),
              FilledButton(
                  onPressed: _busy ? null : () => _select(null),
                  child: const Text('Новый брак')),
            ] else ...[
              if (!_orderMatches)
                const Text('Номер заказа изменился. Выберите деталь заново.'),
              if (_submitError != null)
                Text(_submitError!,
                    style: TextStyle(color: theme.colorScheme.error)),
              FilledButton(
                onPressed: _busy ||
                        !_orderMatches ||
                        _commentError(_comment.text) != null
                    ? null
                    : _send,
                child: Text(_saving ? 'Отправка…' : 'Отправить'),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _DetailDialog extends StatefulWidget {
  const _DetailDialog({required this.order, required this.details});

  final String order;
  final List<_Detail> details;

  @override
  State<_DetailDialog> createState() => _DetailDialogState();
}

class _DetailDialogState extends State<_DetailDialog> {
  String _filter = '';
  String _normalize(String s) => s.trim().toLowerCase().replaceAll('ё', 'е');

  @override
  Widget build(BuildContext context) {
    final results = _filter.isEmpty
        ? widget.details
        : widget.details
            .where((d) => _normalize(d.title).contains(_filter))
            .toList();
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 4),
            child: Row(children: [
              Expanded(
                  child: Text(
                      'Заказ ${widget.order} · деталей ${results.length}',
                      style: Theme.of(context).textTheme.titleMedium)),
              const CloseButton(),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: TextField(
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.filter_list),
                labelText: 'Название детали',
                border: OutlineInputBorder(),
              ),
              onChanged: (s) => setState(() => _filter = _normalize(s)),
            ),
          ),
          Expanded(
              child: results.isEmpty
                  ? const Center(child: Text('Нет подходящих деталей'))
                  : ListView.separated(
                      key: ValueKey(_filter),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: results.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = results[index];
                        return ListTile(
                          key: ValueKey(item.id),
                          title: Text('${item.label}   ·   ${item.title}'),
                          subtitle: Text([
                            'ID ${item.id}',
                            if (item.note.isNotEmpty) item.note
                          ].join(' · ')),
                          onTap: () => Navigator.pop(context, item),
                        );
                      },
                    )),
        ],
      ),
    );
  }
}
