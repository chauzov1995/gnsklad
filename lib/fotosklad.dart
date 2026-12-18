import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'camera_screen_sklad.dart';
import 'code_scanner.dart';
import 'navigation_settings.dart';
import 'tehhclass.dart';
import 'warehouse_photos.dart';

class WarehousePhotosPage extends StatefulWidget {
  final List<CameraDescription> cameras;
  final bool cutting;
  const WarehousePhotosPage(this.cameras, {super.key}) : cutting = false;
  const WarehousePhotosPage.cutting(this.cameras, {super.key}) : cutting = true;
  @override
  State<WarehousePhotosPage> createState() => _WarehouseState();
}

class _WarehouseState extends State<WarehousePhotosPage> {
  WarehouseQueue get queue =>
      widget.cutting ? WarehouseQueue.cutting : WarehouseQueue.instance;
  final input = TextEditingController();
  String order = '', notice = '';
  String? _orderError;
  List<String> names = [];
  List<PhotoJob> local = [];
  bool hasQueuedPhotos = false;
  int generation = 0;
  late final StreamSubscription<String> _scans;
  @override
  void initState() {
    super.initState();
    _scans = hardwareScans.listen(_onScan);
    queue.addListener(refresh);
    refresh();
  }

  Future<void> _scanCamera() async {
    final code = await scanCode(context,
        title: 'Номер заказа', validate: validateOrderCode);
    if (code != null) _onScan(code);
  }

