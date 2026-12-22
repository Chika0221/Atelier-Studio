import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../core/ipc/messages.dart';
import 'macro_draft.dart';

/// マクロの保存・削除の承認ダイアログ（上位仕様 7.3.3「承認」）。承認したら `true`。
///
/// 出すのは、承認済みでないマクロ（未承認・承認後に外で書き換えられた・それらの複製）の保存と、削除。
/// 新規と、承認済みマクロを自分で編集した保存は［保存］操作自体を承認とみなし、このダイアログを出さない。
///
/// 初期表示は短い説明と、呼び出すユーザー定義アクションの名前・承認状態だけ。`.atmacro` の全文・差分・
/// アクションのファイルは［詳細を見る］で開いたときだけ出す（開閉はダイアログを開くたびに閉じた状態から）。
/// 内容を確かめていないファイルを承認してしまわないための確認。キー送信やテキスト入力だけでも、端末を開いて
/// 打ち込めば任意のコマンド実行に届くため。
Future<bool> confirmMacroPlan(BuildContext context, MacroPlanResult plan) async {
  final (title, button) = switch (plan.op) {
    MacroOp.create => ('このマクロを承認して保存しますか？', '承認して保存'),
    MacroOp.update => ('承認されていない内容を承認して保存しますか？', '承認して保存'),
    _ => ('マクロを削除しますか？', '承認して削除'),
  };
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.verified_user_rounded),
      title: Text(title),
      content: _MacroPlanBody(plan: plan),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('キャンセル')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(button)),
      ],
    ),
  );
  return ok == true;
}

/// [confirmMacroPlan] の中身。詳細の開閉の状態を持つ（ダイアログごとに閉じた状態から始まる）。
class _MacroPlanBody extends StatefulWidget {
  const _MacroPlanBody({required this.plan});
  final MacroPlanResult plan;

  @override
  State<_MacroPlanBody> createState() => _MacroPlanBodyState();
}

class _MacroPlanBodyState extends State<_MacroPlanBody> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    final size = MediaQuery.sizeOf(context);
    final text = Theme.of(context).textTheme;
    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          plan.op == MacroOp.delete
              ? '${plan.id} と承認記録を消します。'
              : '${plan.id} は承認されていない、または承認後に外で変更された内容です。保存すると、この内容を承認したものとして実行できるようになります。内容は［詳細を見る］で確かめられます。',
        ),
        if (plan.op == MacroOp.delete && plan.usedBy.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              'このマクロを呼んでいるマクロ（削除すると失敗するようになります）: ${plan.usedBy.join('、')}',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        // 安全のため、詳細を閉じていても呼び出すマクロ・アクションの名前と承認状態は見せる。
        for (final m in plan.macros)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              children: [
                Expanded(child: Text('呼び出すマクロ: ${m.name}（${m.id}）', style: text.titleSmall)),
                StatusChip(status: m.status),
              ],
            ),
          ),
        if (plan.macros.any((m) => m.status != ApprovalStatus.approved))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'このマクロを承認しても、呼び出すマクロは承認されません。承認されていないものがあると実行されません。',
              style: text.bodySmall,
            ),
          ),
        for (final a in plan.actions)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              children: [
                Expanded(child: Text('呼び出すユーザー定義アクション: ${a.name}（${a.id}）', style: text.titleSmall)),
                StatusChip(status: a.status),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: TextButton.icon(
              onPressed: () => setState(() => _open = !_open),
              icon: Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
              label: Text(_open ? '詳細を隠す' : '詳細を見る'),
            ),
          ),
        ),
        if (_open) ...[
          if (plan.op == MacroOp.update && plan.before != null && plan.after != null)
            _Section(
              title: '変更点',
              child: DiffView(lines: lineDiff(plan.before!, plan.after!)),
            ),
          if (plan.after != null)
            _Section(
              title: '保存する全文（${plan.id}.atmacro）',
              child: CodeBlock(text: plan.after!),
            ),
          if (plan.op == MacroOp.delete && plan.before != null)
            _Section(
              title: '削除する全文（${plan.id}.atmacro）',
              child: CodeBlock(text: plan.before!),
            ),
          for (final m in plan.macros)
            if (m.content != null)
              _Section(
                title: '呼び出すマクロ ${m.name}（${m.id}.atmacro）',
                child: CodeBlock(text: m.content!),
              ),
          for (final a in plan.actions)
            _Section(
              title: '${a.name}（${a.id}）のファイル',
              child: ActionFiles(action: a),
            ),
        ],
      ],
    );
    final width = (size.width * 0.7).clamp(320, 760).toDouble();
    if (!_open) return SizedBox(width: width, child: column);
    return SizedBox(
      width: width,
      height: (size.height * 0.6).clamp(240, 640).toDouble(),
      child: SingleChildScrollView(child: column),
    );
  }
}

