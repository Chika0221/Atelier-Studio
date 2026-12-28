import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_icons.dart';
import '../../core/ipc/messages.dart';
import '../../core/keyboard/keycodes.dart';
import '../../data/daemon_connection.dart';
import '../home/connection_status.dart';
import '../keymap/keymap_history.dart';
import 'agent_controller.dart';

/// ⑥ 設定 › AI の操作の監査ログ（上位仕様 7.7 の G8）。GUI の書き込みも含め、誰が・何を・承認されたかを新しい順に出す。
/// 中身はデーモンの `audit.jsonl`（`audit.list`）。キーストロークやマクロの入力文字は入らない。
class AuditPage extends ConsumerWidget {
  const AuditPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conn = ref.watch(daemonConnectionProvider);
    final log = ref.watch(auditLogProvider);
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 16),
      children: [
        Row(
          children: [
            Expanded(child: Text('AI の操作の監査ログ', style: text.headlineSmall)),
            IconButton.filledTonal(
              tooltip: '読み直す',
              onPressed: conn.phase == DaemonPhase.connected
                  ? () => ref.read(auditLogProvider.notifier).refresh()
                  : () => ref.read(daemonConnectionProvider.notifier).retry(),
              icon: const Icon(AppIcons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'キーマップ・マクロへの書き込みの記録です（直近 200 件）。キー入力の内容は記録しません。',
          style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        if (conn.phase != DaemonPhase.connected)
          const SizedBox(
            height: 320,
            child: StatusMessage(icon: AppIcons.plugOff, title: 'デーモンに繋がっていません'),
          )
        else
          log.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) =>
                Text(e is IpcError && e.code == IpcError.unknownMethod ? 'デーモンが古いため、監査ログを読めません' : '読めませんでした: $e'),
            data: (entries) => entries.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: Text('まだ記録はありません')),
                  )
                : Column(children: [for (final e in entries) AuditTile(entry: e)]),
          ),
      ],
    );
  }
}

/// 結果の表示名。色だけでなく文字でも区別する。
String auditResultLabel(String result) => switch (result) {
  AuditResult.ok => '成功',
  AuditResult.rejected => '却下',
  AuditResult.blocked => 'ブロック',
  AuditResult.failed => '失敗',
  AuditResult.expired => '期限切れ',
  _ => result,
};

String auditApprovalLabel(String approval) => switch (approval) {
  'not_required' => '承認不要',
  'approved' => '承認済み',
  'rejected' => '却下',
  'expired' => '期限切れ',
  _ => approval,
};

/// 変わったキーの要約（先頭 3 件まで。残りは件数）。
String auditDiffSummary(AuditEntry e, KeycodeTable table) {
  if (e.changedCount == 0) return '';
  final head = [for (final c in e.changes.take(3)) describeKeyDiff(c, table)].join(' / ');
  final rest = e.changedCount - e.changes.take(3).length;
  return rest > 0 ? '${e.changedCount} キー: $head … ほか $rest キー' : '${e.changedCount} キー: $head';
}

class AuditTile extends StatelessWidget {
  const AuditTile({super.key, required this.entry});
  final AuditEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final ok = entry.result == AuditResult.ok;
    final diff = auditDiffSummary(entry, KeycodeTable(6));
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          leading: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: ok ? scheme.primaryContainer : scheme.errorContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(
              ok ? AppIcons.check : AppIcons.close,
              color: ok ? scheme.onPrimaryContainer : scheme.onErrorContainer,
            ),
          ),
          title: Text(entry.command, style: text.titleSmall?.copyWith(fontFamily: 'monospace')),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${formatHistoryTime(entry.at, DateTime.now())}・${historySourceLabel(entry.caller)}・'
                '${auditResultLabel(entry.result)}・${auditApprovalLabel(entry.approval)}',
              ),
              if (diff.isNotEmpty) Text(diff) else Text(entry.summary),
              if (entry.errorCode != null) Text('エラー: ${entry.errorCode}', style: TextStyle(color: scheme.error)),
            ],
          ),
          isThreeLine: true,
        ),
      ),
    );
  }
}
