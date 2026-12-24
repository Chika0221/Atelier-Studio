import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/agent_scope.dart';
import '../../core/ipc/messages.dart';
import '../../core/keyboard/keycodes.dart';
import '../keymap/keymap_controller.dart';
import '../keymap/keymap_draft.dart';
import '../keymap/keymap_history.dart';
import '../keymap/widgets/keyboard_view.dart';
import 'agent_controller.dart';
import 'macro_review_view.dart';

/// AI（CLI・エージェント）の書き込みの承認ダイアログを開く（上位仕様 7.7）。タイトルバーの承認待ち件数から。
///
/// 承認待ちが全部片付いたら自分で閉じる。
Future<void> showApprovalDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const ApprovalDialog());

/// 承認待ち1件ずつ、呼び出し元・コマンド・差分（配列図に重ねる）・ガードレールの警告・期限を見せて、承認 / 却下する。
class ApprovalDialog extends ConsumerStatefulWidget {
  const ApprovalDialog({super.key});

  @override
  ConsumerState<ApprovalDialog> createState() => _ApprovalDialogState();
}

class _ApprovalDialogState extends ConsumerState<ApprovalDialog> {
  int _index = 0;
  int? _layer;
  bool _busy = false;
  Timer? _tick;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    // 残り時間を 1 秒ごとに更新する
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _resolve(PendingItem item, {required bool approve}) async {
    setState(() => _busy = true);
    final ctrl = ref.read(agentControllerProvider.notifier);
    if (approve) {
      await ctrl.approve(item.pending.id);
    } else {
      await ctrl.reject(item.pending.id);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(agentControllerProvider);
    ref.listen(agentControllerProvider.select((s) => s.pending.isEmpty), (_, empty) {
      if (empty && mounted) Navigator.of(context).maybePop();
    });
    ref.listen(agentControllerProvider.select((s) => s.notice), (prev, n) {
      if (n == null || n.seq == prev?.seq || !mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(n.message)));
    });

    final pending = st.pending;
    // AI が提案している間は、ダイアログ全体を AGENT の色にする
    return AgentScope(
      active: true,
      label: 'AGENT',
      padding: const EdgeInsets.all(14),
      child: pending.isEmpty
          ? AlertDialog(
              title: const Text('承認待ちはありません'),
              actions: [TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('閉じる'))],
            )
          : _body(context, pending, pending[_index.clamp(0, pending.length - 1)]),
    );
  }

  Widget _body(BuildContext context, List<PendingItem> all, PendingItem item) {
    final p = item.pending;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final size = MediaQuery.sizeOf(context);
    final index = all.indexOf(item);
    final remaining = item.remainingSecs(_now);
    final macro = p.macro;
    final base = ref.watch(keymapControllerProvider.select((s) => s.draft?.base));
    final table = KeycodeTable(base?.keycodeVersion ?? 6);
    final blocked = p.findings.any((f) => f.blocking);

    final layers = ({for (final c in p.changes) c.layer}.toList()..sort());
    final layer = layers.contains(_layer) ? _layer! : (layers.isEmpty ? 0 : layers.first);
    final inLayer = [
      for (final c in p.changes)
        if (c.layer == layer) c,
    ];
    final keys = {for (final c in inLayer) (row: c.row, col: c.col)};
    final who = p.source == HistorySource.agent ? 'AI' : 'CLI';
    final (question, approveLabel) = switch (macro?.kind) {
      null => ('AI の変更を承認しますか？', '承認して書き込む'),
      MacroReviewKind.save => ('$who のマクロの保存を承認しますか？', '承認して保存'),
      MacroReviewKind.delete => ('$who のマクロの削除を承認しますか？', '承認して削除'),
      _ => ('$who のマクロの実行を承認しますか？', '承認して実行'),
    };

    return AlertDialog(
      icon: const Icon(Icons.smart_toy_rounded),
      title: Text(all.length > 1 ? '$question（${index + 1} / ${all.length}）' : question),
      content: SizedBox(
        width: (size.width * 0.7).clamp(320, 760),
        height: (size.height * 0.62).clamp(260, 620),
        child: SingleChildScrollView(
          // 次の承認待ちに移ったら、先頭から読めるようにする
          key: ValueKey(p.id),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Chip(
                    avatar: const Icon(Icons.terminal_rounded, size: 18),
                    label: Text('呼び出し元: ${historySourceLabel(p.source)}'),
                  ),
                  Text(
                    macro == null ? '${p.changedCount} キー・${p.summary}' : visibleText(p.summary),
                    style: text.bodyMedium,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _CommandBox(text: p.command),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.timer_outlined, size: 18, color: remaining <= 10 ? scheme.error : scheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Text(
                    remaining == 0 ? '期限です（過ぎると却下として扱います）' : '期限まで ${_mmss(remaining)}（過ぎると却下として扱います）',
                    style: text.bodySmall?.copyWith(color: remaining <= 10 ? scheme.error : scheme.onSurfaceVariant),
                  ),
                ],
              ),
              if (p.findings.isNotEmpty) ...[
                const SizedBox(height: 12),
                for (final f in p.findings) _FindingRow(finding: f),
              ],
              const SizedBox(height: 12),
              if (macro != null) MacroReviewView(review: macro) else Text('変更点', style: text.titleSmall),
              if (layers.length > 1)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      for (final l in layers)
                        ChoiceChip(
                          label: Text('レイヤー $l'),
                          selected: l == layer,
                          onSelected: (_) => setState(() => _layer = l),
                        ),
                    ],
                  ),
                ),
              if (base != null && p.changes.isNotEmpty)
                SizedBox(
                  height: 220,
                  child: KeyboardView(
                    draft: KeymapDraft(base),
                    layer: layer,
                    selected: null,
                    enabled: false,
                    onSelect: (_) {},
                    preview: {for (final c in inLayer) (row: c.row, col: c.col): c},
                    agentKeys: keys,
                  ),
                ),
              const SizedBox(height: 8),
              for (final c in p.changes.take(40))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(describeKeyDiff(c, table), style: text.bodySmall?.copyWith(fontFamily: 'monospace')),
                ),
              if (p.changes.length > 40) Text('… ほか ${p.changes.length - 40} キー', style: text.bodySmall),
            ],
          ),
        ),
      ),
      actions: [
        if (all.length > 1) ...[
          IconButton(
            tooltip: '前の承認待ち',
            onPressed: index > 0 ? () => setState(() => _index = index - 1) : null,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          IconButton(
            tooltip: '次の承認待ち',
            onPressed: index < all.length - 1 ? () => setState(() => _index = index + 1) : null,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ],
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).maybePop(), child: const Text('あとで')),
        TextButton(onPressed: _busy ? null : () => _resolve(item, approve: false), child: const Text('却下')),
        FilledButton(
          onPressed: _busy || blocked || remaining == 0 ? null : () => _resolve(item, approve: true),
          child: Text(approveLabel),
        ),
      ],
    );
  }

  static String _mmss(int secs) => '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
}

class _CommandBox extends StatelessWidget {
  const _CommandBox({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(12)),
      child: SelectableText(
        '\$ $text',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
      ),
    );
  }
}

/// ガードレールの検査結果1件。色だけでなく、アイコンと「警告」「ブロック」の文字でも区別する。
class _FindingRow extends StatelessWidget {
  const _FindingRow({required this.finding});
  final Finding finding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final blocking = finding.blocking;
    final color = blocking ? scheme.error : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(blocking ? Icons.block_rounded : Icons.warning_amber_rounded, size: 18, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${blocking ? 'ブロック' : '警告'} [${finding.guard}] ${finding.message}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
