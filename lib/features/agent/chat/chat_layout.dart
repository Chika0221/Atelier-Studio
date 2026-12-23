// 画面の右にチャットのパネルを並べる。キーマップ画面で提案があるときは、パネルの帯から配列図の下へ
// 「どう変わるか」の面を広げる。閉じているときは画面をそのまま出す。
import 'dart:math' as math;

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/motion.dart';
import '../../../app/theme.dart';
import '../../../core/ipc/messages.dart';
import '../../../core/keyboard/keycodes.dart';
import '../../keymap/keymap_controller.dart';
import '../../keymap/keymap_page.dart';
import '../agent_controller.dart';
import '../approval_dialog.dart';
import 'approval_views.dart';
import 'chat_panel.dart';
import 'proposal.dart';

/// パネルの幅。
const chatPanelWidth = 340.0;

/// パネルと画面の間。
const chatPanelGap = 12.0;

/// パネルの右と下の余白（画面の余白と揃える）。
const chatPanelMargin = 16.0;

/// キーマップ以外の画面は、これより狭く組まない（マクロの編集欄が溢れる）。足りなければ縮小して見せる。
const _pageMinWidth = 792.0;

/// キーマップ画面の左の余白。
const _pageLeft = 8.0;

/// 閉じるばねがここまで来たら、閉じ切ったとみなす。行き過ぎて戻る分でパネルが出直さないようにする。
const _closedEpsilon = 0.001;

/// 広げた面に出す提案。[others] はほかの承認待ちの件数。
typedef _Surface = ({PendingItem item, KeycodeTable table, int others});

/// パネルと提案の面に出すもの。閉じる途中は、閉じる直前のものを出し続ける。
/// [retracting] は、片付いた提案の面が帯へ引っ込む途中。
typedef _Content = ({Widget? approval, _Surface? surface, bool retracting});

class ChatLayout extends ConsumerStatefulWidget {
  const ChatLayout({
    super.key,
    required this.open,
    required this.onKeymap,
    required this.onShowKeymap,
    required this.onApprove,
    required this.onReject,
    required this.child,
  });

  final bool open;

  /// 今の画面がキーマップ画面か。
  final bool onKeymap;
  final VoidCallback onShowKeymap;
  final Future<void> Function(Pending) onApprove;
  final Future<void> Function(Pending) onReject;

  /// 画面。
  final Widget child;

  @override
  ConsumerState<ChatLayout> createState() => _ChatLayoutState();
}

class _ChatLayoutState extends ConsumerState<ChatLayout> with TickerProviderStateMixin {
  /// パネルが出ている度合い（0〜1）。
  late final AnimationController _open = AnimationController.unbounded(vsync: this, value: widget.open ? 1 : 0)
    ..addListener(_onOpenTick);

  /// 面が広がった度合い（0〜1）。
  late final AnimationController _expand = AnimationController.unbounded(vsync: this)..addListener(_onExpandTick);

  /// 画面側のフォーカス。クリックしたら、ここ（直前にフォーカスがあった所）に戻す。
  final _appScope = FocusScopeNode(debugLabel: 'app');
  final _areaKey = GlobalKey();
  final _bandKey = GlobalKey();

  /// 広げて見せている提案。
  String? _expandedId;

  /// 面に最後に出した中身。片付いても、引っ込み切るまで出し続ける。
  _Surface? _surface;

  /// 最後に開いていたときの中身。閉じ切ったら捨てる。
  _Content? _content;

  void _onOpenTick() {
    if (!widget.open && _open.isAnimating && _open.value <= _closedEpsilon) {
      _open.value = 0; // ばねを止める（この呼び出しがもう一度ここに来る）
      return;
    }
    setState(() {});
  }

  void _onExpandTick() {
    if (_expandedId == null && _expand.isAnimating && _expand.value <= _closedEpsilon) {
      _expand.value = 0; // 引っ込み切った。行き過ぎて戻る分で出直さないようにする
      return;
    }
    setState(() {});
  }

