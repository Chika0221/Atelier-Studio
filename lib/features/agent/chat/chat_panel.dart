// チャットパネルの中身。逆のテーマの中で描く（ChatFrame が Theme を差し替える）。
import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../agent_controller.dart';
import '../approval_dialog.dart';
import 'chat_controller.dart';
import 'claude_launch.dart';
import 'markdown_lite.dart';

class ChatPanel extends ConsumerStatefulWidget {
  const ChatPanel({super.key, this.draggable = false});

  final bool draggable;

  @override
  ConsumerState<ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends ConsumerState<ChatPanel> {
  late final ChatController _controller = ref.read(chatControllerProvider.notifier);
  late final TextEditingController _input = TextEditingController(text: _controller.draft);
  late final FocusNode _inputFocus = FocusNode(debugLabel: 'chat-input', onKeyEvent: _onKey);

  @override
  void initState() {
    super.initState();
    _input.addListener(() => _controller.draft = _input.text);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _inputFocus.requestFocus();
      _controller.check();
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  /// Enter で送信、Shift+Enter は改行。日本語入力の変換中の Enter は変換の確定に任せる。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is! KeyDownEvent || (key != LogicalKeyboardKey.enter && key != LogicalKeyboardKey.numpadEnter)) {
      return KeyEventResult.ignored;
    }
    final composing = _input.value.composing;
    if (HardwareKeyboard.instance.isShiftPressed || (composing.isValid && !composing.isCollapsed)) {
      return KeyEventResult.ignored;
    }
    _send();
    return KeyEventResult.handled;
  }

