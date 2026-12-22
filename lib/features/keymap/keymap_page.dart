import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../app/agent_scope.dart';
import '../../app/motion.dart';
import '../../app/theme.dart';
import '../../core/ipc/messages.dart';
import '../../core/keyboard/keycodes.dart';
import '../../data/keyboard_repository.dart';
import '../agent/agent_controller.dart';
import '../home/connection_status.dart';
import 'draft_dialogs.dart';
import 'keycode_picker.dart';
import 'keymap_controller.dart';
import 'keymap_draft.dart';
import 'keymap_history.dart';
import 'widgets/history_panel.dart';
import 'widgets/keyboard_view.dart';

/// ③ キーマップ画面: レイヤーごとの配列図、キーを選んでキーコードを選ぶと下書きに入り、［適用］でまとめて書き込む。
///
/// ショートカット（上位仕様 7.3.2）: `Ctrl+S` 適用 / `Esc` 下書きの破棄（確認なし。トーストの［元に戻す］で戻せる）/
/// `Ctrl+Z` 戻す / `Ctrl+Shift+Z`・`Ctrl+Y` やり直す。戻す・やり直すは下書きの中を辿り、尽きたら適用済みの履歴へ続く
/// （履歴の時点を下書きとして開くだけで、書き込みは［適用］まで起きない）。
///
/// 右側に履歴パネル（畳んで置く）。
class KeymapPage extends StatelessWidget {
  const KeymapPage({super.key});

  @override
  Widget build(BuildContext context) => const ConnectionGate(child: _KeymapBody());
}

class _KeymapBody extends ConsumerStatefulWidget {
  const _KeymapBody();

  @override
  ConsumerState<_KeymapBody> createState() => _KeymapBodyState();
}

class _KeymapBodyState extends ConsumerState<_KeymapBody> {
  /// ショートカットを受けるためのフォーカス。キーやキーコードを選んだら取り戻す。
  final _focus = FocusNode(debugLabel: 'keymap');
  bool _askingConflict = false;

