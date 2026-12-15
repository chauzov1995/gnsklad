import 'package:flutter/material.dart';
import 'package:qr_code_scanner_plus/qr_code_scanner_plus.dart';

class QRScanPage extends StatefulWidget {
  const QRScanPage({super.key, this.title = 'Сканер QR-кода'});
  final String title;

  @override
  State<QRScanPage> createState() => _QRScanPageState();
}

class _QRScanPageState extends State<QRScanPage> {
  final GlobalKey qrKey = GlobalKey(debugLabel: 'QR');
  QRViewController? controller;
  String? scannedData;

  @override
  void reassemble() {
    super.reassemble();
    if (controller != null) {
      controller!.pauseCamera();
      controller!.resumeCamera();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Column(
        children: [
          Expanded(
            flex: 4,
            child: QRView(
              key: qrKey,
              onPermissionSet: (_, granted) {
                if (!granted && mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Разрешите доступ к камере в настройках приложения.'),
                  ));
                }
              },
              overlay: QrScannerOverlayShape(
                borderColor: Colors.red,          // Цвет рамки
                borderRadius: 10,                 // Скругление углов
                borderLength: 30,                 // Длина линий углов
                borderWidth: 10,                  // Толщина линий
                cutOutSize: 250,                  // Размер области сканирования (квадрат в центре)
              ),
              onQRViewCreated: _onQRViewCreated,
            ),
          ),
          if (scannedData != null)
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Text('Результат: $scannedData'),
            ),
        ],
      ),
    );
  }

  void _onQRViewCreated(QRViewController controller) {
    this.controller = controller;
    controller.scannedDataStream.listen((scanData) {
      if (!mounted || scannedData != null || scanData.code == null ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      controller.pauseCamera();
      setState(() {
        scannedData = scanData.code;
      });

      // Возврат назад со значением
      Navigator.pop(context, scanData.code);
    });
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }
}