  void _onScan(String code) {
    if (!mounted ||
        tehhclass.selectedIndex != (widget.cutting ? cuttingSection.id : 1) ||
        !canReceiveScan(context)) {
      return;
    }
    final error = validateOrderCode(code);
    if (error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    select(code);
  }

  void _submitOrder(String value) {
    final number = value.trim();
    final error = validateOrderCode(number);
    if (error != null) {
      setState(() => _orderError = error);
      return;
    }
    select(number);
  }

  void select(String value) {
    if (widget.cutting) FocusScope.of(context).unfocus();
    input.text = value.trim();
    _setOrder(input.text);
  }

  void _setOrder(String next) {
    setState(() {
      order = next;
      _orderError = null;
      names = [];
      local = [];
      notice = '';
    });
    refresh();
  }

  Future<void> refresh() async {
    final g = ++generation;
    final current = order;
    final jobs = await queue.jobs();
    if (!mounted || g != generation) return;
    setState(() {
      hasQueuedPhotos = jobs.isNotEmpty;
      local = jobs.where((job) => job.order == current).toList();
    });
    if (!WarehouseQueue.orderPattern.hasMatch(current)) return;
    try {
      final result = await PhotoApi.list(current, cutting: widget.cutting);
      if (mounted && g == generation) {
        setState(() {
          names = result;
          notice = '';
        });
      }
    } catch (e) {
      if (mounted && g == generation) {
        setState(() => notice = e is PhotoProblem
            ? e.message
            : 'Нет связи с фабрикой. Снимки остаются на устройстве.');
      }
    }
  }

  @override
  void dispose() {
    queue.removeListener(refresh);
    _scans.cancel();
    input.dispose();
    super.dispose();
  }

  Widget preview(Widget image) => Scaffold(
      appBar: AppBar(title: Text('Заказ $order')),
      body: Center(child: InteractiveViewer(maxScale: 5, child: image)));
  Widget tile(Widget thumb, Widget Function() full, {String? archiveName}) =>
      InkWell(
          onTap: () async {
            await Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => archiveName == null || widget.cutting
                        ? preview(full())
                        : _ArchivePreview(order, archiveName)));
            if (mounted) await refresh();
          },
          child: ClipRect(child: SizedBox.expand(child: thumb)));

  Widget localTile(PhotoJob job) {
    final image = File(job.file.existsSync() ? job.file.path : job.draft.path);
    Widget pic({bool small = false}) => Image.file(image,
        cacheWidth: small ? 260 : null,
        fit: small ? BoxFit.cover : BoxFit.contain,
        errorBuilder: (_, __, ___) => const Icon(Icons.image));
    return tile(pic(small: true), () => pic());
  }

  Future<void> _addPhotos() async {
    final target = order;
    if (validateOrderCode(target) != null) return;
    final destination = queue;
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => camera_screen_sklad(
                name: target,
                cameras: widget.cameras,
                photoQueue: destination)));
    if (mounted) await refresh();
  }

  List<Widget> get _actions => [
        if (hasQueuedPhotos)
          IconButton(
              tooltip: 'Очередь всех заказов',
              icon: const Icon(Icons.cloud_upload_outlined),
              onPressed: () {
                final destination = queue;
                Navigator.push(context,
                    MaterialPageRoute(builder: (_) => _QueuePage(destination)));
              }),
        ScanButton(onPressed: _scanCamera),
      ];

  List<Widget> _photos() => [
        for (final j in local) localTile(j),
        for (final n in names)
          if (!local.any((j) => n == '${j.order}_${j.id}.jpg'))
            tile(
                _RemotePhoto(order, n,
                    cutting: widget.cutting,
                    small: true,
                    key: ValueKey('$order/$n')),
                () => _RemotePhoto(order, n, cutting: widget.cutting),
                archiveName: n)
      ];

  Widget _cuttingPage(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(cuttingSection.label,
            maxLines: 2, style: const TextStyle(fontSize: 18, height: 1.1)),
        actions: _actions,
      ),
      body: SafeArea(
        top: false,
        child: order.isEmpty
            ? ListView(
                padding: const EdgeInsets.all(16),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  TextField(
                    controller: input,
                    autofocus: input.text.isNotEmpty,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.search,
                    onChanged: (_) {
                      if (_orderError != null) {
                        setState(() => _orderError = null);
                      }
                    },
                    onSubmitted: _submitOrder,
                    decoration: InputDecoration(
                      labelText: 'Номер заказа',
                      hintText: '5 или 6 цифр',
                      border: const OutlineInputBorder(),
                      errorText: _orderError,
                      errorMaxLines: 2,
                      suffixIcon: IconButton(
                        tooltip: 'Открыть заказ',
                        icon: const Icon(Icons.search),
                        onPressed: () => _submitOrder(input.text),
                      ),
                    ),
                  ),
                  const SizedBox(height: 40),
                  Center(
                    child: IconButton(
                      onPressed: _scanCamera,
                      icon: const Icon(Icons.qr_code_scanner),
                      tooltip: 'Сканировать заказ',
                      iconSize: 56,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('Или отсканируйте код заказа',
                      textAlign: TextAlign.center),
                ],
              )
            : RefreshIndicator(
                onRefresh: refresh,
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(children: [
                                Expanded(
                                  child: Text('Заказ № $order',
                                      style: theme.textTheme.headlineSmall),
                                ),
                                IconButton(
                                  tooltip: 'Изменить номер заказа',
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed: () {
                                    input.selection = TextSelection(
                                        baseOffset: 0,
                                        extentOffset: order.length);
                                    _setOrder('');
                                  },
                                ),
                              ]),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: _addPhotos,
                                icon: const Icon(Icons.add_a_photo_outlined),
                                label: const Text('Добавить фото'),
                                style: FilledButton.styleFrom(
                                    minimumSize: const Size.fromHeight(52)),
                              ),
                              if (local.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child:
                                      Text('Ожидают отправки: ${local.length}'),
                                ),
                              if (notice.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: Text(notice,
                                      style: TextStyle(
                                          color: theme.colorScheme.error)),
                                ),
                            ]),
                      ),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverGrid.extent(
                        maxCrossAxisExtent: 150,
                        mainAxisSpacing: 6,
                        crossAxisSpacing: 6,
                        children: _photos(),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.cutting) return _cuttingPage(context);
    final valid = WarehouseQueue.orderPattern.hasMatch(order);
    return Scaffold(
        appBar:
            AppBar(title: const Text('Ящик с фурнитурой'), actions: _actions),
        body: Column(children: [
          const SizedBox(height: 8),
          Padding(
              padding: const EdgeInsets.all(8),
              child: TextField(
                  controller: input,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: (_) {
                    if (order.isNotEmpty) _setOrder('');
                  },
                  onSubmitted: select,
                  decoration: InputDecoration(
                      labelText: 'Заказ',
                      hintText: 'Заказ',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: IconButton(
                          icon: const Icon(Icons.clear_sharp,
                              color: Colors.black),
                          onPressed: () => select('')),
                      border: const OutlineInputBorder(
                          borderRadius:
                              BorderRadius.all(Radius.circular(25)))))),
          if (order.isNotEmpty && !valid) const Text('Проверьте номер заказа'),
          if (notice.isNotEmpty) Text(notice),
          Expanded(
              child: GridView.count(
                  crossAxisCount: 3,
                  childAspectRatio: 1,
                  padding: const EdgeInsets.all(2),
                  mainAxisSpacing: 2,
                  crossAxisSpacing: 2,
                  children: _photos()))
        ]),
        floatingActionButton: !valid
            ? null
            : FloatingActionButton(
                onPressed: _addPhotos, child: const Icon(Icons.photo_camera)));
  }
}