/// ユーザー定義アクションの承認・削除の承認ダイアログ。`action.atact` とスクリプトの全文を見せる。
Future<bool> confirmActionPlan(BuildContext context, ActionPlanResult plan) async {
  final remove = plan.op == ActionOp.remove;
  final a = plan.action;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: Icon(remove ? Icons.delete_forever_rounded : Icons.verified_user_rounded),
      title: Text(remove ? 'ユーザー定義アクションを削除しますか？' : 'ユーザー定義アクションを承認しますか？'),
      content: _DialogBody(
        children: [
          Text(
            remove
                ? 'actions/${a.id}/ のディレクトリ（下のファイルすべて）と承認記録を消します。'
                : '承認すると、actions/${a.id}/ の全ファイルのハッシュを記録します。'
                      'ファイルを1つでも変える・足す・消すと、承認し直すまで実行されません。',
          ),
          if (remove && plan.usedBy.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'このアクションを呼んでいるマクロ（削除すると失敗するようになります）: ${plan.usedBy.join('、')}',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
            ),
          if (a.changedFiles.isNotEmpty)
            _Section(
              title: '前回の承認から変わったファイル',
              child: Text(
                [
                  for (final c in a.changedFiles)
                    '${switch (c.change) {
                      'added' => '追加',
                      'removed' => '削除',
                      _ => '変更',
                    }}: ${c.path}',
                ].join('\n'),
              ),
            ),
          _Section(
            title: '${a.name}（${a.id}）',
            trailing: StatusChip(status: a.status),
            child: ActionFiles(action: a),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('キャンセル')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(remove ? '承認して削除' : '承認する')),
      ],
    ),
  );
  return ok == true;
}

class _DialogBody extends StatelessWidget {
  const _DialogBody({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return SizedBox(
      width: (size.width * 0.7).clamp(320, 760),
      height: (size.height * 0.6).clamp(240, 640),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.trailing});
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleSmall)),
            ?trailing,
          ],
        ),
        const SizedBox(height: 8),
        child,
      ],
    ),
  );
}

/// アクションのディレクトリの全ファイル。
class ActionFiles extends StatelessWidget {
  const ActionFiles({super.key, required this.action});
  final ActionDetail action;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    if (action.files.isEmpty) return const Text('（ファイルがありません）');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final f in action.files) ...[
          Text('${f.path}（${f.size} バイト）', style: text.labelMedium),
          const SizedBox(height: 4),
          CodeBlock(text: f.content ?? '（テキストとして表示できません。バイナリか 256 KiB を超えています）'),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}

/// 等幅で全文を出す箱（選択してコピーできる）。
class CodeBlock extends StatelessWidget {
  const CodeBlock({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: AppShapes.medium),
      child: SelectableText(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace', height: 1.5),
      ),
    );
  }
}

/// 行の差分（+ / -）。
class DiffView extends StatelessWidget {
  const DiffView({super.key, required this.lines});
  final List<DiffLine> lines;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace', height: 1.5);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: AppShapes.medium),
      child: SelectableText.rich(
        TextSpan(
          children: [
            for (final l in lines)
              TextSpan(
                text: '$l\n',
                style: switch (l.kind) {
                  DiffKind.added => style?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700),
                  DiffKind.removed => style?.copyWith(color: scheme.error, decoration: TextDecoration.lineThrough),
                  DiffKind.same => style?.copyWith(color: scheme.onSurfaceVariant),
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// 承認状態の小さな札。
class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.status});
  final String status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (label, bg, fg) = switch (status) {
      ApprovalStatus.approved => ('承認済み', scheme.primaryContainer, scheme.onPrimaryContainer),
      ApprovalStatus.unapproved => ('未承認', scheme.tertiaryContainer, scheme.onTertiaryContainer),
      ApprovalStatus.modified => ('承認後に変更', scheme.errorContainer, scheme.onErrorContainer),
      ApprovalStatus.invalid => ('読めません', scheme.errorContainer, scheme.onErrorContainer),
      _ => (status, scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: ShapeDecoration(color: bg, shape: const StadiumBorder()),
      child: Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg)),
    );
  }
}
