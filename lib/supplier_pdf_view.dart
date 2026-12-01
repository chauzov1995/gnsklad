import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class SupplierPdfView extends StatefulWidget {
  const SupplierPdfView({super.key, required this.path, required this.title});

  final String path;
  final String title;

  @override
  State<SupplierPdfView> createState() => _SupplierPdfViewState();
}

class _SupplierPdfViewState extends State<SupplierPdfView> {
  static const _channel = MethodChannel('gnsklad/supplier-pdf');
  int _page = 0;
  int _count = 0;
  MemoryImage? _image;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(0);
  }

  Future<void> _load(int index) async {
    final previous = _image;
    setState(() {
      _page = index;
      _image = null;
      _error = null;
    });
    await previous?.evict();
    if (!mounted) return;
    try {
      final data = await _channel.invokeMapMethod<String, dynamic>(
          'renderPage', {'path': widget.path, 'page': index});
      final image = MemoryImage(data!['image'] as Uint8List);
      if (mounted) {
        setState(() {
          _count = data['count'] as int;
          _image = image;
        });
      }
    } on PlatformException {
      if (mounted) {
        setState(() => _error =
            'Не удалось прочитать страницу PDF. Возможно, документ повреждён или защищён паролем.');
      }
    }
  }

  @override
  void dispose() {
    _image?.evict();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: SafeArea(
          child: Column(children: [
            if (_count > 1)
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                IconButton(
                  tooltip: 'Предыдущая страница',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: _page > 0 && (_image != null || _error != null)
                      ? () => _load(_page - 1)
                      : null,
                ),
                Text('${_page + 1} / $_count'),
                IconButton(
                  tooltip: 'Следующая страница',
                  icon: const Icon(Icons.chevron_right),
                  onPressed:
                      _page + 1 < _count && (_image != null || _error != null)
                          ? () => _load(_page + 1)
                          : null,
                ),
              ]),
            Expanded(
              child: _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(_error!),
                      ),
                    )
                  : _image == null
                      ? const Center(child: CircularProgressIndicator())
                      : InteractiveViewer(
                          key: ValueKey(_page),
                          maxScale: 5,
                          child: SizedBox.expand(
                            child: Image(
                              image: _image!,
                              fit: BoxFit.contain,
                              semanticLabel: 'Страница ${_page + 1} из $_count',
                            ),
                          ),
                        ),
            ),
          ]),
        ),
      );
}
