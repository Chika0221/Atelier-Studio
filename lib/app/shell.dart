import 'dart:ui' show AppExitResponse;

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../core/ipc/messages.dart';
import '../data/daemon_connection.dart';
import '../data/keyboard_repository.dart';
import '../features/agent/agent_controller.dart';
import '../features/agent/approval_dialog.dart';
import '../features/agent/audit_page.dart';
import '../features/agent/chat/chat_controller.dart';
import '../features/agent/chat/chat_layout.dart';
import '../features/agent/trial_bar.dart';
import '../features/agent/widgets/agent_widgets.dart';
import '../features/audio/audio_page.dart';
import '../features/home/vial_mode.dart';
import '../features/keymap/draft_dialogs.dart';
import '../features/keymap/keymap_controller.dart';
import '../features/keymap/keymap_page.dart';
import '../features/macros/macros_page.dart';
import '../features/settings/diagnostics/diagnostics_page.dart';
import '../shared/widgets/window_title_bar.dart';
import 'agent_scope.dart';
import 'app_menu_bar.dart';
import 'motion.dart';
import 'studio_app.dart';
import 'window_title.dart';

/// サイドバー（NavigationRail）＋コンテンツ領域の外枠。
class Shell extends ConsumerStatefulWidget {
  const Shell({super.key, this.showTitleBar = true});

  /// テストではネイティブのウィンドウが無いので外す。
  final bool showTitleBar;

  @override
  ConsumerState<Shell> createState() => _ShellState();
}

class _ShellState extends ConsumerState<Shell> {
  int _index = 0;

  static const _pages = <Widget>[KeymapPage(), MacrosPage(), AudioPage(), DiagnosticsPage(), AuditPage()];

  /// キーマップ画面の位置（［元に戻す］で開く先）。
  static const _keymapIndex = 0;

  /// OS からの終了要求（ウィンドウマネージャの閉じる・Alt+F4 など）を受ける。
  late final AppLifecycleListener _lifecycle;

