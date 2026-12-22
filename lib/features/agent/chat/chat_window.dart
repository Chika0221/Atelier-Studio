// パネルを開くときのウィンドウ操作。テストでは偽物に差し替える。
import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

abstract interface class ChatWindow {
  bool get isMaximized;

  /// 画面の大きさ（論理ピクセル）。分からなければ `null`。
  Size? screenSize(BuildContext context);

  /// 大きさの変更を頼む。聞き入れられるとは限らない（タイル配置など）。
  void resize(Size size);
}

class BitsdojoChatWindow implements ChatWindow {
  const BitsdojoChatWindow();

  @override
  bool get isMaximized {
    try {
      return appWindow.isMaximized;
    } catch (_) {
      return false;
    }
  }

  @override
  Size? screenSize(BuildContext context) {
    final display = View.of(context).display;
    if (display.size.isEmpty || display.devicePixelRatio <= 0) return null;
    return display.size / display.devicePixelRatio;
  }

  @override
  void resize(Size size) {
    try {
      // 中央寄せが残っていると、大きさを変えるたびにウィンドウが動く
      appWindow.alignment = null;
      appWindow.size = size;
    } catch (_) {
      // ネイティブのウィンドウが無い。大きさはそのままで、中を縮めて出す
    }
  }
}

final chatWindowProvider = Provider<ChatWindow>((ref) => const BitsdojoChatWindow());
