import 'dart:async';
import 'dart:convert';
import 'factory_api.dart';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:gnsklad/tehhclass.dart';

// Scanner payloads are never logged. Both native scanner transports share this parser.
int? taraBarcode(String value) {
  final text = value.trim();
  if (!RegExp(r'^\d{1,10}$').hasMatch(text)) return null;
  final code = int.tryParse(text);
  if (code == null) return null;
  return (code > 1500000000 && code < 1600000000) ||
          (code > 12000000 && code < 99000000)
      ? code
      : null;
}

// Existing name is used by navigation.
// ignore: camel_case_types
class tars extends StatefulWidget {
  final bool active;
  final int userId;
  final Stream<String>? scans;
  final Future<Map<int, String>> Function()? loadCatalog;
  final Future<http.Response> Function(int package, int container)?
      sendAssignment;
  const tars(
      {super.key,
      this.active = true,
      this.userId = 0,
      this.scans,
      this.loadCatalog,
      this.sendAssignment});
  @override
  State<tars> createState() => _TarsState();
}

class _TarsState extends State<tars>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _idleLimit = Duration(seconds: 60);
  static const _scanEchoWindow = Duration(milliseconds: 500);
  Timer? _idleTimer;
  Timer? _echoTimer;
  int? _lastScan, _taraId, _waitingBarcode;
  int _selection = 0, _session = 0;
  String? _order, _label, _prompt, _assignmentReceipt;
  bool _scanning = false;
  Future<void> _writes = Future.value();
  final _pending = <(int, int)>{};
  final _writeIssues = <String>{};
  late final AnimationController _receiptHighlight;
  Map<int, String> _catalog = {};
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _retry;
  bool _ready = false, _loading = false, _resumed = true;
  int _request = 0;
  String? _catalogMessage;
  bool get _active =>
      mounted &&
      widget.active &&
      _resumed &&
      ModalRoute.of(context)?.isCurrent != false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _receiptHighlight = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1100), value: 1);
    // Subscribe synchronously, before any HTTP request. IndexedStack keeps this
    // state alive while hidden, so navigation/lifecycle must explicitly gate it.
    if (widget.scans != null) {
      _subscriptions.add(widget.scans!.listen(_onScan));
    } else {
      _subscriptions.add(tehhclass.receiver.messages.listen((event) {
        final data = event.data;
        final value =
            data?['SCAN_BARCODE1'] ?? data?['scandata'] ?? data?['value'];
        if (value is String || value is int) _onScan(value.toString());
      }));
      _subscriptions.add(
          tehhclass.dw.onScanResult.listen((event) => _onScan(event.data)));
      _subscriptions.add(tehhclass.dw.onScannerStatus.listen((event) {
        if (!_active || !_ready) return;
        if (event.status.index == 1 || event.status.index == 0) {
          setState(() => _scanning = event.status.index == 1);
        }
      }));
    }
    _retry = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_active && !_ready) _load();
    });
    if (widget.active) _load();
  }

  @override
  void didUpdateWidget(covariant tars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.userId != oldWidget.userId) {
      ++_request;
      _loading = false;
      _ready = false;
      _catalog = {};
      _writeIssues.clear();
    }
    if (widget.userId != oldWidget.userId ||
        (oldWidget.active && !widget.active)) {
      _endSession();
    }
    if (widget.active && !_ready) _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _endSession();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed && mounted) setState(_endSession);
    if (_resumed && widget.active && !_ready) _load();
  }

  Future<Map<int, String>> _fetchCatalog() async {
    final rows = await FactoryApi.data('/v2/containers');
    if (rows is! List) throw const FormatException('Invalid catalog');
    final result = <int, String>{};
    for (final row in rows) {
      if (row is! Map || row['ID'] is! int || row['NAME'] is! String) {
        throw const FormatException('Invalid catalog row');
      }
      result[row['ID'] as int] = row['NAME'] as String;
    }
    return result;
  }

  Future<void> _load() async {
    if (_loading || !mounted) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _catalogMessage = null;
    });
    try {
      final catalog = await (widget.loadCatalog ?? _fetchCatalog)();
      if (!mounted || request != _request) return;
      setState(() {
        _catalog = catalog;
        _ready = true;
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() => _catalogMessage =
          'Не удалось загрузить тары. Проверьте связь с фабрикой — приложение повторит попытку автоматически.');
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  void _endSession() {
    ++_session;
    _clearSelection();
  }

  void _clearSelection() {
    _receiptHighlight.value = 1;
    _idleTimer?.cancel();
    _echoTimer?.cancel();
    _lastScan = null;
    ++_selection;
    _taraId = null;
    _waitingBarcode = null;
    _order = null;
    _label = null;
    _assignmentReceipt = null;
    _prompt = null;
    _scanning = false;
  }

  void _restartIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleLimit, () {
      setState(() {
        final package = _waitingBarcode;
        _endSession();
        _prompt = package == null
            ? 'Минута без сканов. Отсканируйте тару или упаковку.'
            : 'Минута без сканов. Упаковка $package не назначена. Отсканируйте её заново.';
      });
    });
  }

  void _onScan(String value) {
    if (!_active) return;
    final code = taraBarcode(value);
    if (code == null) return;
    if (!_ready) {
      _load();
      return;
    }
    if (code == _lastScan) return;
    _handleBarcode(code);
    // In particular, a second delivery of the closing container scan must
    // not select that container for the next package.
    _lastScan = code;
    _echoTimer?.cancel();
    _echoTimer = Timer(_scanEchoWindow, () => _lastScan = null);
  }

  void _handleBarcode(int code) {
    final waiting = _waitingBarcode;
    if (code > 1500000000) {
      final id = code - 1500000000;
      if (!_catalog.containsKey(id)) {
        setState(() {
          if (waiting == null) {
            _clearSelection();
          } else {
            _restartIdleTimer();
          }
          _prompt = 'Тара не найдена. Отсканируйте штрихкод другой тары.';
        });
      } else if (waiting != null) {
        _clearSelection();
        _queueAssignment(waiting, id, singlePackage: true);
      } else {
        setState(() {
          _clearSelection();
          _taraId = id;
          _restartIdleTimer();
        });
      }
      return;
    }

    final taraId = _taraId;
    if (taraId != null) {
      _queueAssignment(code, taraId);
      return;
    }
    setState(() {
      if (waiting == null) {
        _clearSelection();
        _waitingBarcode = code;
      }
      _scanning = false;
      _prompt = waiting != null && waiting != code
          ? 'Сначала назначьте тару для упаковки $waiting или нажмите «Отмена».'
          : null;
      _restartIdleTimer();
    });
  }

  void _queueAssignment(int barcode, int taraId, {bool singlePackage = false}) {
    final packageId = barcode - 12000000;
    final selection = _selection;
    final session = _session;
    final key = (selection, packageId);
    if (!_pending.add(key)) return;
    if (!singlePackage) _restartIdleTimer();
    setState(() => _scanning = false);

    // Capture the destination and login before waiting for earlier writes.
    final token = FactoryApi.sessionToken;
    final employee = FactoryApi.actor;
    final send = widget.sendAssignment ??
        ((int package, int container) async {
          if (employee == null || FactoryApi.actor != employee)
            throw const FactoryException('Сотрудник сменился.');
          return FactoryApi.request('/v2/assignments',
              method: 'POST',
              expectedToken: token,
              jsonBody: {'package': package, 'container': container});
        });
    final catalogRequest = _request;
    final taraName = _catalog[taraId]!;
    _writes = _writes.then((_) async {
      try {
        final response =
            await send(packageId, taraId).timeout(const Duration(seconds: 15));
        if (response.statusCode != 200) throw const FormatException();
        final rows = jsonDecode(response.body);
        if (rows is! List || rows.length != 1) throw const FormatException();
        final row = rows.single;
        if (row is! Map ||
            row['ID'] != packageId ||
            row['MAGAZINE_ID'] == null ||
            row['CONCATENATION'] == null) {
          throw const FormatException();
        }
        if (mounted &&
            (singlePackage ? session == _session : selection == _selection)) {
          _assignmentReceipt = singlePackage
              ? 'Упаковка $barcode → тара «$taraName». Ответ сервера получен.'
              : null;
          _order = row['MAGAZINE_ID'].toString();
          _label = row['CONCATENATION'].toString();
          if (MediaQuery.disableAnimationsOf(context)) {
            _receiptHighlight.value = 1;
          } else {
            _receiptHighlight.forward(from: 0);
          }
        }
      } catch (_) {
        if (mounted && catalogRequest == _request) {
          _writeIssues.add('Проверьте упаковку $barcode в таре «$taraName». '
              'Сервер не подтвердил привязку.');
        }
      } finally {
        _pending.remove(key);
        if (mounted) setState(() {});
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    _idleTimer?.cancel();
    _echoTimer?.cancel();
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _receiptHighlight.dispose();
    super.dispose();
  }

  Widget _scanContent(BuildContext context, BoxConstraints space) {
    final taraName = _catalog[_taraId];
    final size = space.biggest.shortestSide;
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final displaySize = size / textScale.clamp(1.0, 2.0);
    final idStyle = TextStyle(
      fontSize: (displaySize * .15).clamp(22.0, 64.0),
      height: 1.12,
      fontWeight: FontWeight.bold,
    );

    Widget selection;
    if (!_ready) {
      selection = Text(_catalogMessage ?? 'Загрузка справочника тар…');
    } else if (_waitingBarcode != null) {
      selection = Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Упаковка'),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text('$_waitingBarcode', maxLines: 1, style: idStyle),
        ),
        Text(_prompt ?? 'Теперь отсканируйте тару'),
      ]);
    } else if (taraName != null) {
      selection = Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Тара'),
        Text(taraName, style: idStyle),
        if (_scanning || _order == null)
          Text(_scanning ? 'Сканирую…' : 'Сканируйте упаковки'),
      ]);
    } else {
      selection = Text(_prompt ??
          (_scanning ? 'Сканирую…' : 'Отсканируйте тару или упаковку'));
    }

    final receipt = _order == null
        ? null
        : _AssignmentReceipt(
            message: _assignmentReceipt,
            order: _order!,
            label: _label!,
            orderSize: (displaySize * .09).clamp(18.0, 36.0),
            labelSize: (displaySize * .26).clamp(32.0, 104.0),
          );
    final sideBySide = space.maxWidth >= 260 * textScale &&
        space.maxWidth > space.maxHeight * 1.3;
    if (_pending.isNotEmpty) {
      selection = Column(mainAxisSize: MainAxisSize.min, children: [
        selection,
        Text('В очереди: ${_pending.length}'),
      ]);
    }
    final gap = (size * .035).clamp(4.0, 16.0);
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: gap),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: DefaultTextStyle.merge(
            textAlign: TextAlign.center,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (sideBySide && receipt != null)
                Row(children: [
                  Expanded(child: selection),
                  SizedBox(width: gap),
                  Expanded(child: receipt),
                ])
              else ...[
                selection,
                if (receipt != null) ...[SizedBox(height: gap), receipt],
              ],
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        title: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Flexible(
                child: FittedBox(fit: BoxFit.scaleDown, child: Text('Тары'))),
            if (_waitingBarcode != null || _taraId != null)
              Flexible(
                  flex: 2,
                  child: OutlinedButton(
                    onPressed: () => setState(_endSession),
                    child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                            _waitingBarcode != null ? 'Отмена' : 'Завершить')),
                  )),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(builder: (context, body) {
          return Column(children: [
            Expanded(child: LayoutBuilder(builder: _scanContent)),
            if (_writeIssues.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: body.maxHeight * .32),
                child: ListView(
                  primary: false,
                  padding: EdgeInsets.zero,
                  shrinkWrap: true,
                  children: [
                    for (final issue in _writeIssues)
                      ListTile(
                          title: Text(issue),
                          trailing: IconButton(
                            tooltip: 'Скрыть сообщение',
                            icon: const Icon(Icons.close),
                            onPressed: () =>
                                setState(() => _writeIssues.remove(issue)),
                          )),
                  ],
                ),
              ),
          ]);
        }),
      ),
    );
    final background = Theme.of(context).scaffoldBackgroundColor;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: _receiptHighlight,
      child: page,
      builder: (context, child) {
        final t = _receiptHighlight.value;
        final strength = t < 0.15
            ? Curves.easeOut.transform(t / 0.15)
            : 1 - Curves.easeInOut.transform((t - 0.15) / 0.85);
        return ColoredBox(
          color: reduceMotion
              ? background
              : Color.lerp(background, const Color(0xFF9EE2B5), strength)!,
          child: child,
        );
      },
    );
  }
}

class _AssignmentReceipt extends StatelessWidget {
  const _AssignmentReceipt({
    required this.message,
    required this.order,
    required this.label,
    required this.orderSize,
    required this.labelSize,
  });

  final String? message;
  final String order, label;
  final double orderSize, labelSize;

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF153E30);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (message != null)
        Text(message!, style: const TextStyle(color: Color(0xFF365C49))),
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text('Заказ $order',
            maxLines: 1,
            style: TextStyle(fontSize: orderSize, height: 1.15, color: ink)),
      ),
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(label,
            maxLines: 1,
            style: TextStyle(
                fontSize: labelSize,
                height: 1.1,
                fontWeight: FontWeight.w600,
                color: ink)),
      ),
    ]);
  }
}
