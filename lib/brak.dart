import 'dart:async';
import 'dart:convert';

import 'package:camera/camera.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:gnsklad/camera_screen_sklad.dart';
import 'package:gnsklad/main.dart';
import 'package:gnsklad/photoobzor.dart';
import 'package:gnsklad/tehhclass.dart';
import 'package:intl/intl.dart';

import 'brak_delete.dart';
import 'code_scanner.dart';
import 'defect_photos.dart';
import 'factory_api.dart';
import 'navigation_settings.dart' show glassDefectsSection;

// Existing glass labels carry both the salon/order number and the article.
// A numeric part ID alone cannot identify the glass in this workflow.
({String order, String article})? parseGlassCode(String text) {
  try {
    final data = jsonDecode(text);
    if (data is! Map) return null;
    final number = data['number'];
    final article = data['article'];
    if (number is! String ||
        article is! String ||
        article.trim().isEmpty ||
        article.length > 128 ||
        RegExp(r'[\x00-\x1f]').hasMatch(article)) {
      return null;
    }
    final order = RegExp(r'^[^_]+_([0-9]{5,6})(?![0-9])')
        .firstMatch(number.trim())
        ?.group(1);
    if (order == null || validateOrderCode(order) != null) return null;
    return (order: order, article: article.trim());
  } on FormatException {
    return null;
  }
}

// Define a custom Form widget.
class brak extends StatefulWidget {
  final List<CameraDescription> cameras;

  brak(this.cameras);

  @override
  _brakState createState() => _brakState();
}

class _brakState extends State<brak> with WidgetsBindingObserver {
  _brakState();

  late final StreamSubscription<String> _scans;
  bool _lookingUp = false;
  final TextEditingController _commentController = TextEditingController();
  String articul = "";
  String orderId = "";
  String name = "";
  int kolvo = 0;

  double _keyboardHeight = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _scans = hardwareScans.listen(_onScan);
    DefectPhotos.queue.addListener(_refreshPhotos);

