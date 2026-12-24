import 'package:material_ui/material_ui.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../app/theme.dart';
import '../../../core/ipc/messages.dart';
import '../../../data/daemon_connection.dart';
import '../../../data/keyboard_repository.dart';

/// ⑥ 設定 › 診断。デーモンに結果を問い合わせて出す（HID を開くのはデーモンだけ）。
class DiagnosticsPage extends ConsumerWidget {
  const DiagnosticsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conn = ref.watch(daemonConnectionProvider);
    final diag = ref.watch(diagnosticsProvider);
    final kb = ref.watch(keyboardStatusProvider);
    final text = Theme.of(context).textTheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 16),
      children: [
        Row(
          children: [
            Expanded(child: Text('診断', style: text.headlineSmall)),
            IconButton.filledTonal(
              tooltip: '問い合わせ直す',
              onPressed: conn.phase == DaemonPhase.connected
                  ? () => ref.read(diagnosticsProvider.notifier).refresh()
                  : () => ref.read(daemonConnectionProvider.notifier).retry(),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _Tile(
          icon: Icons.hub_rounded,
          title: 'デーモン',
          ok: conn.phase == DaemonPhase.connected,
          detail: switch (conn.phase) {
            DaemonPhase.connected => 'v${conn.api?.daemonVersion ?? '?'} に接続中',
            DaemonPhase.connecting => '接続しています…',
            _ => conn.message ?? '接続できません',
          },
        ),
        if (kb?.keyboard case final k?)
          _Tile(
            icon: Icons.keyboard_rounded,
            title: 'キーボード',
            ok: true,
            detail: '${k.name}\n${k.path}・UID ${k.keyboardUid}',
          ),
        if (diag != null) ...[
          _CheckTile(icon: Icons.usb_rounded, title: 'HID（usage page 0xFF60）', check: diag.hid),
          _CheckTile(icon: Icons.rule_rounded, title: 'udev ルール', check: diag.udev),
          _CheckTile(icon: Icons.volume_up_rounded, title: '音声（pactl）', check: diag.audio),
          if (diag.uinput != null)
            _CheckTile(icon: Icons.keyboard_command_key_rounded, title: 'マクロのキー送信（/dev/uinput）', check: diag.uinput!),
        ],
      ],
    );
  }
}

class _CheckTile extends StatelessWidget {
  const _CheckTile({required this.icon, required this.title, required this.check});
  final IconData icon;
  final String title;
  final Check check;

  @override
  Widget build(BuildContext context) => _Tile(
    icon: icon,
    title: title,
    ok: check.status != 'error',
    // Vialモードで手放しているのは異常ではないので、エラーの色にしない
    paused: check.code == 'closed_by_vial_mode',
    detail: switch (check.status) {
      _ when check.code == 'closed_by_vial_mode' => check.message ?? 'Vialモードのため手放しています',
      'ok' => '問題ありません',
      'not_applicable' => 'この OS では対象外です',
      _ => [check.code, check.message].whereType<String>().join(': '),
    },
  );
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.title, required this.ok, required this.detail, this.paused = false});
  final IconData icon;
  final String title;
  final bool ok;
  final String detail;

  /// 正常でも異常でもなく、意図して止めている。
  final bool paused;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          leading: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: paused
                  ? scheme.secondaryContainer
                  : ok
                  ? scheme.primaryContainer
                  : scheme.errorContainer,
              borderRadius: AppShapes.large,
            ),
            child: Icon(
              icon,
              color: paused
                  ? scheme.onSecondaryContainer
                  : ok
                  ? scheme.onPrimaryContainer
                  : scheme.onErrorContainer,
            ),
          ),
          title: Text(title),
          subtitle: SelectableText(detail),
          trailing: Icon(
            paused
                ? Icons.pause_circle_rounded
                : ok
                ? Icons.check_circle_rounded
                : Icons.error_rounded,
            color: paused
                ? scheme.secondary
                : ok
                ? scheme.primary
                : scheme.error,
          ),
        ),
      ),
    );
  }
}