  void _send() {
    if (_controller.send(_input.text)) _input.clear();
    _inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final chat = ref.watch(chatControllerProvider);
    final pending = ref.watch(agentControllerProvider.select((s) => s.pending.length));
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final entries = <Widget>[
      if (chat.items.isEmpty && chat.problem == null)
        Text(
          'キーの割り当てを、ことばで頼めます。\n書き込みは、承認してから反映されます。\nEnter で送信、Shift+Enter で改行。',
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
      for (final item in chat.items)
        switch (item) {
          UserItem(:final text) => _UserBubble(text),
          AssistantItem(:final text) => MarkdownLite(text),
          CommandItem() => _CommandCard(key: ValueKey(item.id), item: item),
          NoticeItem(:final text, :final isError) => Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(color: isError ? scheme.error : scheme.onSurfaceVariant),
          ),
        },
      if (chat.busy && chat.items.lastOrNull is! AssistantItem)
        Row(
          children: [
            const LoadingIndicator(constraints: BoxConstraints.tightFor(width: 28, height: 28)),
            const SizedBox(width: 8),
            Expanded(child: Text(chat.status ?? '考えています…', style: theme.textTheme.bodySmall)),
          ],
        ),
      if (chat.problem case final problem?) _ProblemCard(problem: problem, onRetry: _controller.retry),
    ];

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 0, 0),
      child: Row(
        children: [
          Expanded(
            // 狭いパネルで［止める］も出るときは、見出しを省いてボタンに場所を譲る
            child: LayoutBuilder(
              builder: (context, box) => box.maxWidth < 100
                  ? const SizedBox.shrink()
                  : Text('Claude Code', style: theme.textTheme.titleMedium, overflow: TextOverflow.ellipsis),
            ),
          ),
          if (chat.busy)
            TextButton.icon(
              onPressed: _controller.stop,
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('止める'),
            ),
          TextButton.icon(
            onPressed: _controller.newConversation,
            icon: const Icon(Icons.add_comment_outlined),
            label: const Text('新しい会話'),
          ),
          IconButton(
            tooltip: 'チャットを閉じる',
            onPressed: ref.read(chatPanelOpenProvider.notifier).close,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // MoveWindow は中で Column + Expanded に包むので、縦の Column には高さを決めて置く
          if (widget.draggable) SizedBox(height: 52, child: MoveWindow(child: header)) else header,
          Expanded(
            child: SelectionArea(
              // 下を基準にして、新しい発言が見える位置を保つ
              child: ListView.separated(
                reverse: true,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                itemCount: entries.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (_, i) => entries[entries.length - 1 - i],
              ),
            ),
          ),
          if (pending > 0) _ApprovalCard(count: pending),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  focusNode: _inputFocus,
                  minLines: 1,
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                  // アプリ画面を押したときのフォーカスは ChatFrame が戻す
                  onTapOutside: (_) {},
                  decoration: InputDecoration(
                    hintText: 'キーの変更を頼む',
                    filled: true,
                    fillColor: scheme.surfaceContainerLowest,
                    border: const OutlineInputBorder(borderRadius: AppShapes.extraLarge, borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ListenableBuilder(
                listenable: _input,
                builder: (context, _) => IconButton.filled(
                  tooltip: '送信',
                  onPressed: chat.busy || _input.text.trim().isEmpty ? null : _send,
                  style: IconButton.styleFrom(
                    shape: MaterialShapeBorder(shape: MaterialShapes.cookie9Sided),
                    fixedSize: const Size.square(48),
                  ),
                  icon: const Icon(Icons.arrow_upward_rounded),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.only(left: 40),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: AppShapes.largeIncreased,
        ),
        child: Text(text, style: theme.textTheme.bodyMedium),
      ),
    );
  }
}

/// AI が実行したコマンド。押すと出力を出す。
class _CommandCard extends StatefulWidget {
  const _CommandCard({super.key, required this.item});
  final CommandItem item;

  @override
  State<_CommandCard> createState() => _CommandCardState();
}

class _CommandCardState extends State<_CommandCard> {
  bool _expanded = false;

  /// 出力の先頭だけを出す。
  static String _summary(String output) {
    final lines = output.split('\n');
    final head = lines.take(20).join('\n');
    final cut = head.length > 1500 ? head.substring(0, 1500) : head;
    return cut.length < output.length ? '$cut\n…（全 ${lines.length} 行）' : cut;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final item = widget.item;
    final mono = theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace');
    final (icon, color, label) = switch (item.status) {
      CommandStatus.running => (Icons.hourglass_top_rounded, scheme.onSurfaceVariant, '実行中'),
      CommandStatus.success => (Icons.check_circle_rounded, scheme.onSurface, '成功'),
      CommandStatus.failure => (Icons.error_rounded, scheme.error, '失敗'),
      CommandStatus.stopped => (Icons.stop_circle_rounded, scheme.onSurfaceVariant, '中止'),
    };
    final lines = item.command.split('\n');
    final command = lines.length > 1 ? '${lines.first} …' : lines.first;
    return Card(
      shape: const RoundedRectangleBorder(borderRadius: AppShapes.large),
      child: InkWell(
        onTap: () => setState(() => _expanded = !_expanded),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 18, color: color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('`$command` を実行', style: mono, maxLines: 2, overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 8),
                  Text(label, style: theme.textTheme.labelSmall?.copyWith(color: color)),
                  Icon(_expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
                ],
              ),
              if (_expanded) ...[
                const SizedBox(height: 8),
                if (lines.length > 1) Text(item.command, style: mono),
                Text(
                  item.output.isEmpty ? '（出力はありません）' : _summary(item.output),
                  style: mono?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ApprovalCard extends StatelessWidget {
  const _ApprovalCard({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: scheme.primaryContainer,
        shape: const RoundedRectangleBorder(borderRadius: AppShapes.large),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(
                count > 1 ? '承認待ちがあります（$count 件）' : '承認待ちがあります',
                style: theme.textTheme.titleSmall?.copyWith(color: scheme.onPrimaryContainer),
              ),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: scheme.onPrimaryContainer),
                // ダイアログはアプリ側のテーマで出すので、Navigator の context を使う
                onPressed: () => showApprovalDialog(Navigator.of(context).context),
                child: const Text('承認ダイアログを開く'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProblemCard extends StatelessWidget {
  const _ProblemCard({required this.problem, required this.onRetry});
  final ChatProblem problem;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final on = scheme.onErrorContainer;
    return Material(
      color: scheme.errorContainer,
      shape: const RoundedRectangleBorder(borderRadius: AppShapes.large),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            Text(problem.title, style: theme.textTheme.titleSmall?.copyWith(color: on)),
            if (problem.detail case final detail?)
              Text(
                detail,
                style: theme.textTheme.bodySmall?.copyWith(color: on, fontFamily: 'monospace'),
              ),
            Text(problem.next, style: theme.textTheme.bodySmall?.copyWith(color: on)),
            FilledButton(onPressed: onRetry, child: const Text('再試行')),
          ],
        ),
      ),
    );
  }
}
