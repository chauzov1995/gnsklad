import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gnsklad/tehhclass.dart';
import 'code_scanner.dart';
import 'factory_api.dart';

class OrderOperationPage extends StatefulWidget {
  OrderOperationPage();

  @override
  _OrderOperationPageState createState() => _OrderOperationPageState();
}

class _OrderOperationPageState extends State<OrderOperationPage> {
  _OrderOperationPageState();

  static const double _weekItemWidth = 112;
  late final int _productionYear;
  late final int _firstProductionWeek;
  late final int _lastProductionWeek;
  late final ScrollController _weekScrollController;
  late int _selectedProductionWeek;
  bool _allWeeks = false;
  Timer? _orderFilterDebounce;
  late final StreamSubscription<String> _scans;
  int _batchRequestId = 0;
  bool _operationsReady = false;
  bool _loadingBatches = true;
  String? _batchError;

  bool get _needsOrderFilter =>
      _allWeeks && _orderController.text.trim().isEmpty;

  String _formatDeadline(dynamic value) {
    if (value == null || value.toString().trim().isEmpty) {
      return 'не указан';
    }
    final date = DateTime.tryParse(value.toString());
    if (date == null) return value.toString();
    return '${date.day.toString().padLeft(2, '0')}.'
        '${date.month.toString().padLeft(2, '0')}.${date.year}';
  }

  // ISO weeks start on Monday; week 1 contains January 4.
  DateTime _firstWeekMonday(int year) {
    final january4 = DateTime.utc(year, 1, 4);
    return january4.subtract(Duration(days: january4.weekday - 1));
  }

  void _initializeProductionWeeks() {
    final now = DateTime.now();
    _productionYear = now.year;
    final firstMonday = _firstWeekMonday(_productionYear);
    final weeksInYear =
        _firstWeekMonday(_productionYear + 1).difference(firstMonday).inDays ~/
            7;
    final today = DateTime.utc(now.year, now.month, now.day);
    final currentWeek = ((today.difference(firstMonday).inDays / 7).floor() + 1)
        .clamp(1, weeksInYear);
    _selectedProductionWeek = currentWeek;
    _firstProductionWeek = (currentWeek - 12).clamp(1, weeksInYear);
    _lastProductionWeek = (currentWeek + 12).clamp(1, weeksInYear);
    _weekScrollController = ScrollController(
      initialScrollOffset:
          (currentWeek - _firstProductionWeek) * _weekItemWidth,
    );
  }

