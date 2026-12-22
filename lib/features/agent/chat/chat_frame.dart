// アプリ画面の周りのフレームと、右のチャットパネル。閉じているときはアプリ画面をそのまま出す。
import 'dart:async';
import 'dart:math' as math;

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/agent_scope.dart';
import '../../../app/motion.dart';
import '../../../app/studio_app.dart';
import '../../../app/theme.dart';
import 'chat_panel.dart';
import 'chat_window.dart';

/// フレームの太さ。
const chatFrameWidth = 10.0;

/// パネルの幅（ウィンドウを広げられるとき）。
const chatPanelWidth = 420.0;

/// ウィンドウを広げられないときのパネルの幅の下限。
const chatPanelMinWidth = 340.0;

/// 閉じているときの、AI 操作中の枠のための余白。
const _closedPadding = 4.0;

/// アプリ画面をこれより小さく組まない。足りなければ縮小して見せる。
const _appMinSize = Size(880, 620);

/// 大きさの変更を待つ時間。過ぎたら聞き入れられなかったとみなす。
const chatResizeTimeout = Duration(milliseconds: 500);

/// 開くためにウィンドウを広げる分（アプリ画面の大きさを保つ）。
const chatWindowGrowth = Size(
  chatFrameWidth * 2 + chatPanelWidth - _closedPadding * 2,
  chatFrameWidth * 2 - _closedPadding * 2,
);

class ChatFrame extends ConsumerStatefulWidget {
  const ChatFrame({
    super.key,
    required this.open,
    required this.agentActive,
    required this.draggable,
    required this.child,
  });

  final bool open;
  final bool agentActive;

  /// パネルの見出しでウィンドウを動かせるようにする（独自タイトルバーがあるとき）。
  final bool draggable;

  /// アプリ画面。
  final Widget child;

  @override
  ConsumerState<ChatFrame> createState() => _ChatFrameState();
}

class _ChatFrameState extends ConsumerState<ChatFrame> with SingleTickerProviderStateMixin {
  /// パネルが出ている度合い（0〜1）。
  late final AnimationController _progress = AnimationController(vsync: this, value: widget.open ? 1 : 0)
    ..addListener(() => setState(() {}))
    ..addStatusListener((_) => setState(() {}));

  /// アプリ画面側のフォーカス。クリックしたら、ここ（直前にフォーカスがあった所）に戻す。
  final _appScope = FocusScopeNode(debugLabel: 'app');

  /// 大きさの変更を待っている間の、アプリ画面の固定の大きさ。
  Size? _pinned;

  /// 頼んでいる大きさ。
  Size? _requested;

  /// ウィンドウを広げた状態なら、その大きさ。
  Size? _expanded;

  /// 広げる前の大きさ。
  Size? _original;
  Timer? _timeout;
  Size _windowSize = Size.zero;

