// チャットパネルの中身。背景は ChatLayout が塗る（提案の面を、背景と中身の間に描くため）。
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/agent_scope.dart';
import '../../../app/motion.dart';
import '../../../app/theme.dart';
import 'chat_controller.dart';
import 'claude_launch.dart';
import 'markdown_lite.dart';

class ChatPanel extends ConsumerStatefulWidget {
  const ChatPanel({super.key, this.approval});

  /// 承認の帯・カード。入力欄のすぐ上に置く。
  final Widget? approval;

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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ai = AgentColors.of(scheme.brightness);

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
        _ThinkingRow(
          key: const ValueKey('thinking'),
          since: chat.busySince ?? DateTime.now(),
          thinking: chat.thinking,
          status: chat.status,
        ),
      if (chat.problem case final problem?) _ProblemCard(problem: problem, onRetry: _controller.retry),
    ];

    final headerButton = IconButton.styleFrom(
      backgroundColor: scheme.surfaceContainerHigh,
      foregroundColor: scheme.onSurface,
      fixedSize: const Size.square(48),
      shape: const CircleBorder(),
      visualDensity: VisualDensity.standard,
    );
    final header = Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: ShapeDecoration(
            color: ai.container,
            shape: MaterialShapeBorder(shape: MaterialShapes.cookie9Sided),
          ),
          child: Icon(Icons.auto_awesome_rounded, size: 20, color: ai.onContainer),
        ),
        const SizedBox(width: 12),
        Expanded(
          // 狭くても省略せず、縮めて全部出す
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text('AI アシスタント', style: theme.textTheme.titleLarge?.copyWith(fontSize: 20)),
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: '新しい会話',
          style: headerButton,
          onPressed: _controller.newConversation,
          icon: const Icon(Icons.add_rounded),
        ),
        const SizedBox(width: 4),
        IconButton(
          tooltip: 'チャットを閉じる',
          style: headerButton,
          onPressed: ref.read(chatPanelOpenProvider.notifier).close,
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );

    const fieldBorder = OutlineInputBorder(borderRadius: AppShapes.extraLarge, borderSide: BorderSide.none);
    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(
              child: SelectionArea(
                // 下を基準にして、新しい発言が見える位置を保つ
                child: ListView.separated(
                  reverse: true,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (_, i) => entries[entries.length - 1 - i],
                ),
              ),
            ),
            if (widget.approval case final approval?) ...[approval, const SizedBox(height: 12)],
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
                    style: theme.textTheme.bodyMedium,
                    // 画面を押したときのフォーカスは ChatLayout が戻す
                    onTapOutside: (_) {},
                    decoration: InputDecoration(
                      hintText: chat.items.isEmpty ? 'キーの変更を頼む' : '続けて頼む・言い直す',
                      filled: true,
                      fillColor: scheme.surfaceContainerHigh,
                      border: fieldBorder,
                      enabledBorder: fieldBorder,
                      focusedBorder: fieldBorder,
                      constraints: const BoxConstraints(minHeight: 56),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ListenableBuilder(
                  listenable: _input,
                  builder: (context, _) => _SendButton(
                    running: chat.busy,
                    onPressed: chat.busy
                        ? _controller.stop
                        : _input.text.trim().isEmpty
                        ? null
                        : _send,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 送信と［止める］を兼ねる 1 つのボタン。応答中は cookie から角丸の四角へばねで形が変わる。
class _SendButton extends StatelessWidget {
  const _SendButton({required this.running, required this.onPressed});

  final bool running;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ai = AgentColors.of(Theme.of(context).brightness);
    final enabled = onPressed != null;
    final fg = enabled ? ai.onAccent : ai.onContainer.withValues(alpha: 0.5);
    final spring = SpringMotion.fastSpatial;
    final duration = MediaQuery.disableAnimationsOf(context) ? Duration.zero : spring.duration;
    final label = running ? '止める' : '送信';
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        enabled: enabled,
        child: SizedBox.square(
          dimension: 56,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: running ? 1.0 : 0.0),
            duration: duration,
            curve: spring.curve,
            builder: (context, t, child) {
              final shape = ShapeBorder.lerp(
                MaterialShapeBorder(shape: MaterialShapes.cookie9Sided),
                MaterialShapeBorder(shape: MaterialShapes.square),
                t,
              )!;
              return Material(
                color: enabled ? ai.accent : ai.container,
                shape: shape,
                clipBehavior: Clip.antiAlias,
                animationDuration: Duration.zero,
                child: InkWell(onTap: onPressed, child: child),
              );
            },
            child: AnimatedSwitcher(
              duration: duration,
              transitionBuilder: (child, anim) => ScaleTransition(scale: anim, child: child),
              child: Icon(running ? Icons.stop_rounded : Icons.arrow_upward_rounded, key: ValueKey(running), color: fg),
            ),
          ),
        ),
      ),
    );
  }
}

/// 返事を待っている間の一行。考えている中身が届いていれば、押して開ける。
class _ThinkingRow extends StatefulWidget {
  const _ThinkingRow({super.key, required this.since, required this.thinking, this.status});
  final DateTime since;
  final String thinking;
  final String? status;

  @override
  State<_ThinkingRow> createState() => _ThinkingRowState();
}

class _ThinkingRowState extends State<_ThinkingRow> {
  late final Timer _tick;
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final canExpand = widget.thinking.isNotEmpty;
    final seconds = DateTime.now().difference(widget.since).inSeconds;
    return Material(
      color: scheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(borderRadius: AppShapes.large),
      child: InkWell(
        borderRadius: AppShapes.large,
        onTap: canExpand ? () => setState(() => _expanded = !_expanded) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  LoadingIndicator(
                    color: AgentColors.of(scheme.brightness).accent,
                    constraints: const BoxConstraints.tightFor(width: 22, height: 22),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(widget.status ?? '考えています… $seconds 秒', style: muted)),
                  if (canExpand) ...[
                    Text(_expanded ? 'たたむ' : '思考を表示', style: muted),
                    Icon(
                      _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ],
              ),
              if (_expanded && canExpand) ...[const SizedBox(height: 8), Text(widget.thinking, style: muted)],
            ],
          ),
        ),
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
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(24),
            topRight: Radius.circular(24),
            bottomLeft: Radius.circular(24),
            bottomRight: Radius.circular(6),
          ),
        ),
        child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.6)),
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
      color: scheme.surfaceContainerHigh,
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