  Widget _buildProductionWeeks() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Неделя производства · $_productionYear',
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: const Text('Все недели'),
                selected: _allWeeks,
                onSelected: (selected) {
                  setState(() => _allWeeks = selected);
                  _orderFilterDebounce?.cancel();
                  selzakaz();
                },
              ),
            ],
          ),
        ),
        SizedBox(
          height: 56,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final sidePadding = ((constraints.maxWidth - _weekItemWidth) / 2)
                  .clamp(0.0, double.infinity);
              return ListView.builder(
                controller: _weekScrollController,
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: sidePadding),
                itemExtent: _weekItemWidth,
                itemCount: _lastProductionWeek - _firstProductionWeek + 1,
                itemBuilder: (context, index) {
                  final week = _firstProductionWeek + index;
                  return Center(
                    child: ChoiceChip(
                      label: Text('$week неделя'),
                      showCheckmark: false,
                      selected: !_allWeeks && week == _selectedProductionWeek,
                      onSelected: (selected) {
                        if (!selected) return;
                        setState(() {
                          _selectedProductionWeek = week;
                          _allWeeks = false;
                        });
                        _weekScrollController.animateTo(
                          index * _weekItemWidth,
                          duration: const Duration(milliseconds: 250),
                          curve: Curves.easeOut,
                        );
                        _orderFilterDebounce?.cancel();
                        selzakaz();
                      },
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  void initState() {
    // TODO: implement initState
    super.initState();
    _initializeProductionWeeks();
    _scans = hardwareScans.listen(_onScan);
    firstload();
  }

  Future<void> firstload() async {
    try {
      await getspisoperac();
      if (!mounted) return;
      _operationsReady = true;
      await selzakaz();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingBatches = false;
        _batchError =
            'Не удалось загрузить операции. Откройте страницу повторно.';
      });
    }
  }

  Future<void> getspisoperac() async {
    final rows = await FactoryApi.data('/v2/operations') as List;
    if (!mounted) return;
    operations = rows;
    final List<Map<String, dynamic>> result = await tehhclass.database.rawQuery(
      'SELECT defoperac FROM Users WHERE id = ?',
      [tehhclass.user_id],
    );

    if (!mounted) return;
    final defoperac = result.isNotEmpty ? result.first['defoperac'] : null;
    selectedOperation = operations.any((op) => op['MOPER_ID'] == defoperac)
        ? defoperac as int
        : operations.isEmpty
            ? null
            : operations.first['MOPER_ID'] as int;
    setState(() {});
  }

  @override
  void dispose() {
    _scans.cancel();
    _orderFilterDebounce?.cancel();
    _weekScrollController.dispose();
    _orderController.dispose();
    super.dispose();
  }

  final TextEditingController _orderController = TextEditingController();

  int? selectedBatch;
  int? selectedOperation;

  List<dynamic> batches = [];

  List<dynamic> operations = [];

  Future<void> _scanCamera() async {
    final code = await scanCode(context,
        title: 'Номер заказа', validate: validateOrderCode);
    if (code != null) _onScan(code);
  }

  void _onScan(String code) {
    if (!mounted ||
        tehhclass.selectedIndex != 5 ||
        _submitting ||
        !canReceiveScan(context)) {
      return;
    }
    final error = validateOrderCode(code);
    if (error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    // Scanning only filters the list. Completion still requires confirmation.
    _orderController.text = code;
    _orderFilterDebounce?.cancel();
    if (_operationsReady) {
      selzakaz();
    } else {
      // firstload applies the filter once operations have loaded.
      setState(() {});
    }
  }

  void _onOrderFilterChanged(String value) {
    _orderFilterDebounce?.cancel();
    // Invalidate pending responses immediately, even before the debounce ends.
    _batchRequestId++;
    setState(() {
      selectedBatch = null;
      batches = [];
      _loadingBatches = !_needsOrderFilter;
      _batchError = null;
    });
    _orderFilterDebounce = Timer(
      const Duration(milliseconds: 400),
      () => selzakaz(),
    );
  }

  Future<void> _onSubmit() async {
    if (_loadingBatches || selectedBatch == null || selectedOperation == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Выбери партию и операцию')),
      );
      return;
    }

    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final step =
          batches.firstWhere((b) => b['ID'] == selectedBatch)['STEP_ID'];
      final result = await FactoryApi.data(
          '/v2/batches/$selectedBatch/operations/$selectedOperation/completion',
          method: 'POST',
          body: {'step': step});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(result['completed'] == true
              ? 'Операция успешно выполнена'
              : 'Партия уже обработана или операция недоступна')));
      await selzakaz();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Не удалось подтвердить выполнение. Обновите список партий.')));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  bool _submitting = false;

  Future<void> selzakaz() async {
    if (!mounted) return;
    final requestId = ++_batchRequestId;
    setState(() {
      selectedBatch = null;
      batches = [];
      _loadingBatches = !_needsOrderFilter;
      _batchError = null;
    });
    if (_needsOrderFilter || !_operationsReady) return;
    final weekStart = _firstWeekMonday(_productionYear)
        .add(Duration(days: (_selectedProductionWeek - 1) * 7));
    final weekEnd = weekStart.add(const Duration(days: 7));
    final orderFilter = _orderController.text.trim();
    final uri = Uri(path: '/v2/batches', queryParameters: {
      if (!_allWeeks) 'from': weekStart.toIso8601String().substring(0, 10),
      if (!_allWeeks) 'to': weekEnd.toIso8601String().substring(0, 10),
      if (orderFilter.isNotEmpty) 'order': orderFilter,
    });
    try {
      final rows = await FactoryApi.data(uri.toString()) as List;
      if (!mounted || requestId != _batchRequestId) return;
      batches = rows;
      batches.sort((a, b) {
        // Проверяем, равен ли TEKOPER 259
        final aIsTarget = a['TEKOPER'] == selectedOperation;
        final bIsTarget = b['TEKOPER'] == selectedOperation;

        if (aIsTarget && !bIsTarget) return -1; // a раньше
        if (!aIsTarget && bIsTarget) return 1; // b раньше
        return 0; // порядок не меняем
      });

      setState(() => _loadingBatches = false);
    } catch (_) {
      if (!mounted || requestId != _batchRequestId) return;
      setState(() {
        _loadingBatches = false;
        _batchError = 'Не удалось загрузить партии';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Выполнение операции'),
        centerTitle: true,
        actions: [ScanButton(onPressed: _submitting ? null : _scanCamera)],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildProductionWeeks(),
          // Поле ввода и иконки
          Padding(
              padding: EdgeInsets.all(10),
              child: Row(
                children: [
                  Expanded(
                    child: Focus(
                      onFocusChange: (hasFocus) {
                        if (hasFocus) {
                          _orderController.selection = TextSelection(
                            baseOffset: 0,
                            extentOffset: _orderController.text.length,
                          );
                        }
                      },
                      child: TextField(
                        controller: _orderController,
                        decoration: InputDecoration(
                          labelText: 'Номер заказа',
                          hintText: 'Номер целиком или часть номера',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: _orderController.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Сбросить фильтр',
                                  icon: const Icon(Icons.clear),
                                  onPressed: () {
                                    _orderController.clear();
                                    _orderFilterDebounce?.cancel();
                                    selzakaz();
                                  },
                                ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        keyboardType: TextInputType.number,
                        onChanged: _onOrderFilterChanged,
                        onSubmitted: (value) async {
                          _orderFilterDebounce?.cancel();
                          await selzakaz();
                        },
                      ),
                    ),
                  ),
                ],
              )),

          Padding(
              padding: EdgeInsets.all(10),
              child: const Text(
                'Выбери партию',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              )),

          Expanded(
              child: _needsOrderFilter
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'Введите номер заказа или его часть',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : _loadingBatches
                      ? const Center(child: CircularProgressIndicator())
                      : _batchError != null
                          ? Center(child: Text(_batchError!))
                          : batches.isEmpty
                              ? Center(
                                  child: Text(_allWeeks
                                      ? 'По этому номеру партии не найдены'
                                      : 'За выбранный период партии не найдены'))
                              :
                              // Список партий
                              ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: batches.length,
                                  itemBuilder: (context, index) {
                                    final batch = batches[index];
                                    return RadioListTile<int>(
                                      title: batch['TEKOPER'] ==
                                              selectedOperation
                                          ? Text(
                                              batch['NAME'],
                                              style: TextStyle(
                                                  color: Colors.green,
                                                  fontWeight: FontWeight.w600),
                                            )
                                          : Text(batch['NAME']),
                                      subtitle: Text(
                                        'Заказ №${batch['MAGAZINE_ID']} · '
                                        '${batch['FLAG_END'] == 1 ? 'Завершена' : (batch['MOPER_NAME'] ?? '')}'
                                        '${_allWeeks ? '\nСрок: ${_formatDeadline(batch['SROK'])}' : ''}',
                                        style: batch['FLAG_END'] == 1
                                            ? const TextStyle(
                                                color: Colors.green)
                                            : null,
                                      ),
                                      value: batch['ID'] as int,
                                      groupValue: selectedBatch,
                                      onChanged: batch['FLAG_END'] == 1 ||
                                              batch['TEKOPER'] !=
                                                  selectedOperation
                                          ? null // отключаем выбор
                                          : (val) {
                                              setState(() {
                                                selectedBatch = val;
                                              });
                                            },
                                    );
                                  },
                                )),

          // const SizedBox(height: 10),
          Padding(
              padding: EdgeInsets.all(10),
              child:
                  // Список операций (заменили на ComboBox)
                  DropdownButtonFormField<int>(
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: 'Я выполняю операцию',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                value: selectedOperation,
                items: operations.map((op) {
                  return DropdownMenuItem<int>(
                    value: op['MOPER_ID'],
                    child: Text(
                      op['NAME'],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }).toList(),
                onChanged: (val) async {
                  setState(() {
                    selectedOperation = val;
                  });

                  print("Выбрана операция ${selectedOperation}");
                  await tehhclass.database.rawUpdate(
                    '''
  UPDATE Users
  SET defoperac = ?
  WHERE id = ?
  ''',
                    [val, tehhclass.user_id],
                  );
                  await selzakaz();
                },
              )),

          // const SizedBox(height: 24),

          // Кнопка
          Padding(
              padding: EdgeInsets.all(10),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed:
                      !_submitting && !_loadingBatches && selectedBatch != null
                          ? _onSubmit
                          : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor:
                        selectedBatch != null ? Colors.green : Colors.red,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    selectedBatch != null ? 'Выполнить' : 'Запрещено',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              )),
        ],
      ),
    );
  }
}