  /// 「適用 / 破棄」を済ませて閉じるところ。もう一度聞かない。
  bool _exitConfirmed = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onExitRequested: _onExitRequested);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<AppExitResponse> _onExitRequested() async {
    if (_exitConfirmed || !mounted) return AppExitResponse.exit;
    if (!await guardKeymapDraft(context, ref)) return AppExitResponse.cancel;
    ref.read(chatControllerProvider.notifier).shutdown();
    return AppExitResponse.exit;
  }

  /// タイトルバーの閉じるボタン。
  Future<void> _close() async {
    if (!await guardKeymapDraft(context, ref)) return;
    _exitConfirmed = true;
    ref.read(chatControllerProvider.notifier).shutdown();
    appWindow.close();
  }

  void _select(int i) {
    if (i == _index) return;
    // 下書きは keymapControllerProvider が持ち続けるので、確認なしで移る（戻ったときにそのまま見える）
    setState(() => _index = i);
  }

  /// バナー・CLI 通知の［元に戻す］。AI が書いた項目の1つ前の時点を、キーマップ画面で下書きとして開く（書き込みは［適用］まで起きない）。
  Future<void> _undoAgent(int entryId, {bool dismissBanner = true}) async {
    if (_index != _keymapIndex) setState(() => _index = _keymapIndex);
    final ctrl = ref.read(keymapControllerProvider.notifier);
    final draft = ref.read(keymapControllerProvider).draft;
    // 手で変えた下書きを置き換えるときだけ、［元に戻す］付きのトーストで知らせる
    final snapshot = draft != null && draft.isNotEmpty && !draft.isPureJump ? ctrl.snapshotDraft() : null;
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context);
    final ok = await ctrl.openBeforeEntry(entryId);
    if (!ok) return;
    if (snapshot != null) {
      showDraftUndoToast(messenger, container, '手で変えた ${draft!.count} キーの下書きを置き換えました', snapshot);
    }
    if (dismissBanner && mounted) ref.read(agentControllerProvider.notifier).dismissBanner();
  }

  /// 会話からの［適用する］。書けたら［元に戻す］付きのトーストを出す。
  Future<void> _approve(Pending pending) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await ref.read(agentControllerProvider.notifier).approve(pending.id);
    if (!ok || !mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('${pending.changedCount} キーを書き込みました'),
          persist: false,
          action: SnackBarAction(label: '元に戻す', onPressed: () => _undoApproved(pending.id)),
        ),
      );
  }

  /// 承認して書いた項目を履歴から探して、その前の状態を下書きとして開く（書き込みは［適用］まで起きない）。
  Future<void> _undoApproved(String approvalId) async {
    if (!mounted) return;
    await ref.read(keymapControllerProvider.notifier).refreshHistory();
    if (!mounted) return;
    // 承認の番号はデーモンの起動ごとに振り直すので、新しい方から探す
    final entries = ref.read(keymapControllerProvider).history?.entries ?? const <HistorySummary>[];
    for (final e in entries.reversed) {
      if (e.approval == approvalId) return _undoAgent(e.id);
    }
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('その変更はもう履歴にありません')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final agent = ref.watch(agentControllerProvider);
    ref.listen(agentControllerProvider.select((s) => s.notice), (prev, n) {
      if (n == null || n.seq == prev?.seq) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(n.message)));
    });
    // 人間が CLI で書いたときは、AI 扱いにせず控えめな通知だけ出す
    ref.listen(agentControllerProvider.select((s) => s.cliWrite), (prev, n) {
      if (n == null || n.seq == prev?.seq) return;
      // CLI で続けて書いたときに、古い通知の後ろに並ばせない
      final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text('CLI で ${n.count} 件変更しました'),
          persist: false,
          action: SnackBarAction(label: '元に戻す', onPressed: () => _undoAgent(n.entryId, dismissBanner: false)),
        ),
      );
    });
    final conn = ref.watch(daemonConnectionProvider);
    final kb = ref.watch(keyboardStatusProvider);
    final chatOpen = ref.watch(chatPanelOpenProvider);

    final vialMode = conn.phase == DaemonPhase.connected && kb?.state == KeyboardState.closedByVialMode;
    final (statusColor, statusText) = switch ((conn.phase, kb?.isConnected)) {
      _ when vialMode => (scheme.tertiary, 'Vialモード'),
      (DaemonPhase.connected, true) => (scheme.primary, '接続済み'),
      (DaemonPhase.connected, _) => (scheme.tertiary, 'キーボード未接続'),
      (DaemonPhase.connecting, _) => (scheme.outline, '接続中…'),
      _ => (scheme.error, 'デーモン未接続'),
    };

    final trailing = Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // チャットを開いている間は、承認待ちはパネルに出る
          if (!chatOpen) PendingCountChip(count: agent.pending.length, onPressed: () => showApprovalDialog(context)),
          if (!chatOpen && agent.pending.isNotEmpty) const SizedBox(width: 8),
          IconButton(
            tooltip: chatOpen ? 'AI チャットを閉じる' : 'AI チャットを開く',
            isSelected: chatOpen,
            onPressed: ref.read(chatPanelOpenProvider.notifier).toggle,
            style: IconButton.styleFrom(
              minimumSize: const Size(32, 24),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            iconSize: 18,
            icon: const Icon(Icons.chat_bubble_outline_rounded),
            selectedIcon: const Icon(Icons.chat_bubble_rounded),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: _StatusPill(color: statusColor, text: statusText),
          ),
        ],
      ),
    );

    final menu = Padding(
      padding: const EdgeInsets.only(left: 8),
      child: AppMenuBar(pageIndex: _index, onSelectPage: _select, onExit: _close),
    );

    // 承認待ちがあるか AI が書いた直後は、ウィンドウ全体を AGENT の状態（アクセントの補色・周回する枠・ラベル）にする。
    // チャットを開いている間は、パネルと配列図の印がその役を持つので出さない。
    final media = MediaQuery.of(context);
    return AgentScope(
      active: agent.active && !chatOpen,
      fill: true,
      labelOverlap: false,
      labelAtBottom: true,
      padding: const EdgeInsets.all(4),
      radius: BorderRadius.circular(12),
      child: Theme(
        // トーストは画面の側に出す（パネルに重ねない）
        data: chatOpen
            ? theme.copyWith(
                snackBarTheme: theme.snackBarTheme.copyWith(
                  insetPadding:
                      toastInsetPadding(media.size.width - chatPanelWidth - chatPanelGap) +
                      const EdgeInsets.only(right: chatPanelWidth + chatPanelGap),
                ),
              )
            : theme,
        child: Scaffold(
          body: Column(
            children: [
              if (widget.showTitleBar)
                WindowTitleBar(onClose: _close, leading: menu, title: const WindowTitle(), trailing: trailing)
              else
                TitleRow(leading: menu, title: const WindowTitle(), trailing: trailing),
              VialModeBar(active: vialMode, onExit: () => setVialMode(context, ref, false)),
              const TrialBar(),
              AgentBannerSlot(
                banner: chatOpen ? null : agent.banner,
                onUndo: (banner) => _undoAgent(banner.entryId),
                onDismiss: ref.read(agentControllerProvider.notifier).dismissBanner,
              ),
              Expanded(
                child: Row(
                  children: [
                    NavigationRail(
                      selectedIndex: _index,
                      onDestinationSelected: _select,
                      groupAlignment: -0.9,
                      destinations: const [
                        NavigationRailDestination(
                          icon: Icon(Icons.keyboard_outlined),
                          selectedIcon: Icon(Icons.keyboard_rounded),
                          label: Text('キーマップ'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.bolt_outlined),
                          selectedIcon: Icon(Icons.bolt_rounded),
                          label: Text('マクロ'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.volume_up_outlined),
                          selectedIcon: Icon(Icons.volume_up_rounded),
                          label: Text('音量'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.monitor_heart_outlined),
                          selectedIcon: Icon(Icons.monitor_heart_rounded),
                          label: Text('診断'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.fact_check_outlined),
                          selectedIcon: Icon(Icons.fact_check_rounded),
                          label: Text('監査ログ'),
                        ),
                      ],
                    ),
                    Expanded(
                      child: ChatLayout(
                        open: chatOpen,
                        onKeymap: _index == _keymapIndex,
                        onShowKeymap: () => _select(_keymapIndex),
                        onApprove: _approve,
                        onReject: (p) => ref.read(agentControllerProvider.notifier).reject(p.id),
                        child: _PageSwitcher(index: _index, child: _pages[_index]),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 画面の切り替え。透明度は effects、拡大は spatial のばねで、出る画面と消える画面の両方を動かす。
/// 消える途中の画面に戻ったときは、今の値と速度から戻す。
class _PageSwitcher extends StatefulWidget {
  const _PageSwitcher({required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  State<_PageSwitcher> createState() => _PageSwitcherState();
}

class _PageEntry {
  _PageEntry(TickerProvider vsync, this.index, this.child, {required double value})
    : fade = AnimationController.unbounded(vsync: vsync, value: value),
      scale = AnimationController.unbounded(vsync: vsync, value: value);

  final int index;
  Widget child;
  final AnimationController fade;
  final AnimationController scale;

  /// 離れたときにフォーカスがあった所。消える途中で戻ったら、ここへ返す（autofocus は作り直したときしか働かない）。
  FocusNode? focus;

  /// ばねの行き過ぎを不透明度の範囲に収める。
  late final Animation<double> opacity = fade.drive(_UnitRange());
  late final Animation<double> size = scale.drive(Tween(begin: 0.98, end: 1.0));

  void dispose() {
    fade.dispose();
    scale.dispose();
  }
}

class _UnitRange extends Animatable<double> {
  @override
  double transform(double t) => t.clamp(0.0, 1.0);
}

class _PageSwitcherState extends State<_PageSwitcher> with TickerProviderStateMixin {
  /// 描く順。最後が今の画面で、手前は消える途中の画面。
  late final List<_PageEntry> _entries = [_PageEntry(this, widget.index, widget.child, value: 1)];

  @override
  void didUpdateWidget(_PageSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == oldWidget.index) {
      _entries.last.child = widget.child;
      return;
    }
    final leaving = _entries.last;
    final focused = FocusManager.instance.primaryFocus;
    leaving.focus = focused?.context?.findAncestorStateOfType<_PageSwitcherState>() == this ? focused : null;
    final at = _entries.indexWhere((e) => e.index == widget.index);
    final entering = at < 0 ? _PageEntry(this, widget.index, widget.child, value: 0) : _entries.removeAt(at);
    _entries.add(entering..child = widget.child);
    if (entering.focus case final node?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _entries.last == entering && node.context != null) node.requestFocus();
      });
    }
    _move(entering, 1);
    _move(leaving, 0, onGone: () => _remove(leaving));
  }

  void _move(_PageEntry entry, double target, {VoidCallback? onGone}) {
    springTo(context, entry.scale, target, motion: SpringMotion.defaultSpatial);
    springTo(context, entry.fade, target, motion: SpringMotion.defaultEffects, onDone: onGone);
  }

  void _remove(_PageEntry entry) {
    setState(() => _entries.remove(entry));
    entry.dispose();
  }

  @override
  void dispose() {
    for (final e in _entries) {
      e.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      for (final e in _entries)
        IgnorePointer(
          key: ValueKey(e.index),
          ignoring: e != _entries.last,
          child: ExcludeFocus(
            excluding: e != _entries.last,
            child: ExcludeSemantics(
              excluding: e != _entries.last,
              child: FadeTransition(
                opacity: e.opacity,
                child: ScaleTransition(scale: e.size, child: e.child),
              ),
            ),
          ),
        ),
    ],
  );
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.color, required this.text});
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final effects = SpringMotion.defaultEffects;
    return AnimatedContainer(
      duration: effects.durationOf(context),
      curve: effects.curve,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: ShapeDecoration(color: scheme.surfaceContainerHighest, shape: const StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: effects.durationOf(context),
            curve: effects.curve,
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
        ],
      ),
    );
  }
}