    firstload();
  }

  int _photoRequest = 0;
  String? _photoOrder, _photoDetail;
  String? _photoError;
  int _waitingPhotos = 0;

  void _refreshPhotos() {
    if (mounted && articul.isNotEmpty) selectzakaz();
  }

  List<dynamic> photospisurl = [];
  List<dynamic> _brakHistory = [];
  bool _historyLoading = false;
  String? _historyError;
  String? _historyAccount;
  int _historyRequest = 0;
  bool _deletingBrak = false;

  @override
  void didUpdateWidget(covariant brak oldWidget) {
    super.didUpdateWidget(oldWidget);
    final account = '${tehhclass.user_id}:${tehhclass.user_nik}';
    if (_historyAccount != account) _loadBrakHistory();
  }

  Future<void> _loadBrakHistory() async {
    if (!mounted) return;
    final account = '${tehhclass.user_id}:${tehhclass.user_nik}';
    final request = ++_historyRequest;
    setState(() {
      if (_historyAccount != account) _brakHistory = [];
      _historyAccount = account;
      _historyLoading = tehhclass.user_nik.isNotEmpty;
      _historyError = null;
    });
    if (tehhclass.user_nik.isEmpty) return;
    try {
      final rows = await FactoryApi.data('/v2/defects');
      if (rows is! List) throw const FormatException('Ожидался список');
      if (!mounted || request != _historyRequest) return;
      setState(() => _brakHistory = rows);
    } catch (_) {
      if (!mounted || request != _historyRequest) return;
      setState(() => _historyError = 'Не удалось загрузить историю брака');
    } finally {
      if (mounted && request == _historyRequest) {
        setState(() => _historyLoading = false);
      }
    }
  }

  String _historyDate(dynamic value) {
    if (value == null) return '';
    final date = DateTime.tryParse(value.toString());
    return date == null
        ? value.toString()
        : DateFormat('dd.MM.yyyy').format(date);
  }

  Future<void> _deleteBrak(Map<dynamic, dynamic> row) async {
    if (_deletingBrak || _savingBrak || brakDeletionBlockedReason(row) != null)
      return;
    setState(() => _deletingBrak = true);
    final account = '${tehhclass.user_id}:${tehhclass.user_nik}';
    try {
      var reason = 'Ошибочное оформление';
      final confirmedReason = await showDialog<String>(
          context: context,
          builder: (ctx) => StatefulBuilder(
              builder: (ctx, updateDialog) => AlertDialog(
                    title: const Text('Удалить запись брака?'),
                    content: SingleChildScrollView(
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(
                          'Заказ №${row['MAGAZINEID']}\nАртикул: ${row['ART_MATERIAL']}\nКоличество: ${row['KOLVO']}\n\n'
                          'Запись о браке и добавленный к детали комментарий будут удалены. Фотографии сохранятся.'),
                      TextFormField(
                          initialValue: 'Ошибочное оформление',
                          maxLength: 255,
                          decoration: const InputDecoration(
                              labelText: 'Причина отмены'),
                          onChanged: (value) =>
                              updateDialog(() => reason = value.trim())),
                    ])),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('Отмена')),
                      TextButton(
                          onPressed: reason.isEmpty
                              ? null
                              : () => Navigator.pop(ctx, reason),
                          child: const Text('Удалить')),
                    ],
                  )));
      if (confirmedReason == null ||
          !mounted ||
          account != '${tehhclass.user_id}:${tehhclass.user_nik}') return;
      final data = await FactoryApi.data('/v2/defects/${row['ID']}/cancel',
          method: 'POST', body: {'reason': confirmedReason});
      final result = data is List && data.length == 1 ? data.first : data;
      if (result is! Map || ![0, 1].contains(result['DELETED_COUNT'])) {
        throw const FormatException('Нет подтверждения удаления');
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
        result['DELETED_COUNT'] == 1
            ? 'Запись брака удалена'
            : 'Эту запись уже нельзя удалить. История будет обновлена.',
      )));
      await _loadBrakHistory();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
        'Не удалось подтвердить удаление. Обновите историю перед повторной попыткой.',
      )));
      await _loadBrakHistory();
    } finally {
      if (mounted) setState(() => _deletingBrak = false);
    }
  }

  Widget _buildBrakHistory() {
    return RefreshIndicator(
      onRefresh: _loadBrakHistory,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 24, bottom: 24),
        children: [
          Center(
              child: IconButton(
            icon: const Icon(Icons.qr_code_scanner),
            iconSize: 40,
            tooltip: 'Открыть камеру',
            onPressed: _scanBusy ? null : _scanCamera,
          )),
          const SizedBox(height: 12),
          const Text('Отсканируйте код стекла', textAlign: TextAlign.center),
          const SizedBox(height: 24),
          const Text('Последние 10 записей',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          if (_historyLoading) const LinearProgressIndicator(),
          if (_historyError != null)
            Padding(
                padding: const EdgeInsets.all(16), child: Text(_historyError!)),
          if (!_historyLoading && _historyError == null && _brakHistory.isEmpty)
            const Padding(
                padding: EdgeInsets.all(16), child: Text('Записей пока нет')),
          for (final (index, row) in _brakHistory.indexed) ...[
            if (index > 0) const Divider(height: 1),
            ListTile(
              trailing: brakDeletionBlockedReason(row) != null
                  ? null
                  : IconButton(
                      tooltip: 'Удалить запись брака',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: _scanBusy || _historyLoading
                          ? null
                          : () => _deleteBrak(row),
                    ),
              title: Text(
                  'Заказ №${row['MAGAZINEID']} · ${row['ART_MATERIAL'] ?? 'Без артикула'}'),
              subtitle: Text([
                if (row['NAME'] != null) row['NAME'].toString(),
                'Количество: ${row['KOLVO']} · ${_historyDate(row['DATEINSERT'])}',
                if ((row['PRIM'] ?? '').toString().trim().isNotEmpty)
                  row['PRIM'].toString(),
              ].join('\n')),
            ),
          ],
        ],
      ),
    );
  }

  static const _wrongCode = 'Нужен код стекла с номером заказа и артикулом.';
  bool get _scanBusy => _savingBrak || _lookingUp || _deletingBrak;
  bool get _glassVisible =>
      tehhclass.selectedIndex == glassDefectsSection.id &&
      canReceiveScan(context);

  Future<void> _scanCamera() async {
    final code = await scanCode(context,
        title: 'Код стекла',
        validate: (text) => parseGlassCode(text) == null ? _wrongCode : null);
    if (code != null) await _onScan(code);
  }

  Future<void> _onScan(String code) async {
    if (!mounted || !_glassVisible || _scanBusy) return;
    final detail = parseGlassCode(code);
    if (detail == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text(_wrongCode)));
      return;
    }
    if (detail.order == orderId && detail.article == articul) return;
    setState(() => _lookingUp = true);
    try {
      final uri = Uri(
          path: '/v2/glass-detail',
          queryParameters: {'order': detail.order, 'article': detail.article});
      final rows = await FactoryApi.data(uri.toString()) as List;
      if (!mounted || !_glassVisible) return;
      if (rows.isEmpty) throw const FormatException();
      final nextName = (rows.first['NAMEF'] ?? '') as String;
      final nextQuantity = rows.first['KOLVO_S'] as int;
      if (_commentController.text.isNotEmpty) {
        final shouldProceed = await showDialog<bool>(
          context: context,
          builder: (BuildContext context) {
            return AlertDialog(
              title: const Text('Сменить деталь?'),
              content: const Text('Введённое замечание о браке будет потеряно.'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Отмена'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Сменить'),
                ),
              ],
            );
          },
        );

        if (shouldProceed != true || !mounted || !_glassVisible) return;
      }
      setState(() {
        _commentController.clear();
        kolvosel = 0;
        orderId = detail.order;
        articul = detail.article;
        name = nextName;
        kolvo = nextQuantity;
      });
      unawaited(selectzakaz());
    } catch (_) {
      if (!mounted || !_glassVisible) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Не удалось найти деталь. Проверьте связь и отсканируйте её ещё раз.')));
    } finally {
      if (mounted) setState(() => _lookingUp = false);
    }
  }

  @override
  void didChangeMetrics() {
    final bottomInset = WidgetsBinding.instance.window.viewInsets.bottom;

    if (_keyboardHeight > 0 && bottomInset == 0) {
      // Клавиатура была открыта и закрылась
      FocusScope.of(context).unfocus();
    }

    _keyboardHeight = bottomInset;
  }

  Future<void> selectzakaz() async {
    if (!mounted) return;
    final selected = articul, order = orderId, request = ++_photoRequest;
    if (_photoOrder != order || _photoDetail != selected) {
      setState(() {
        _photoOrder = order;
        _photoDetail = selected;
        photospisurl = [];
        _photoError = null;
        _waitingPhotos = 0;
      });
    }
    if (selected.isEmpty) return;
    bool current() =>
        mounted &&
        request == _photoRequest &&
        articul == selected &&
        orderId == order;
    try {
      final jobs = await DefectPhotos.queue.jobs(order: order);
      if (current()) setState(() => _waitingPhotos = jobs.length);
      final rows = await DefectPhotos.list(order: order, detail: selected);
      if (current())
        setState(() {
          photospisurl = rows;
          _photoError = null;
        });
    } catch (_) {
      if (current())
        setState(
            () => _photoError = 'Не удалось обновить фотографии с фабрики');
    }
  }

  @override
  void dispose() {
    _scans.cancel();
    _commentController.dispose();
    DefectPhotos.queue.removeListener(_refreshPhotos);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  firstload() async {
    _loadBrakHistory();
    DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
    AndroidDeviceInfo androidInfo = await deviceInfo.androidInfo;
    print(androidInfo.version.sdkInt);
    sdkver = androidInfo.version.sdkInt;
  }

  int kolvosel = 0;

  void _selectPage(int page) {
    setState(() {
      kolvosel = page;
      print(kolvosel);
    });
  }

  Future<void> sendbrak() async {
    if (_savingBrak) return;
    setState(() => _savingBrak = true);
    try {
      await _saveBrak();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text(
            'Не удалось подтвердить сохранение брака. Проверьте запись перед повторной отправкой.'),
      ));
    } finally {
      if (mounted) setState(() => _savingBrak = false);
    }
  }

  bool _savingBrak = false;

  Future<void> _saveBrak() async {
    final orderId = this.orderId;
    final articul = this.articul;
    final kolvosel = this.kolvosel;
    final comment = _commentController.text.trim();
    if (kolvosel == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не выбрано количество'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating, // плавающий стиль (по желанию)
        ),
      );

      return;
    }

    final actor = FactoryApi.actor;
    final key = jsonEncode([actor, orderId, articul, kolvosel, comment]);
    final requestId = await tehhclass.database.transaction((txn) async {
      final prev = await txn
          .query('pending_defects', where: 'draft=?', whereArgs: [key]);
      if (prev.isNotEmpty) return prev.first['request_id'] as String;
      final id = FactoryApi.newRequestId();
      await txn.insert('pending_defects', {'draft': key, 'request_id': id});
      return id;
    });
    if (actor == null || actor != FactoryApi.actor)
      throw const FactoryException('Сотрудник сменился.');
    final result = await FactoryApi.data('/v2/defects', method: 'POST', body: {
      'order': orderId,
      'article': articul,
      'quantity': kolvosel,
      'comment': comment,
      'requestId': requestId,
    });
    final cancelled = result['cancelled'] == true;
    if (!cancelled && result['id'] is! int) throw const FormatException();
    await tehhclass.database.delete('pending_defects',
        where: 'draft=? AND request_id=?', whereArgs: [key, requestId]);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
        cancelled ? 'Эта регистрация уже отменена.' : 'Успешно отправлено',
        style: TextStyle(color: Colors.white), // Белый текст
      ),
      backgroundColor: Colors.green,
      behavior: SnackBarBehavior.floating,
    ));

    setState(() {
      _commentController.text = "";
      this.articul = '';
    });

    await _loadBrakHistory();
  }

  void _insertTextAtCursor(String text) {
    // Устанавливаем фокус

    final textValue = _commentController.text;
    final selection = _commentController.selection;

    final newText = textValue.replaceRange(
      selection.start,
      selection.end,
      text,
    );

    final cursorPosition = selection.start + text.length;

    _commentController.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: cursorPosition),
    );
  }

  final words = ['брак', 'скол'];

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
        appBar: AppBar(
          title: Text(glassDefectsSection.label),
          actions: [
            ScanButton(onPressed: _scanBusy ? null : _scanCamera),
          ],
          bottom: _lookingUp
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(4),
                  child: LinearProgressIndicator(),
                )
              : null,
        ),
        body: Container(
          padding: EdgeInsets.symmetric(vertical: 0, horizontal: 10),
          child: articul == ''
              ? _buildBrakHistory()
              : ListView(
                  children: <Widget>[
                    Card(
                      child: ListTile(
                          title: Text(articul),
                          subtitle: Column(
                            children: [
                              Text(
                                  'Заказ: ${orderId}\n${name}\nКол-во: $kolvo'),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.start,
                                children: List.generate(kolvo > 7 ? 7 : kolvo,
                                    (index) {
                                  final pageNumber = index + 1;
                                  final isSelected = pageNumber == kolvosel;

                                  return Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 2.0),
                                    child: SizedBox(
                                      width: 32,
                                      height: 32,
                                      child: ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          backgroundColor: isSelected
                                              ? colors.primary
                                              : Colors.grey[300],
                                          foregroundColor: isSelected
                                              ? colors.onPrimary
                                              : Colors.black,
                                          textStyle:
                                              const TextStyle(fontSize: 12),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(6),
                                          ),
                                        ),
                                        onPressed: () =>
                                            _selectPage(pageNumber),
                                        child: Text('$pageNumber'),
                                      ),
                                    ),
                                  );
                                }),
                              )
                            ],
                          )),
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        FilledButton.icon(
                          onPressed: () async {
                            await Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (context) => camera_screen_sklad(
                                          name: orderId,
                                          cameras: widget.cameras,
                                          brak: true,
                                          iddetal: articul,
                                        )));

                            selectzakaz();
                          },
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 5),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          iconAlignment: IconAlignment.end,
                          icon: const Icon(Icons.photo_camera_rounded),
                          label: const Text('Добавить фото'),
                        )
                      ],
                    ),
                    SizedBox(
                      height: 7,
                    ),
                    TextField(
                      controller: _commentController,
                      //   focusNode: tehhclass.myFocusNode3,
                      maxLines: 2,
                      // textInputAction: TextInputAction.send,
                      // 👈 это покажет кнопку "Отправить"

                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        hintText: 'Примечание о браке',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: words.map((word) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2.0),
                          child: SizedBox(
                            width: 52,
                            height: 32,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                padding: EdgeInsets.zero,
                                backgroundColor: Colors.grey[300],
                                foregroundColor: Colors.black,
                                textStyle: const TextStyle(fontSize: 14),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(6),
                                ),
                              ),
                              onPressed: () {
                                _insertTextAtCursor(word + " ");
                              },
                              child: Text(word),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 16),
                    if (_waitingPhotos > 0)
                      Text(
                          'В очереди этого заказа на устройстве: $_waitingPhotos'),
                    if (_photoError != null) Text(_photoError!),
                    Container(
                      padding: EdgeInsets.only(left: 5, right: 5, top: 5),
                      // color: Colors.amber,
                      child: GridView(
                        shrinkWrap: true,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          childAspectRatio: 0.6,
                          crossAxisSpacing: 5.0,
                          mainAxisSpacing: 5.0,
                        ),
                        children: List.generate(
                          photospisurl.length,
                          (int index) => GestureDetector(
                            child: DefectImage(photospisurl[index]['id'] as int,
                                fit: BoxFit.cover),
                            onTap: () async {
                              print("adsasdas");
                              await Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                      builder: (context) => DefectPhotoViewer(
                                          photospisurl[index]['id'] as int)));

                              selectzakaz();
                            },
                          ),
                        ),
                      ),
                    )
                  ],
                ),
        ),
        floatingActionButton: articul == ''
            ? null
            : Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                SizedBox(
                  height: 10,
                ),
                FloatingActionButton(
                  heroTag: "btn2",
                  child: Icon(Icons.send),
                  onPressed: _scanBusy ? null : sendbrak,
                )
              ]));
  }
}
