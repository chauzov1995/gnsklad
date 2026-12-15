import 'defect_photos.dart';
import 'dart:async';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_broadcasts/flutter_broadcasts.dart';

import 'package:flutter_datawedge/flutter_datawedge.dart';

import 'package:gnsklad/camera_screen_sklad.dart';

import 'package:gnsklad/main.dart';
import 'package:gnsklad/photoobzor.dart';
import 'package:gnsklad/tehhclass.dart';
import 'package:intl/intl.dart';
import 'dart:convert';

import 'package:camera/camera.dart';
import 'factory_api.dart';

import 'QRScanPage.dart';
import 'brak_delete.dart';
import 'navigation_settings.dart' show glassDefectsSection;

// Define a custom Form widget.
class brak extends StatefulWidget {
  final List<CameraDescription> cameras;

  brak(this.cameras);

  @override
  _brakState createState() => _brakState();
}

class _brakState extends State<brak> with WidgetsBindingObserver {
  _brakState();

  late final StreamSubscription _broadcast, _zebra;
  String _lastCode = '';
  final TextEditingController _commentController = TextEditingController();
  String articul = "";
  String orderId = "";
  String name = "";
  String salon_zak = "";
  int kolvo = 0;

  String? selectedzakaz;
  double _keyboardHeight = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    initScanner4();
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
          const Icon(Icons.qr_code_scanner, size: 40),
          const SizedBox(height: 12),
          const Text('Отсканируй QR-код', textAlign: TextAlign.center),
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
                      onPressed: _deletingBrak || _historyLoading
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

  qrscanres() async {
    if (_savingBrak) return;
    if (_commentController.text != "") {
      bool? shouldProceed = await showDialog(
        context: context,
        builder: (BuildContext context) {
          return AlertDialog(
            title: Text('Внимание'),
            content: Text('Вы не отправили замечание о браке. Продолжить?'),
            actions: [
              TextButton(
                child: Text('Отмена'),
                onPressed: () {
                  Navigator.of(context).pop(false);
                },
              ),
              ElevatedButton(
                child: Text('Да'),
                onPressed: () {
                  Navigator.of(context).pop(true);
                },
              ),
            ],
          );
        },
      );

      if (shouldProceed == true) {
        _commentController.text = "";
        // выполнить переход или действие
      } else {
        return;
      }
    }

    kolvosel = 0;
    salon_zak = "";

    var jsonotv = jsonDecode(_lastCode);
    articul = jsonotv['article'];
    salon_zak = jsonotv['number'].toString();
    orderId = salon_zak.split('_')[1].substring(0, 6);
    selectedzakaz = orderId;

    final scannedOrder = orderId, scannedArticle = articul;
    try {
      final uri = Uri(
          path: '/v2/glass-detail',
          queryParameters: {'order': orderId, 'article': articul});
      final rows = await FactoryApi.data(uri.toString()) as List;
      if (!mounted || orderId != scannedOrder || articul != scannedArticle)
        return;
      if (rows.isEmpty) throw const FormatException();
      name = rows.first['NAMEF'] ?? '';
      kolvo = rows.first['KOLVO_S'];
      await selectzakaz();
      if (mounted) setState(() {});
    } catch (_) {
      if (!mounted || orderId != scannedOrder || articul != scannedArticle)
        return;
      setState(() {
        name = '';
        kolvo = 0;
        articul = '';
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Не удалось найти деталь. Проверьте связь и отсканируйте её ещё раз.')));
    }
  }

  void initScanner4() {
    //для новых сканеров
    _broadcast =
        tehhclass.receiver.messages.listen((BroadcastMessage? object) async {
      if (tehhclass.selectedIndex == 3) {
        if (object != null) {
          if (object.data!.containsKey('value')) {
            _lastCode = object.data!['value'];
          }
          if (object.data!.containsKey('scandata')) {
            _lastCode = object.data!['scandata'];
          }
          if (object.data!.containsKey('SCAN_BARCODE1')) {
            _lastCode = object.data!['SCAN_BARCODE1'];
          }
          qrscanres();
        }
      }
    });

    //для зебры
    _zebra = tehhclass.dw.onScanResult.listen((ScanResult result) {
      if (tehhclass.selectedIndex == 3) {
        _lastCode = result.data;
        setState(() {});
        qrscanres();

        /*
          print("initScanner2");
          print(_lastCode);
          editingController.text = tehhclass.myFocusNode2.hasFocus?"":_lastCode;
          selectedzakaz = _lastCode;
          await selectzakaz();*/
        //filterSearchResults(_lastCode);
      }
    });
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
    _broadcast.cancel();
    _zebra.cancel();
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
    return Scaffold(
        appBar: AppBar(
          title: Text(glassDefectsSection.label),
          actions: [
            IconButton(
              icon: Icon(Icons.qr_code),
              tooltip: 'Сканировать QR-код',
              onPressed: () async {
                // Обработчик нажатия
                print('QR иконка нажата');

                final result = await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => QRScanPage()),
                );
                if (result != null) {
                  print(result);
                  _lastCode = result;
                  qrscanres();
                  /*  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('QR-код: $result')),
                  );*/
                }
              },
            ),
          ],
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
                                              ? Colors.blue
                                              : Colors.grey[300],
                                          foregroundColor: isSelected
                                              ? Colors.white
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
                        ElevatedButton.icon(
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

                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blue, // Цвет кнопки
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 5),
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(10), // Скруглённые углы
                            ),
                            //  elevation: 4,
                          ),
                          icon: const SizedBox(),
                          // Пусто слева, если не нужна иконка до текста
                          label: Row(
                            children: const [
                              Text(
                                'Добавить фото',
                                style: TextStyle(color: Colors.white),
                              ),
                              SizedBox(width: 8),
                              Icon(Icons.photo_camera_rounded,
                                  color: Colors.white),
                            ],
                          ),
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
                  onPressed: _savingBrak ? null : sendbrak,
                )
              ]));
  }
}
