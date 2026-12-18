import 'package:flutter/material.dart';

import 'update_service.dart';

class UpdateScope extends InheritedNotifier<UpdateService> {
  const UpdateScope({super.key, required super.notifier, required super.child});
}

class UpdateAction extends StatelessWidget {
  const UpdateAction({super.key});

  @override
  Widget build(BuildContext context) {
    final service =
        context.dependOnInheritedWidgetOfExactType<UpdateScope>()?.notifier;
    final release = service?.ready;
    if (service == null || release == null) return const SizedBox.shrink();

    Future<void> install() async {
      final message = await service.install();
      if (message != null && context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    }

    const orange = Color(0xFFE46000);
    const icon = Icon(Icons.system_update_rounded);
    final onPressed = service.installing ? null : install;
    final compact = MediaQuery.sizeOf(context).width < 440 ||
        MediaQuery.textScalerOf(context).scale(14) > 16;
    return Tooltip(
      message: 'Обновить «Склад» до ${release.version}',
      child: compact
          ? IconButton.filled(
              style: IconButton.styleFrom(
                backgroundColor: orange,
                foregroundColor: Colors.white,
              ),
              onPressed: onPressed,
              icon: icon,
            )
          : FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: orange,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed: onPressed,
              icon: icon,
              label: const Text('Обновить'),
            ),
    );
  }
}
