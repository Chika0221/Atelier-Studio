import 'dart:math' as math;

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_icons.dart';
import '../../app/motion.dart';
import '../../core/ipc/messages.dart';
import '../../data/daemon_connection.dart';

/// Vialモードに入る / 抜ける（ipc.md §4.3.1）。画面はデーモンから届くイベントで切り替わる。
Future<void> setVialMode(BuildContext context, WidgetRef ref, bool active) async {
  final api = ref.read(daemonConnectionProvider).api;
  if (api == null) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    await api.request(IpcMethods.vialModeSet, {'active': active});
  } on IpcError catch (e) {
    final message = e.code == IpcError.unknownMethod ? 'デーモンが古いため、Vialモードを切り替えられません' : e.message;
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}

/// Vialモード中であることと［解除］を出す帯。どの画面でも見える位置に置く。
class VialModeBar extends StatelessWidget {
  const VialModeBar({super.key, required this.active, required this.onExit});

  final bool active;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SpringValue(
      target: active ? 1.0 : 0.0,
      motion: SpringMotion.defaultSpatial,
      builder: (context, t) {
        if (!active && t <= 0.01) return const SizedBox.shrink();
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: math.max(0, t),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 16, 8),
              child: Material(
                color: scheme.tertiaryContainer,
                shape: const StadiumBorder(),
                child: Padding(
                  padding: const EdgeInsets.only(left: 16, right: 4),
                  child: Row(
                    children: [
                      Icon(AppIcons.swap, size: 18, color: scheme.onTertiaryContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Vialモード中: Vial アプリに譲るため、キーボードを手放しています',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onTertiaryContainer),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('vial-mode-exit'),
                        onPressed: active ? onExit : null,
                        style: TextButton.styleFrom(foregroundColor: scheme.onTertiaryContainer),
                        child: const Text('解除'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