  /// 組み立ての途中で大きさを変えないように、次のフレームのあとで頼む。
  void _resizeLater(ChatWindow window, Size size) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) window.resize(size);
      })
      ..scheduleFrame();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _windowSize = MediaQuery.sizeOf(context);
    _checkResized();
  }

  @override
  void didUpdateWidget(ChatFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open == oldWidget.open) return;
    widget.open ? _open() : _close();
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _progress.dispose();
    _appScope.dispose();
    super.dispose();
  }

  void _animate(double target) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _progress.value = target;
      return;
    }
    final spring = SpringMotion.defaultSpatial;
    _progress.animateTo(target, duration: spring.duration, curve: spring.curve);
  }

  void _open() {
    // 閉じる途中で開き直したら、待っていた変更はやめる
    _cancelResize();
    final window = ref.read(chatWindowProvider);
    final size = _windowSize;
    final target = Size(size.width + chatWindowGrowth.width, size.height + chatWindowGrowth.height);
    final screen = window.screenSize(context);
    final fits = screen == null || (target.width <= screen.width && target.height <= screen.height);
    if (window.isMaximized || !fits) {
      _animate(1);
      return;
    }
    _original = size;
    _pinned = Size(size.width - _closedPadding * 2, size.height - _closedPadding * 2);
    _request(
      target,
      window,
      onTimeout: () {
        _resizeLater(window, size);
        _animate(1);
      },
    );
  }

  void _close() {
    final window = ref.read(chatWindowProvider);
    final expanded = _expanded;
    _expanded = null;
    if (_requested != null) {
      // 広げ終わる前に閉じた
      _cancelResize();
      _resizeLater(window, _original!);
      _progress.value = 0;
    } else if (expanded != null &&
        !window.isMaximized &&
        _windowSize.width >= expanded.width - 1 &&
        _windowSize.height >= expanded.height - 1) {
      // 広げた分だけ戻す（開いている間に大きさを変えた分は残す）
      final target = Size(
        math.max(_appMinSize.width, _windowSize.width - chatWindowGrowth.width),
        math.max(640, _windowSize.height - chatWindowGrowth.height),
      );
      _pinned = Size(target.width - _closedPadding * 2, target.height - _closedPadding * 2);
      _progress.value = 0;
      _request(target, window, onTimeout: () {});
    } else {
      _animate(0);
    }
    if (!_appScope.hasFocus) _appScope.requestFocus();
  }

  void _request(Size target, ChatWindow window, {required VoidCallback onTimeout}) {
    _requested = target;
    _timeout = Timer(chatResizeTimeout, () {
      setState(() {
        _requested = null;
        _pinned = null;
      });
      onTimeout();
    });
    _resizeLater(window, target);
  }

  void _cancelResize() {
    _timeout?.cancel();
    _requested = null;
    _pinned = null;
  }

  void _checkResized() {
    final target = _requested;
    if (target == null) return;
    final opening = widget.open;
    final reached = opening
        ? _windowSize.width >= target.width - 1 && _windowSize.height >= target.height - 1
        : _windowSize.width <= target.width + 1 && _windowSize.height <= target.height + 1;
    if (!reached) return;
    _cancelResize();
    if (opening) {
      _expanded = target;
      // アプリ画面の大きさは変わらないので、動かさずに出す
      _progress.value = 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final inverse = buildTheme(theme.brightness == Brightness.dark ? Brightness.light : Brightness.dark);
    final frameColor = inverse.colorScheme.surfaceContainer;
    final g = _progress.value.clamp(0.0, 1.0);
    final pinned = _pinned;
    final showPanel = widget.open && g > 0;
    final framed = g > 0 || pinned != null;

    return AgentScope(
      active: widget.agentActive,
      fill: true,
      labelOverlap: false,
      padding: EdgeInsets.all(_closedPadding * (1 - g)),
      radius: BorderRadius.circular(12),
      // 枠がフレームの上を回るときは、逆テーマの面で見える色にする
      frameBrightness: g > 0.5 ? inverse.brightness : null,
      child: ColoredBox(
        color: framed ? frameColor : Colors.transparent,
        child: LayoutBuilder(
          builder: (context, box) {
            final width = box.maxWidth, height = box.maxHeight;
            final panelWidth = _expanded != null
                ? chatPanelWidth
                : (width * 0.38).clamp(chatPanelMinWidth, chatPanelWidth);
            final margin = chatFrameWidth * g;
            final appRect = pinned != null
                ? Offset.zero & pinned
                : Rect.fromLTWH(
                    margin,
                    margin,
                    width - margin - g * (chatFrameWidth + panelWidth),
                    height - margin * 2,
                  );
            return Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned.fromRect(
                  rect: appRect,
                  child: Listener(
                    onPointerDown: (_) {
                      // チャットの入力欄にあるキー入力を、アプリ画面に戻す
                      if (widget.open && !_appScope.hasFocus) _appScope.requestFocus();
                    },
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16 * g),
                      clipBehavior: g > 0 ? Clip.antiAlias : Clip.none,
                      child: _AppArea(
                        shrink: g > 0,
                        size: appRect.size,
                        child: FocusScope(node: _appScope, autofocus: true, child: widget.child),
                      ),
                    ),
                  ),
                ),
                if (showPanel)
                  Positioned(
                    top: 0,
                    bottom: 0,
                    left: width - g * panelWidth,
                    width: panelWidth,
                    child: Theme(
                      data: widget.agentActive ? asAgent(inverse) : inverse,
                      child: Material(
                        color: frameColor,
                        child: ChatPanel(draggable: widget.draggable),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// アプリ画面。小さすぎるときは [_appMinSize] で組んで縮小する。[shrink] でなければ何も変えない。
class _AppArea extends StatelessWidget {
  const _AppArea({required this.shrink, required this.size, required this.child});

  final bool shrink;
  final Size size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scale = shrink
        ? math.max(0.1, math.min(1.0, math.min(size.width / _appMinSize.width, size.height / _appMinSize.height)))
        : 1.0;
    final virtual = size / scale;
    final theme = Theme.of(context);
    final media = MediaQuery.of(context);
    // 木の形は [shrink] に関係なく同じにして、画面の状態を保つ
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox.fromSize(
        size: virtual,
        child: MediaQuery(
          data: shrink ? media.copyWith(size: virtual) : media,
          child: Theme(
            // トーストはアプリ画面の幅に合わせる（パネルに重ねない）
            data: shrink
                ? theme.copyWith(
                    snackBarTheme: theme.snackBarTheme.copyWith(insetPadding: toastInsetPadding(virtual.width)),
                  )
                : theme,
            child: child,
          ),
        ),
      ),
    );
  }
}
