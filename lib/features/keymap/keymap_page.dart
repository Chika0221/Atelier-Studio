import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../app/agent_scope.dart';
import '../../app/motion.dart';
import '../../core/ipc/messages.dart';
import '../../core/keyboard/keycodes.dart';
import '../../data/keyboard_repository.dart';
import '../agent/agent_controller.dart';
import '../agent/chat/chat_controller.dart';
import '../agent/chat/proposal.dart';
import '../home/connection_status.dart';
import 'draft_dialogs.dart';
import 'keycode_picker.dart';
import 'keymap_actions.dart';
import 'keymap_controller.dart';
import 'keymap_draft.dart';
import 'keymap_panel.dart';
import 'widgets/history_panel.dart';
import 'widgets/inner_corner.dart';
import 'widgets/keyboard_view.dart';
import 'widgets/layer_apply_row.dart';

/// 下の部分（キーコードの一覧）の高さ。[available] は画面の下の余白を除いた高さ。
/// 会話の提案の面（`ChatLayout`）も同じ高さに広げる。
double keymapBottomHeight(double available) => (available * 0.36).clamp(230.0, 320.0);

/// ③ キーマップ画面: レイヤーごとの配列図、キーを選んでキーコードを選ぶと下書きに入り、［適用］でまとめて書き込む。
///
/// ショートカット（上位仕様 7.3.2）: `Ctrl+S` 適用 / `Esc` 下書きの破棄（確認なし。トーストの［元に戻す］で戻せる）/
/// `Ctrl+Z` 戻す / `Ctrl+Shift+Z`・`Ctrl+Y` やり直す。戻す・やり直すは下書きの中を辿り、尽きたら適用済みの履歴へ続く
/// （履歴の時点を下書きとして開くだけで、書き込みは［適用］まで起きない）。
///
/// 右側に履歴パネル（畳んで置く）。
class KeymapPage extends ConsumerWidget {
  const KeymapPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ConnectionGate(showInVialMode: ref.watch(keymapShownProvider), child: const _KeymapBody());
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
      _showProposalLayer(ref.read(keymapProposalProvider));
    });
  }

  /// 提案が届いたら、変わるキーのあるレイヤーを見せる（キーを選んでいる間は動かさない）。
  void _showProposalLayer(Pending? proposal) {
    if (proposal == null || !ref.read(chatPanelOpenProvider)) return;
    final st = ref.read(keymapControllerProvider);
    if (st.selected != null || proposal.changes.any((c) => c.layer == st.layer)) return;
    ref.read(keymapControllerProvider.notifier).selectLayer(proposal.changes.first.layer);
  }

  /// 最後に繋がっていたキーボード（Vialモード中の見出しに使う）。
  KeyboardInfo? _lastKeyboard;

  /// 最後にキーを選んでいたときの状態（閉じていく間の見た目に使う）。
  KeymapViewState? _lastEditor;

  /// 履歴パネルでホバー中の項目と、その変わったキー（最初は一覧の先頭 8 件、読めたら全部）。
  HistorySummary? _hover;
  List<KeyDiff>? _hoverDiff;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _apply() => applyKeymapDraft(context, ref);

  void _discard() {
    if (discardKeymapDraft(context, ref)) _focus.requestFocus();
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
    ref.listen(keymapProposalProvider, (_, p) => _showProposalLayer(p));
    ref.listen(chatPanelOpenProvider, (_, open) {
      // 開いた直後は provider が更新済みなので、そのまま合わせる
      if (open) _showProposalLayer(ref.read(keymapProposalProvider));
    });
    final st = ref.watch(keymapControllerProvider);
    final ctrl = ref.read(keymapControllerProvider.notifier);
    final kb = ref.watch(keyboardStatusProvider)?.keyboard ?? _lastKeyboard;
    _lastKeyboard = kb;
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
    // チャットを開いている間は、右の部分の代わりにチャットのパネルが並ぶ（提案の面も出る）
    final chatOpen = ref.watch(chatPanelOpenProvider);
    final proposal = chatOpen ? ref.watch(keymapProposalProvider) : null;
    // 提案の一覧で押して見ている変更
    final focused = ref.watch(proposalFocusProvider);

    // 右の縦長部分の開閉とタブ（メニューの［履歴パネル］と共有する）
    final panel = ref.watch(keymapPanelProvider);
    final panelCtrl = ref.read(keymapPanelProvider.notifier);
    final hasSel = st.selected != null;
    if (hasSel) {
      _lastEditor = st;
    } else if (proposal != null) {
      // 提案の面が閉じるときに、前のキーコードの一覧が一瞬見えないようにする
      _lastEditor = null;
    }
    final rightOpen = !chatOpen && (hasSel || panel.historyOpen);
    final tab = hasSel ? panel.tab : KeymapRightTab.history;
    final historyVisible = panel.historyVisible(hasSelection: hasSel, chatOpen: chatOpen);
    if (!historyVisible && _hover != null) {
      _hover = null;
      _hoverDiff = null;
    }
    // 閉じていく間は、直前に見せていた中身のまま縮める
    final shownTab = rightOpen ? tab : (_lastEditor != null ? KeymapRightTab.detail : KeymapRightTab.history);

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

    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(
          keyboard: kb,
          data: data,
          state: st,
          proposedKeys: proposal?.changedCount,
          menu: LayerMenuButton(onDone: _focus.requestFocus),
        ),
        const SizedBox(height: 12),
        // 適用バーはレイヤー切り替えの右に置く（縦の余白を使わない）。狭いときは段階的に詰める
        LayerApplyRow(
          layers: data.layers,
          selected: st.layer,
          onSelectLayer: ctrl.selectLayer,
          state: st,
          table: table,
          onApply: _apply,
          onDiscard: _discard,
          onUndo: ctrl.undo,
          onRedo: ctrl.redo,
        ),
        const SizedBox(height: 12),
        Expanded(
          // AI が触った直後・承認待ちの間は、配列図の枠を AGENT の状態にする
          // チャットを開いている間は、提案の印がその役を持つ
          child: AgentScope(
            active: agent.active && !chatOpen,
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
                  proposal: {
                    for (final c in proposal?.changes ?? const <KeyDiff>[])
                      if (c.layer == shownLayer) (row: c.row, col: c.col): c,
                  },
                  focusedProposal: focused != null && focused.id == proposal?.id && focused.layer == shownLayer
                      ? (row: focused.row, col: focused.col)
                      : null,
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
      ],
    );

    final spatial = SpringMotion.defaultSpatial;
    final editorState = _lastEditor;

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 16, 16),
        child: LayoutBuilder(
          builder: (context, box) {
            final rightFull = box.maxWidth < 1000 ? 280.0 : 320.0;
            final bottomFull = keymapBottomHeight(box.maxHeight);
            // 右の縦長部分と下の部分が開く度合い（0〜1。ばねで伸び縮みする）
            return SpringValue(
              target: rightOpen ? 1.0 : 0.0,
              motion: spatial,
              builder: (context, tr0) => SpringValue(
                target: hasSel || proposal != null ? 1.0 : 0.0,
                motion: spatial,
                builder: (context, tb0) {
                  final tr = tr0.clamp(0.0, 1.2), tb = tb0.clamp(0.0, 1.2);
                  final r = rightFull * tr, b = bottomFull * tb;
                  final gapR = 12 * tr.clamp(0.0, 1.0), gapB = 12 * tb.clamp(0.0, 1.0);
                  // L 字の角（右の左下）は直角にし、内側の角は丸く埋めて、右と下を 1 枚の面に見せる
                  final innerCorner = (32 * (1 - tb.clamp(0.0, 1.0))).clamp(0.0, 32.0);
                  final surface = Theme.of(context).colorScheme.surfaceContainerLow;
                  // 内側の丸みは、右と下の両方が開いている分だけ大きくする
                  final fillet = 32 * math.min(tr, tb).clamp(0.0, 1.0);
                  return Stack(
                    children: [
                      Positioned(left: 0, top: 0, right: r + gapR, bottom: b + gapB, child: left),
                      if (tb > 0.01 && editorState != null)
                        Positioned(
                          left: 0,
                          bottom: 0,
                          // 右の面の下に少し潜らせて、継ぎ目の隙間を出さない
                          right: tr > 0.01 ? math.max(0, r - 1) : 0,
                          height: b,
                          // 提案の面が被さっている間は、下の一覧にフォーカスを渡さない
                          child: ExcludeFocus(
                            excluding: proposal != null,
                            child: ExcludeSemantics(
                              excluding: proposal != null,
                              child: Card(
                                key: const ValueKey('keymap-bottom'),
                                color: surface,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.horizontal(
                                    left: const Radius.circular(32),
                                    // 右の部分が無いときは、右の角も丸める
                                    right: Radius.circular(32 * (1 - tr.clamp(0.0, 1.0))),
                                  ),
                                ),
                                child: OverflowBox(
                                  alignment: Alignment.topCenter,
                                  minHeight: bottomFull,
                                  maxHeight: bottomFull,
                                  child: Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: KeycodePicker(
                                      table: table,
                                      layers: data.layers,
                                      current: editorState.selectedKeycode,
                                      enabled: editorState.editable,
                                      onPick: (entry) {
                                        ctrl.edit(entry.code);
                                        _focus.requestFocus();
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (tr > 0.01)
                        Positioned(
                          top: 0,
                          right: 0,
                          bottom: 0,
                          width: r,
                          child: Card(
                            key: const ValueKey('keymap-right'),
                            color: surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.only(
                                topLeft: const Radius.circular(32),
                                topRight: const Radius.circular(32),
                                bottomRight: const Radius.circular(32),
                                bottomLeft: Radius.circular(innerCorner),
                              ),
                            ),
                            child: OverflowBox(
                              alignment: Alignment.centerLeft,
                              minWidth: rightFull,
                              maxWidth: rightFull,
                              child: _RightPanel(
                                tab: shownTab,
                                canShowDetail: editorState != null,
                                onTab: panelCtrl.selectTab,
                                detail: editorState == null
                                    ? const SizedBox.shrink()
                                    : _KeyDetail(state: editorState, table: table, onClear: () => ctrl.select(null)),
                                history: HistoryPanel(
                                  embedded: true,
                                  timeline: st.history,
                                  supported: st.historySupported,
                                  table: table,
                                  openedAt: draft.historyCursor,
                                  enabled: st.editable && !st.historyBusy,
                                  onOpen: _openHistory,
                                  onHover: _onHover,
                                  onClose: panelCtrl.toggleHistory,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (tr > 0.01 && tb > 0.01 && editorState != null)
                        Positioned(
                          right: r - 1,
                          bottom: b - 1,
                          width: fillet + 1,
                          height: fillet + 1,
                          child: IgnorePointer(
                            child: CustomPaint(
                              key: const ValueKey('keymap-inner-corner'),
                              painter: InnerCornerPainter(radius: fillet, color: surface),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.keyboard,
    required this.data,
    required this.state,
    required this.menu,
    this.proposedKeys,
  });

  final KeyboardInfo? keyboard;
  final KeymapData data;
  final KeymapViewState state;

  /// AI が提案している変更のキー数。提案が無ければ `null`。
  final int? proposedKeys;

  /// レイヤーの操作（タブのすぐ上の右端）。
  final Widget menu;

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
              Text(kb?.name ?? 'キーボード', maxLines: 1, overflow: TextOverflow.ellipsis, style: text.headlineSmall),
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
        if (proposedKeys case final count?)
          Flexible(
            child: Container(
              margin: const EdgeInsets.only(left: 8, right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: ShapeDecoration(
                color: scheme.surfaceContainerLow,
                shape: StadiumBorder(side: BorderSide(color: AgentColors.of(scheme.brightness).accent)),
              ),
              child: Text(
                'AI の提案・$count キー（まだ書き込んでいません）',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.labelMedium,
              ),
            ),
          ),
        if (state.loading || state.applying)
          const Padding(
            padding: EdgeInsets.only(right: 8),
            child: LoadingIndicator(constraints: BoxConstraints.tightFor(width: 40, height: 40)),
          ),
        menu,
      ],
    );
  }
}

/// 右の縦長部分: 「キーの詳細」と「履歴」をタブで共用する。
class _RightPanel extends StatelessWidget {
  const _RightPanel({
    required this.tab,
    required this.canShowDetail,
    required this.onTab,
    required this.detail,
    required this.history,
  });

  final KeymapRightTab tab;
  final bool canShowDetail;
  final ValueChanged<KeymapRightTab> onTab;
  final Widget detail;
  final Widget history;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: SegmentedButton<KeymapRightTab>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: KeymapRightTab.detail,
                enabled: canShowDetail,
                icon: const Icon(Icons.keyboard_rounded),
                label: const Text('キーの詳細'),
              ),
              const ButtonSegment(value: KeymapRightTab.history, icon: Icon(Icons.history_rounded), label: Text('履歴')),
            ],
            selected: {tab},
            onSelectionChanged: (s) => onTab(s.first),
          ),
        ),
        Expanded(child: tab == KeymapRightTab.detail ? detail : history),
      ],
    );
  }
}

/// 選択中のキーの詳細（右の縦長部分の「キーの詳細」タブ）。
class _KeyDetail extends StatelessWidget {
  const _KeyDetail({required this.state, required this.table, required this.onClear});

  final KeymapViewState state;
  final KeycodeTable table;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final sel = state.selected!;
    final current = state.selectedKeycode!;
    final base = state.selectedBaseKeycode!;
    final label = table.describe(current);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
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
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: TextButton.icon(
            onPressed: onClear,
            icon: const Icon(Icons.close_rounded),
            label: const Text('選択をやめる'),
          ),
        ),
      ],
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
      duration: spatial.durationOf(context),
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
