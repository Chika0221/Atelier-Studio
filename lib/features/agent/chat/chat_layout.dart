// 画面の右にチャットのパネルを並べる。キーマップ画面で提案があるときは、パネルの帯から配列図の下へ
// 「どう変わるか」の面を広げる。閉じているときは画面をそのまま出す。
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
    ..addListener(() => setState(() {}));

  /// 面が広がった度合い（0〜1）。
  late final AnimationController _expand = AnimationController.unbounded(vsync: this)
    ..addListener(() => setState(() {}));

  /// 画面側のフォーカス。クリックしたら、ここ（直前にフォーカスがあった所）に戻す。
  final _appScope = FocusScopeNode(debugLabel: 'app');
  final _areaKey = GlobalKey();
  final _bandKey = GlobalKey();

  /// 広げて見せている提案。
  String? _expandedId;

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

  void _spring(AnimationController controller, double target) {
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.value = target;
      return;
    }
    final spring = SpringMotion.defaultSpatial;
    controller.animateTo(target, duration: spring.duration, curve: spring.curve);
  }

  /// 提案が現れたら広げる。片付いたらすぐ戻す。
  void _syncExpansion(String? id) {
    if (id == _expandedId) return;
    _expandedId = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _expand.value = 0;
      if (_expandedId != null) _spring(_expand, 1);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final item = widget.open ? ref.watch(chatPendingProvider) : null;
    final proposal = widget.open && widget.onKeymap ? ref.watch(keymapProposalProvider) : null;
    final data = proposal == null ? null : ref.watch(keymapControllerProvider.select((s) => s.draft?.base));
    final expanded = item != null && data != null && item.pending.id == proposal?.id;
    _syncExpansion(expanded ? item.pending.id : null);
    final others = item == null ? 0 : ref.watch(agentControllerProvider.select((s) => s.pending.length)) - 1;

    final Widget? approval = item == null
        ? null
        : expanded
        ? KeyedSubtree(
            key: _bandKey,
            child: ApprovalBand(
              pending: item.pending,
              others: others,
              onApprove: () => widget.onApprove(item.pending),
              onReject: () => widget.onReject(item.pending),
            ),
          )
        : ApprovalCard(
            pending: item.pending,
            others: others,
            onExpand: !widget.onKeymap && ref.watch(keymapProposalProvider)?.id == item.pending.id
                ? widget.onShowKeymap
                : null,
            onDetails: () => showApprovalDialog(context),
            onReject: () => widget.onReject(item.pending),
          );

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth, height = box.maxHeight;
        final g = _open.value.clamp(0.0, 1.05);
        final showPanel = widget.open && g > 0;
        final panel = Rect.fromLTWH(
          width - g * (chatPanelWidth + chatPanelMargin),
          0,
          chatPanelWidth,
          height - chatPanelMargin,
        );
        final bottom = height - chatPanelMargin;
        final big = Rect.fromLTRB(_pageLeft, bottom - keymapBottomHeight(bottom), panel.left - 4, bottom);
        final contentOpacity = ((_expand.value - 0.6) / 0.4).clamp(0.0, 1.0);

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
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: AppShapes.extraLargeIncreased,
                  ),
                ),
              ),
            if (expanded)
              Positioned.fill(
                key: const ValueKey('proposal-surface'),
                child: CustomPaint(
                  painter: ProposalSurfacePainter(
                    big: big,
                    bandKey: _bandKey,
                    areaKey: _areaKey,
                    progress: _expand,
                    color: scheme.surfaceContainerHigh,
                  ),
                ),
              ),
            if (expanded && contentOpacity > 0)
              Positioned.fromRect(
                key: const ValueKey('proposal-changes'),
                rect: big,
                child: Opacity(
                  opacity: contentOpacity,
                  child: Material(
                    type: MaterialType.transparency,
                    child: ProposalChanges(item: item, table: KeycodeTable(data.keycodeVersion)),
                  ),
                ),
              ),
            if (showPanel)
              Positioned.fromRect(
                key: const ValueKey('chat-panel'),
                rect: panel,
                child: ChatPanel(approval: approval),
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