class _ArchivePreview extends StatefulWidget {
  final String order, name;
  const _ArchivePreview(this.order, this.name);
  @override
  State<_ArchivePreview> createState() => _ArchivePreviewState();
}

class _ArchivePreviewState extends State<_ArchivePreview> {
  bool deleting = false;
  Future<void> remove() async {
    final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Удалить снимок?'),
              content: Text(
                  'Снимок будет удалён из архива заказа ${widget.order}, включая его копию для политона, если она есть.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Отмена')),
                TextButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Удалить')),
              ],
            ));
    if (yes != true || !mounted) return;
    setState(() => deleting = true);
    try {
      await PhotoApi.delete(widget.order, widget.name);
      if (mounted) {
        setState(() => deleting = false);
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        setState(() => deleting = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e is PhotoProblem
                ? e.message
                : 'Нет подтверждения удаления. Проверьте связь и повторите.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !deleting,
      child: Scaffold(
        appBar: AppBar(title: Text('Заказ ${widget.order}'), actions: [
          IconButton(
              tooltip: 'Удалить снимок',
              onPressed: deleting ? null : remove,
              icon: const Icon(Icons.delete_outline)),
        ]),
        body: deleting
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: InteractiveViewer(
                    maxScale: 5,
                    child: _RemotePhoto(widget.order, widget.name))),
      ));
}

class _RemotePhoto extends StatefulWidget {
  final String order, name;
  final bool small, cutting;
  const _RemotePhoto(this.order, this.name,
      {this.small = false, this.cutting = false, super.key});
  @override
  State<_RemotePhoto> createState() => _RemoteState();
}

class _RemoteState extends State<_RemotePhoto> {
  late final Future<Uint8List> bytes = PhotoApi.request(
      '${PhotoApi.listPath(widget.order, cutting: widget.cutting)}/${Uri.encodeComponent(widget.name)}');
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
      future: bytes,
      builder: (context, s) {
        if (s.hasError) return const Icon(Icons.broken_image);
        if (!s.hasData) return const Center(child: CircularProgressIndicator());
        return Image.memory(s.data!,
            cacheWidth: widget.small ? 260 : null,
            fit: widget.small ? BoxFit.cover : BoxFit.contain);
      });
}

class _QueuePage extends StatelessWidget {
  const _QueuePage(this.q);
  final WarehouseQueue q;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
        appBar: AppBar(title: const Text('Очередь этого устройства')),
        body: AnimatedBuilder(
            animation: q,
            builder: (_, __) => FutureBuilder<List<PhotoJob>>(
                future: q.jobs(),
                builder: (_, s) {
                  if (s.hasError) {
                    return const Center(
                        child: Text('Не удалось прочитать очередь'));
                  }
                  if (!s.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (s.data!.isEmpty) {
                    return const Center(child: Text('Все снимки доставлены'));
                  }
                  return ListView(children: [
                    for (final j in s.data!)
                      FutureBuilder<Map>(
                          future: j.state(),
                          builder: (_, state) => ListTile(
                              title: Text('Заказ ${j.order}'),
                              subtitle: Text(
                                  '${DateTime.fromMillisecondsSinceEpoch(j.created).toLocal()}\n${state.data?['error'] ?? 'Ожидает отправки'}')))
                  ]);
                })));
  }
}