  @override
  void didUpdateWidget(ChatLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open == oldWidget.open) return;
    _spring(_open, widget.open ? 1 : 0);
    if (!widget.open && !_appScope.hasFocus) _appScope.requestFocus();
  }

  @override
  void dispose() {
    _open.dispose();
    _expand.dispose();
    _appScope.dispose();
    super.dispose();
  }

  void _spring(AnimationController controller, double target) =>
      springTo(context, controller, target, motion: SpringMotion.defaultSpatial);

  /// 提案が現れたら広げ、片付いたら帯へ引っ込める。途中で変わったら、今の位置と速度から続ける。
  void _syncExpansion(String? id) {
    if (id == _expandedId) return;
    _expandedId = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _spring(_expand, _expandedId == null ? 0 : 1);
    });
  }

  /// パネルが閉じ切ったら、面は次に開いたときに最初から広げる。
  void _resetExpansion() {
    _surface = null;
    if (_expandedId == null && _expand.value == 0) return;
    _expandedId = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _expand.value = 0;
    });
  }

  /// 開いている間に出すもの。提案の面を広げる・戻すもここで決める。
  _Content _liveContent() {
    final item = ref.watch(chatPendingProvider);
    final proposal = widget.onKeymap ? ref.watch(keymapProposalProvider) : null;
    final data = proposal == null ? null : ref.watch(keymapControllerProvider.select((s) => s.draft?.base));
    final expanded = item != null && data != null && item.pending.id == proposal?.id;
    _syncExpansion(expanded ? item.pending.id : null);
    final others = item == null ? 0 : ref.watch(agentControllerProvider.select((s) => s.pending.length)) - 1;

    if (expanded) {
      _surface = (item: item, table: KeycodeTable(data.keycodeVersion), others: others);
    } else if (_expand.value <= 0 || MediaQuery.disableAnimationsOf(context)) {
      _surface = null;
    }
    final surface = _surface;
    final retracting = surface != null && !expanded;

    final Widget? approval = surface != null
        ? KeyedSubtree(
            key: _bandKey,
            child: _inert(
              retracting,
              ApprovalBand(
                pending: surface.item.pending,
                others: surface.others,
                onApprove: () => widget.onApprove(surface.item.pending),
                onReject: () => widget.onReject(surface.item.pending),
              ),
            ),
          )
        : item == null
        ? null
        : ApprovalCard(
            pending: item.pending,
            others: others,
            onExpand: !widget.onKeymap && ref.watch(keymapProposalProvider)?.id == item.pending.id
                ? widget.onShowKeymap
                : null,
            onDetails: () => showApprovalDialog(context),
            onReject: () => widget.onReject(item.pending),
          );
    return (approval: approval, surface: surface, retracting: retracting);
  }

  /// 閉じる途中や引っ込む途中のものは、押せず、フォーカスも読み上げも受けない。木の形は変えない。
  Widget _inert(bool inert, Widget child) => IgnorePointer(
    ignoring: inert,
    child: ExcludeFocus(
      excluding: inert,
      child: ExcludeSemantics(excluding: inert, child: child),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 開いているか、閉じる途中ならパネルを出す
    final showPanel = _open.value > 0 || (widget.open && _open.isAnimating);
    if (widget.open) {
      _content = _liveContent();
    } else if (!showPanel) {
      _content = null;
      _resetExpansion();
    }
    final approval = _content?.approval;
    final surface = _content?.surface;
    final retracting = _content?.retracting ?? false;

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth, height = box.maxHeight;
        final g = _open.value.clamp(0.0, 1.05);
        final panel = Rect.fromLTWH(
          width - g * (chatPanelWidth + chatPanelMargin),
          0,
          chatPanelWidth,
          height - chatPanelMargin,
        );
        final bottom = height - chatPanelMargin;
        final big = Rect.fromLTRB(_pageLeft, bottom - keymapBottomHeight(bottom), panel.left - 4, bottom);
        // 面の中身は開き切った幅で組んでおく（パネルが動いている間に組み変えない）
        final contentRect = Rect.fromLTRB(big.left, big.top, width - chatPanelWidth - chatPanelMargin - 4, big.bottom);
        // 閉じるときは、面も帯へ引っ込んでからパネルと一緒に出ていく
        final spread = math.max(0.0, _expand.value) * g.clamp(0.0, 1.0);
        final contentOpacity = ((spread - 0.6) / 0.4).clamp(0.0, 1.0);

        return Stack(
          key: _areaKey,
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              key: const ValueKey('page'),
              left: 0,
              top: 0,
              bottom: 0,
              right: showPanel ? g * (chatPanelWidth + chatPanelGap) : 0,
              child: Listener(
                onPointerDown: (_) {
                  // チャットの入力欄にあるキー入力を、画面に戻す
                  if (widget.open && !_appScope.hasFocus) _appScope.requestFocus();
                },
                child: _PageArea(
                  minWidth: widget.onKeymap || !showPanel ? 0 : _pageMinWidth,
                  child: FocusScope(node: _appScope, autofocus: true, child: widget.child),
                ),
              ),
            ),
            if (showPanel)
              Positioned.fromRect(
                key: const ValueKey('chat-background'),
                rect: panel,
                child: IgnorePointer(
                  ignoring: !widget.open,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: AppShapes.extraLargeIncreased,
                    ),
                  ),
                ),
              ),
            if (surface != null)
              Positioned.fill(
                key: const ValueKey('proposal-surface'),
                child: IgnorePointer(
                  ignoring: !widget.open,
                  child: CustomPaint(
                    painter: ProposalSurfacePainter(
                      big: big,
                      bandKey: _bandKey,
                      areaKey: _areaKey,
                      progress: AlwaysStoppedAnimation(spread),
                      color: scheme.surfaceContainerHigh,
                    ),
                  ),
                ),
              ),
            if (surface != null && contentOpacity > 0)
              Positioned.fromRect(
                key: const ValueKey('proposal-changes'),
                rect: contentRect,
                child: _inert(
                  !widget.open || retracting,
                  Opacity(
                    opacity: contentOpacity,
                    child: Material(
                      type: MaterialType.transparency,
                      child: ProposalChanges(item: surface.item, table: surface.table),
                    ),
                  ),
                ),
              ),
            if (showPanel)
              Positioned.fromRect(
                key: const ValueKey('chat-panel'),
                rect: panel,
                child: _inert(!widget.open, ChatPanel(approval: approval)),
              ),
          ],
        );
      },
    );
  }
}

/// 画面。[minWidth] より狭いときは [minWidth] で組んで縮小する。木の形は変えず、画面の状態を保つ。
class _PageArea extends StatelessWidget {
  const _PageArea({required this.minWidth, required this.child});

  final double minWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = box.maxWidth < minWidth ? box.maxWidth / minWidth : 1.0;
      return FittedBox(
        fit: BoxFit.fill,
        child: SizedBox.fromSize(size: box.biggest / scale, child: child),
      );
    },
  );
}