  @override
  void initState() {
    super.initState();
    // 他の画面にいる間に競合ができていたら、戻ったときに聞く（listen は変化したときしか呼ばれない）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final st = ref.read(keymapControllerProvider);
      if (st.conflicts.isNotEmpty && st.data != null) _askConflicts(st.conflicts, st.data!.keycodeVersion);
    });
  }

  /// 履歴パネルを開いているか（既定は畳む）。
  bool _historyOpen = false;

  /// 履歴パネルでホバー中の項目と、その変わったキー（最初は一覧の先頭 8 件、読めたら全部）。
  HistorySummary? _hover;
  List<KeyDiff>? _hoverDiff;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _apply() async {
    final messenger = ScaffoldMessenger.of(context);
    final iconColor = Theme.of(context).colorScheme.inversePrimary;
    final outcome = await ref.read(keymapControllerProvider.notifier).apply();
    showApplyOutcome(messenger, outcome, iconColor);
  }

  /// 下書きを確認なしで破棄し、［元に戻す］付きのトーストで知らせる。
  void _discard() {
    final st = ref.read(keymapControllerProvider);
    final draft = st.draft;
    if (draft == null || draft.isEmpty || st.applying) return;
    final ctrl = ref.read(keymapControllerProvider.notifier);
    final snapshot = ctrl.snapshotDraft();
    ctrl.discard();
    if (snapshot != null) {
      showDraftUndoToast(
        ScaffoldMessenger.of(context),
        ProviderScope.containerOf(context),
        '${draft.count} キーの下書きを破棄しました',
        snapshot,
      );
    }
    _focus.requestFocus();
  }

  /// 履歴の時点を下書きとして開く。手で変えた下書きを置き換えたときだけ、［元に戻す］付きのトーストを出す。
  Future<void> _openHistory(int pos) async {
    final ctrl = ref.read(keymapControllerProvider.notifier);
    final draft = ref.read(keymapControllerProvider).draft;
    final replaced = draft != null && draft.isNotEmpty && !draft.isPureJump;
    final snapshot = replaced ? ctrl.snapshotDraft() : null;
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context);
    final ok = await ctrl.openHistory(pos);
    if (ok && snapshot != null) {
      showDraftUndoToast(messenger, container, '手で変えた ${draft!.count} キーの下書きを置き換えました', snapshot);
    }
    if (mounted) _focus.requestFocus();
  }

  Future<void> _onHover(HistorySummary? entry) async {
    setState(() {
      _hover = entry;
      _hoverDiff = entry?.changes;
    });
    if (entry == null || entry.changedCount <= entry.changes.length) return;
    final full = await ref.read(keymapControllerProvider.notifier).entryDiff(entry.id);
    if (!mounted || _hover?.id != entry.id || full == null) return;
    setState(() => _hoverDiff = full);
  }

  Future<void> _askConflicts(List<DraftConflict> conflicts, int keycodeVersion) async {
    if (_askingConflict || conflicts.isEmpty) return;
    _askingConflict = true;
    try {
      // AI・CLI の書き込みは keymap.changed が先に届き、history.changed（出どころの印）が少し後に届く。印を待ってから文言を決める
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!mounted) return;
      final agent = ref.read(agentControllerProvider);
      final keep = await askConflictChoice(
        context,
        conflicts,
        KeycodeTable(keycodeVersion),
        source: agent.recent || agent.banner != null
            ? ConflictSource.agent
            : agent.cliRecent
            ? ConflictSource.cli
            : ConflictSource.other,
      );
      ref.read(keymapControllerProvider.notifier).resolveConflicts(keepDraft: keep);
    } finally {
      _askingConflict = false;
    }
    // 答えている間に増えた分も聞く
    if (!mounted) return;
    final st = ref.read(keymapControllerProvider);
    if (st.conflicts.isNotEmpty && st.data != null) {
      await _askConflicts(st.conflicts, st.data!.keycodeVersion);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    final ctrlKey = hw.isControlPressed || hw.isMetaPressed;
    final key = event.logicalKey;
    // 文字入力中（キーコードの検索欄）は、Ctrl+S 以外は入力欄に任せる
    final inText = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;
    final ctrl = ref.read(keymapControllerProvider.notifier);

    if (ctrlKey && key == LogicalKeyboardKey.keyS) {
      if (event is KeyDownEvent) _apply();
      return KeyEventResult.handled;
    }
    if (inText) return KeyEventResult.ignored;
    if (ctrlKey && key == LogicalKeyboardKey.keyZ) {
      hw.isShiftPressed ? ctrl.redo() : ctrl.undo();
      return KeyEventResult.handled;
    }
    if (ctrlKey && key == LogicalKeyboardKey.keyY) {
      ctrl.redo();
      return KeyEventResult.handled;
    }
    if (!ctrlKey && key == LogicalKeyboardKey.escape && event is KeyDownEvent) {
      final draft = ref.read(keymapControllerProvider).draft;
      if (draft == null || draft.isEmpty) return KeyEventResult.ignored;
      _discard();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(keymapControllerProvider.select((s) => s.conflicts), (_, conflicts) {
      final data = ref.read(keymapControllerProvider).data;
      if (conflicts.isNotEmpty && data != null) _askConflicts(conflicts, data.keycodeVersion);
    });
    ref.listen(keymapControllerProvider.select((s) => s.notice), (prev, notice) {
      if (notice == null || notice.seq == prev?.seq) return;
      final iconColor = Theme.of(context).colorScheme.inversePrimary;
      showApplyOutcome(ScaffoldMessenger.of(context), ApplyOutcome(ok: false, message: notice.message), iconColor);
    });
    final st = ref.watch(keymapControllerProvider);
    final ctrl = ref.read(keymapControllerProvider.notifier);
    final kb = ref.watch(keyboardStatusProvider)?.keyboard;
    final draft = st.draft;
    final data = draft?.base;

    if (draft == null || data == null) {
      if (st.error != null) {
        return StatusMessage(
          icon: Icons.error_outline_rounded,
          title: 'キーマップを読めませんでした',
          message: st.error,
          action: FilledButton.tonalIcon(
            onPressed: ctrl.load,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('読み直す'),
          ),
        );
      }
      return const StatusMessage(icon: Icons.download_rounded, title: 'キーマップを読み込んでいます…', loading: true);
    }

    final table = KeycodeTable(data.keycodeVersion);
    final agent = ref.watch(agentControllerProvider);
    // ホバー中の履歴の項目を配列図に重ねる。表示中のレイヤーに無ければ、変わったキーのあるレイヤーを見せる
    final hoverDiff = _hoverDiff ?? const <KeyDiff>[];
    final shownLayer = hoverDiff.isEmpty || hoverDiff.any((d) => d.layer == st.layer)
        ? st.layer
        : hoverDiff.first.layer;
    final preview = hoverDiff.isEmpty
        ? null
        : {
            for (final d in hoverDiff)
              if (d.layer == shownLayer) (row: d.row, col: d.col): d,
          };
    final main = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(
          keyboard: kb,
          data: data,
          state: st,
          onReload: ctrl.load,
          historyOpen: _historyOpen,
          onToggleHistory: () => setState(() {
            _historyOpen = !_historyOpen;
            if (!_historyOpen) {
              _hover = null;
              _hoverDiff = null;
            }
          }),
        ),
        const SizedBox(height: 12),
        // 適用バーはレイヤー切り替えの右に置く（縦の余白を使わない）
        Row(
          children: [
            Expanded(
              child: _LayerSelector(layers: data.layers, selected: st.layer, onSelected: ctrl.selectLayer),
            ),
            const SizedBox(width: 12),
            _ApplyBar(
              state: st,
              table: table,
              onApply: _apply,
              onDiscard: _discard,
              onUndo: ctrl.undo,
              onRedo: ctrl.redo,
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          flex: 5,
          // AI が触った直後・承認待ちの間は、配列図の枠を AGENT の状態にする
          child: AgentScope(
            active: agent.active,
            padding: const EdgeInsets.all(6),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: KeyboardView(
                  draft: draft,
                  layer: shownLayer,
                  selected: shownLayer == st.layer ? st.selected : null,
                  enabled: !st.applying,
                  preview: preview,
                  agentKeys: {
                    for (final t in agent.touched)
                      if (t.$1 == shownLayer) (row: t.$2, col: t.$3),
                  },
                  onSelect: (p) {
                    ctrl.select(st.selected == p ? null : p);
                    _focus.requestFocus();
                  },
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          flex: 4,
          child: AnimatedSwitcher(
            duration: SpringMotion.defaultSpatial.duration,
            switchInCurve: SpringMotion.defaultSpatial.curve,
            transitionBuilder: (child, anim) => FadeTransition(
              opacity: anim,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 0.06), end: Offset.zero).animate(anim),
                child: child,
              ),
            ),
            child: st.selected == null
                ? const _SelectHint(key: ValueKey('hint'))
                : _EditorPanel(
                    key: const ValueKey('editor'),
                    state: st,
                    table: table,
                    onPicked: () => _focus.requestFocus(),
                  ),
          ),
        ),
      ],
    );

    final spatial = SpringMotion.defaultSpatial;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 16, 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: main),
            // 履歴パネル（畳んで置く）。開くと右から幅が伸びる
            AnimatedSize(
              duration: spatial.duration,
              curve: spatial.curve,
              alignment: Alignment.centerLeft,
              child: _historyOpen
                  ? Padding(
                      padding: const EdgeInsets.only(left: 12, top: 8),
                      child: SizedBox(
                        width: 320,
                        child: HistoryPanel(
                          timeline: st.history,
                          supported: st.historySupported,
                          table: table,
                          openedAt: draft.historyCursor,
                          enabled: st.editable && !st.historyBusy,
                          onOpen: _openHistory,
                          onHover: _onHover,
                          onClose: () => setState(() {
                            _historyOpen = false;
                            _hover = null;
                            _hoverDiff = null;
                          }),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}

/// 適用バー: 「未適用 n キー」［破棄］［適用］と、下書きの戻す / やり直す。
class _ApplyBar extends StatelessWidget {
  const _ApplyBar({
    required this.state,
    required this.table,
    required this.onApply,
    required this.onDiscard,
    required this.onUndo,
    required this.onRedo,
  });

  final KeymapViewState state;
  final KeycodeTable table;
  final VoidCallback onApply;
  final VoidCallback onDiscard;
  final VoidCallback onUndo;
  final VoidCallback onRedo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final draft = state.draft!;
    final editable = state.editable;
    final n = draft.count;
    final (icon, message) = state.applying
        ? (Icons.upload_rounded, '$n キーを書き込んでいます…')
        : state.vialMode
        ? (Icons.lock_rounded, 'Vialモード中は読み取り専用です')
        : draft.isHistoryJump
        ? (Icons.history_rounded, n == 0 ? '履歴の時点（今と同じ）' : '履歴の時点・未適用 $n キー')
        : n == 0
        ? (Icons.check_rounded, '未適用の変更はありません')
        : (Icons.edit_note_rounded, '未適用 $n キー');
    // 下書きの Undo / Redo が尽きたら、適用済みの履歴へ続く。ツールチップに戻す先を出す
    final undoEntry = state.historyUndoEntry, redoEntry = state.historyRedoEntry;
    final canUndo = editable && !state.historyBusy && (draft.canUndo || undoEntry != null);
    final canRedo = editable && !state.historyBusy && (draft.canRedo || redoEntry != null);
    final undoTip = !draft.canUndo && undoEntry != null
        ? '戻す: ${describeHistory(undoEntry, table, reverse: true)}'
        : '戻す（Ctrl+Z）';
    final redoTip = !draft.canRedo && redoEntry != null
        ? 'やり直す: ${describeHistory(redoEntry, table)}'
        : 'やり直す（Ctrl+Shift+Z）';

    final effects = SpringMotion.defaultEffects;
    final fg = n > 0 ? scheme.onSecondaryContainer : scheme.onSurfaceVariant;
    final busy = state.applying || state.historyBusy;
    return AnimatedContainer(
      duration: effects.duration,
      curve: effects.curve,
      height: 48,
      padding: const EdgeInsets.only(left: 16, right: 4),
      decoration: ShapeDecoration(
        color: n > 0 ? scheme.secondaryContainer : scheme.surfaceContainerHighest,
        shape: const StadiumBorder(),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
          else
            Icon(icon, size: 20, color: fg),
          const SizedBox(width: 8),
          Text(message, style: text.titleSmall?.copyWith(color: fg)),
          const SizedBox(width: 4),
          IconButton(tooltip: undoTip, onPressed: canUndo ? onUndo : null, icon: const Icon(Icons.undo_rounded)),
          IconButton(tooltip: redoTip, onPressed: canRedo ? onRedo : null, icon: const Icon(Icons.redo_rounded)),
          TextButton(onPressed: !state.applying && n > 0 ? onDiscard : null, child: const Text('破棄')),
          const SizedBox(width: 4),
          Tooltip(
            message: 'Ctrl+S',
            child: FilledButton.icon(
              onPressed: editable && n > 0 ? onApply : null,
              icon: const Icon(Icons.save_rounded),
              label: const Text('適用'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.keyboard,
    required this.data,
    required this.state,
    required this.onReload,
    required this.historyOpen,
    required this.onToggleHistory,
  });

  final KeyboardInfo? keyboard;
  final KeymapData data;
  final KeymapViewState state;
  final VoidCallback onReload;
  final bool historyOpen;
  final VoidCallback onToggleHistory;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final kb = keyboard;
    String hex(int v) => v.toRadixString(16).toUpperCase().padLeft(4, '0');
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(kb?.name ?? 'キーボード', style: text.headlineSmall),
              const SizedBox(height: 4),
              Text(
                [
                  if (kb != null) 'VID ${hex(kb.vendorId)}・PID ${hex(kb.productId)}',
                  if (kb != null) 'Vial ${kb.vialProtocol}・VIA ${kb.viaProtocol}',
                  'キーコード v${data.keycodeVersion}',
                  '${data.layers} レイヤー・${data.rows}×${data.cols}',
                ].join('   '),
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (state.loading || state.applying)
          const Padding(
            padding: EdgeInsets.only(right: 8),
            child: LoadingIndicator(constraints: BoxConstraints.tightFor(width: 40, height: 40)),
          ),
        IconButton.filledTonal(
          tooltip: 'キーボードから読み直す',
          onPressed: state.loading || state.applying ? null : onReload,
          icon: const Icon(Icons.refresh_rounded),
        ),
        const SizedBox(width: 4),
        IconButton.filledTonal(
          tooltip: historyOpen ? '履歴パネルを閉じる' : '履歴パネルを開く',
          isSelected: historyOpen,
          onPressed: onToggleHistory,
          icon: const Icon(Icons.history_rounded),
        ),
      ],
    );
  }
}

/// レイヤーの切り替え（M3E の connected button group 風）。
class _LayerSelector extends StatelessWidget {
  const _LayerSelector({required this.layers, required this.selected, required this.onSelected});

  final int layers;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final spatial = SpringMotion.fastSpatial;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < layers; i++)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => onSelected(i),
                  borderRadius: AppShapes.extraLarge,
                  child: AnimatedContainer(
                    duration: spatial.duration,
                    curve: spatial.curve,
                    height: 48,
                    padding: EdgeInsets.symmetric(horizontal: i == selected ? 24 : 18),
                    decoration: BoxDecoration(
                      color: i == selected ? scheme.primary : scheme.surfaceContainerHighest,
                      // 選ばれたものは丸く、それ以外は内側の角を小さく（connected group の形）
                      borderRadius: i == selected
                          ? AppShapes.extraLarge
                          : BorderRadius.horizontal(
                              left: Radius.circular(i == 0 ? 24 : 8),
                              right: Radius.circular(i == layers - 1 ? 24 : 8),
                            ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      'レイヤー $i',
                      style: TextStyle(
                        color: i == selected ? scheme.onPrimary : scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SelectHint extends StatelessWidget {
  const _SelectHint({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.surfaceContainerLow,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.touch_app_rounded, size: 40, color: scheme.primary),
            const SizedBox(height: 12),
            Text('変えたいキーを選んでください', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text('選んだキーコードは下書きに入ります。［適用］（Ctrl+S）でまとめてキーボードに書き込みます', style: TextStyle(color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

class _EditorPanel extends ConsumerWidget {
  const _EditorPanel({super.key, required this.state, required this.table, required this.onPicked});

  final KeymapViewState state;
  final KeycodeTable table;

  /// キーコードを選んだ後（フォーカスをショートカット用に戻す）。
  final VoidCallback onPicked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final sel = state.selected!;
    final current = state.selectedKeycode!;
    final base = state.selectedBaseKeycode!;
    final label = table.describe(current);
    final data = state.data!;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 200,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('選択中のキー', style: text.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 12),
                  _MorphingKeyPreview(key: ValueKey((state.layer, sel, current)), label: label),
                  const SizedBox(height: 12),
                  Text('レイヤー ${state.layer}・(${sel.row}, ${sel.col})', style: text.titleSmall),
                  const SizedBox(height: 4),
                  SelectableText(
                    '${table.qmkName(current)}  ${formatKeycode(current)}',
                    style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  if (current != base) ...[
                    const SizedBox(height: 8),
                    Text(
                      '未適用（実機は ${table.qmkName(base)}）',
                      style: text.bodySmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700),
                    ),
                  ],
                  if (!label.known) ...[
                    const SizedBox(height: 8),
                    Text(
                      'このアプリが解釈できないキーコードです。選び直さない限りそのまま残します。',
                      style: text.bodySmall?.copyWith(color: scheme.tertiary),
                    ),
                  ],
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () => ref.read(keymapControllerProvider.notifier).select(null),
                    icon: const Icon(Icons.close_rounded),
                    label: const Text('選択をやめる'),
                  ),
                ],
              ),
            ),
            const VerticalDivider(width: 32),
            Expanded(
              child: KeycodePicker(
                table: table,
                layers: data.layers,
                current: current,
                enabled: state.editable,
                onPick: (entry) {
                  ref.read(keymapControllerProvider.notifier).edit(entry.code);
                  onPicked();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 選択中のキーの見本。選び直すたびに四角から M3E の形（cookie）へばねで形が変わる。
class _MorphingKeyPreview extends StatelessWidget {
  const _MorphingKeyPreview({super.key, required this.label});

  final KeycodeLabel label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final spatial = SpringMotion.defaultSpatial;
    final from = MaterialShapeBorder(shape: MaterialShapes.square);
    final to = MaterialShapeBorder(shape: MaterialShapes.cookie9Sided);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: spatial.duration,
      curve: spatial.curve,
      builder: (context, t, child) => Container(
        width: 88,
        height: 88,
        decoration: ShapeDecoration(color: scheme.primary, shape: ShapeBorder.lerp(from, to, t)!),
        padding: const EdgeInsets.all(18),
        child: child,
      ),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label.text.isEmpty ? '∅' : label.text,
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onPrimary, fontWeight: FontWeight.w700, height: 1.15),
          ),
        ),
      ),
    );
  }
}
