import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:qr_code_scanner_plus/qr_code_scanner_plus.dart';

import 'photo_camera_controller.dart';
import 'tehhclass.dart';
import 'update_action.dart';

// Keep leading zeroes when the scanner sends a string. Some terminals also
// deliver numeric codes as Android intent integers.
String? broadcastCode(Map<String, dynamic>? data) {
  for (final key in const ['SCAN_BARCODE1', 'scandata', 'value']) {
    final value = data?[key];
    if (value is! String && value is! int) continue;
    final text = value.toString().trim();
    if (text.isNotEmpty) return text;
  }
  return null;
}

Stream<String> get hardwareScans => Stream<String>.multi((events) {
      final broadcasts = tehhclass.receiver.messages.listen((event) {
        final code = broadcastCode(event.data);
        if (code != null) events.addSync(code);
      });
      final zebra = tehhclass.dw.onScanResult.listen((event) {
        final code = event.data.trim();
        if (code.isNotEmpty) events.addSync(code);
      });
      events.onCancel = () async {
        await Future.wait([broadcasts.cancel(), zebra.cancel()]);
      };
    });

bool canReceiveScan(BuildContext context) =>
    context.mounted &&
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
    ModalRoute.of(context)?.isCurrent == true;

String? validateOrderCode(String code) =>
    RegExp(r'^[0-9]{5,6}$').hasMatch(code) && int.parse(code) > 0
        ? null
        : 'Нужен номер заказа из 5 или 6 цифр.';

class ScanButton extends StatelessWidget {
  const ScanButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const UpdateAction(),
          IconButton(
            tooltip: 'Сканировать код',
            icon: const Icon(CupertinoIcons.barcode_viewfinder, size: 28),
            onPressed: onPressed,
          ),
        ],
      );
}

Future<String?> scanCode(
  BuildContext context, {
  required String title,
  required String? Function(String) validate,
}) {
  FocusScope.of(context).unfocus();
  return Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (_) => _ScannerPage(title: title, validate: validate),
    ),
  );
}

class _ScannerPage extends StatefulWidget {
  const _ScannerPage({required this.title, required this.validate});

  final String title;
  final String? Function(String) validate;

  @override
  State<_ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<_ScannerPage>
    with WidgetsBindingObserver {
  final _cameraKey = GlobalKey();
  late final StreamSubscription<String> _hardware;
  late Future<void> _ready;
  StreamSubscription<Barcode>? _camera;
  QRViewController? _controller;
  Timer? _retry;
  bool _finished = false;
  bool _denied = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _hardware = hardwareScans.listen(_read);
    _ready = PhotoCameraController.prepareScanner();
  }

  void _restart() {
    _retry?.cancel();
    _controller = null;
    _camera?.cancel();
    _camera = null;
    setState(() {
      _error = null;
      _denied = false;
      _ready = PhotoCameraController.prepareScanner();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _retry?.cancel();
    if (state == AppLifecycleState.resumed) _checkPreview();
  }

  void _checkPreview() {
    _retry?.cancel();
    final controller = _controller;
    if (defaultTargetPlatform != TargetPlatform.android ||
        controller == null ||
        !controller.hasPermissions) {
      return;
    }
    // The 70 Series iScan service can briefly claim the camera during startup.
    // Android QRView.resumeCamera() opens it only if the preview isn't active.
    // Allow two attempts after the initial open, never a permanent reopen loop.
    _retry = Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (timer.tick >= 2) timer.cancel();
      if (!mounted || _finished || !canReceiveScan(context)) {
        timer.cancel();
        return;
      }
      try {
        await controller.resumeCamera();
      } catch (_) {
        if (mounted && _controller == controller && timer.tick >= 2) {
          setState(() => _error = 'Не удалось запустить камеру. Нажмите ↻.');
        }
      }
    });
  }

  void _read(String? raw) {
    if (_finished || !mounted || !canReceiveScan(context)) return;
    final code = raw?.trim();
    if (code == null || code.isEmpty) return;
    final error = widget.validate(code);
    if (error != null) {
      if (error != _error) setState(() => _error = error);
      return;
    }
    _finished = true;
    Navigator.pop(context, code);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    _hardware.cancel();
    _camera?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title), actions: [
        IconButton(
          tooltip: 'Перезапустить камеру',
          onPressed: _restart,
          icon: const Icon(Icons.refresh),
        ),
      ]),
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: FutureBuilder<void>(
              future: _ready,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(
                    child: FilledButton.icon(
                      onPressed: _restart,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Камера занята. Повторить'),
                    ),
                  );
                }
                return LayoutBuilder(builder: (context, space) {
                  final width = math.min(space.maxWidth * .92, 560.0);
                  final height = math.min(width * .72, space.maxHeight * .85);
                  return QRView(
                    key: _cameraKey,
                    // The native decoder reads both 1D and 2D labels. Validate
                    // their contents for this section before leaving the camera.
                    formatsAllowed: const [
                      BarcodeFormat.qrcode,
                      BarcodeFormat.code128,
                      BarcodeFormat.code39,
                      BarcodeFormat.code93,
                      BarcodeFormat.ean8,
                      BarcodeFormat.ean13,
                      BarcodeFormat.itf,
                      BarcodeFormat.codabar,
                      BarcodeFormat.upcA,
                      BarcodeFormat.upcE,
                      BarcodeFormat.dataMatrix,
                    ],
                    overlay: QrScannerOverlayShape(
                      borderColor: colors.primary,
                      borderRadius: 12,
                      borderLength: math.min(28.0, height / 3),
                      borderWidth: 5,
                      cutOutWidth: width,
                      cutOutHeight: height,
                    ),
                    onQRViewCreated: (controller) {
                      _retry?.cancel();
                      _controller = controller;
                      _camera?.cancel();
                      _camera = controller.scannedDataStream.listen((barcode) {
                        _retry?.cancel();
                        _read(barcode.code);
                      });
                    },
                    onPermissionSet: (controller, granted) {
                      if (!mounted || controller != _controller) return;
                      setState(() => _denied = !granted);
                      _checkPreview();
                    },
                  );
                });
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Text(
              _denied
                  ? 'Разрешите доступ к камере в настройках приложения.'
                  : _error ?? 'Поместите QR-код или штрихкод целиком в рамку',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                color: _denied || _error != null ? Colors.amber : Colors.white,
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
