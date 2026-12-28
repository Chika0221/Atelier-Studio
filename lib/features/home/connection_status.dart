import 'package:material_ui/material_ui.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../app/theme.dart';
import '../../core/ipc/messages.dart';
import '../../data/daemon_connection.dart';
import '../../data/keyboard_repository.dart';

/// 「デーモンに繋がらない」「キーボードが無い」などのときに出す大きな案内。
class StatusMessage extends StatelessWidget {
  const StatusMessage({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.hints = const [],
    this.action,
    this.loading = false,
    this.shape,
  });

  final IconData icon;
  final String title;
  final String? message;
  final List<String> hints;
  final Widget? action;
  final bool loading;

  /// アイコンを囲む M3E の形。状態ごとに変えて見分けやすくする。
  final RoundedPolygon? shape;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (loading)
                // M3E の読み込み表示（形が変わりながら回る）
                const LoadingIndicator.contained(
                  constraints: BoxConstraints.tightFor(width: 88, height: 88),
                  semanticsLabel: '読み込み中',
                )
              else
                // M3E の形（MaterialShapes）でアイコンを囲む
                Container(
                  width: 96,
                  height: 96,
                  decoration: ShapeDecoration(
                    color: scheme.secondaryContainer,
                    shape: MaterialShapeBorder(shape: shape ?? MaterialShapes.cookie9Sided),
                  ),
                  child: Icon(icon, size: 44, color: scheme.onSecondaryContainer),
                ),
              const SizedBox(height: 24),
              Text(title, style: text.headlineSmall, textAlign: TextAlign.center),
              if (message != null) ...[
                const SizedBox(height: 12),
                Text(
                  message!,
                  style: text.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
                  textAlign: TextAlign.center,
                ),
              ],
              if (hints.isNotEmpty) ...[
                const SizedBox(height: 20),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: AppShapes.large),
                  child: SelectableText(
                    hints.join('\n'),
                    style: text.bodyMedium?.copyWith(fontFamily: 'monospace', height: 1.6),
                  ),
                ),
              ],
              if (action != null) ...[const SizedBox(height: 24), action!],
            ],
          ),
        ),
      ),
    );
  }
}

/// キーボードを操作できる状態か（[ConnectionGate] が中身を出すのと同じ条件）。
final keyboardReadyProvider = Provider<bool>(
  (ref) =>
      ref.watch(daemonConnectionProvider).phase == DaemonPhase.connected &&
      ref.watch(keyboardStatusProvider)?.state == KeyboardState.connected,
);

/// デーモン・キーボードの状態を見て、繋がっていなければ案内を、繋がっていれば [child] を出す。
class ConnectionGate extends ConsumerWidget {
  const ConnectionGate({super.key, required this.child, this.showInVialMode = false});

  final Widget child;

  /// Vialモード中も [child] を出すか（最後に読んだ内容を読み取り専用で見せられるとき）。
  final bool showInVialMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conn = ref.watch(daemonConnectionProvider);
    final kb = ref.watch(keyboardStatusProvider);
    final retry = FilledButton.tonalIcon(
      onPressed: () => ref.read(daemonConnectionProvider.notifier).retry(),
      icon: const Icon(Icons.refresh_rounded),
      label: const Text('再試行'),
    );

    switch (conn.phase) {
      case DaemonPhase.connecting:
        return const StatusMessage(icon: Icons.hub_rounded, title: 'デーモンに接続しています…', loading: true);
      case DaemonPhase.unavailable:
        return StatusMessage(
          icon: Icons.power_off_rounded,
          shape: MaterialShapes.clover4Leaf,
          title: 'デーモンが動いていません',
          message: '${conn.message ?? ''}\n数秒ごとに自動で再接続します。［再試行］はデーモンの起動も試します。',
          hints: const [
            '# 開発中はリポジトリで:',
            'cd daemon && cargo run -p atelier-daemon',
            '# インストール後は:',
            'systemctl --user start atelier-daemon',
          ],
          action: retry,
        );
      case DaemonPhase.incompatible:
        return StatusMessage(
          icon: Icons.sync_problem_rounded,
          title: 'デーモンと話せません',
          message: conn.message,
          action: retry,
        );
      case DaemonPhase.connected:
        break;
    }

    if (kb == null) {
      return const StatusMessage(icon: Icons.keyboard_rounded, title: 'キーボードを確認しています…', loading: true);
    }
    return switch (kb.state) {
      KeyboardState.connected => child,
      KeyboardState.closedByVialMode when showInVialMode => child,
      KeyboardState.closedByVialMode => const StatusMessage(
        icon: Icons.swap_horiz_rounded,
        title: 'Vialモード中です',
        message: 'Vial アプリに譲るため、キーボードを手放しています。解除すると読み直します。',
      ),
      KeyboardState.notFound => StatusMessage(
        icon: Icons.keyboard_alt_outlined,
        shape: MaterialShapes.pill,
        title: 'Vial キーボードが見つかりません',
        message: 'Vial ファームのキーボードを USB で繋いでください。挿すと自動で見つけます。\n${kb.message ?? ''}',
      ),
      KeyboardState.permissionDenied => StatusMessage(
        icon: Icons.lock_rounded,
        shape: MaterialShapes.softBurst,
        title: 'キーボードを開く権限がありません',
        message: '${kb.message ?? ''}\nudev ルールを入れると、root なしで開けるようになります。',
        hints: const [
          'sudo install -m 644 packaging/linux/59-atelier.rules /etc/udev/rules.d/',
          'sudo udevadm control --reload-rules',
          'sudo udevadm trigger --subsystem-match=hidraw',
          '# 詳しくは docs/linux-setup.md',
        ],
      ),
      KeyboardState.unsupported => StatusMessage(
        icon: Icons.help_outline_rounded,
        title: 'Vial に対応していないキーボードです',
        message: kb.message,
      ),
      KeyboardState.error || KeyboardState.unknown => StatusMessage(
        icon: Icons.error_outline_rounded,
        title: 'キーボードと通信できません',
        message: '${kb.message ?? ''}\n挿し直すと繋ぎ直します。',
      ),
    };
  }
}
