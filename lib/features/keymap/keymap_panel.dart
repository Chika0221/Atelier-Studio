import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'keymap_controller.dart';

/// 右の縦長部分のタブ。
enum KeymapRightTab { detail, history }

/// キーマップ画面の右の縦長部分の開閉。画面とメニューの［履歴パネル］で共有する。
class KeymapPanelState {
  const KeymapPanelState({this.historyOpen = false, this.tab = KeymapRightTab.detail});

  /// 履歴を開いたままにするか（メニュー・履歴タブで true。キーを選んでいなくても右の部分を履歴で残す）。
  final bool historyOpen;

  /// キー選択中に右の部分で見せているタブ。
  final KeymapRightTab tab;

  /// 履歴が画面に見えているか（チャットを開いている間は右の部分が無い）。
  bool historyVisible({required bool hasSelection, required bool chatOpen}) =>
      !chatOpen && (hasSelection ? tab == KeymapRightTab.history : historyOpen);
}

class KeymapPanel extends Notifier<KeymapPanelState> {
  @override
  KeymapPanelState build() {
    // キーを選んだ・やめた瞬間にタブを切り替える（選ぶと詳細、やめると履歴）
    ref.listen(keymapControllerProvider.select((s) => s.selected != null), (_, hasSelection) {
      state = KeymapPanelState(
        historyOpen: state.historyOpen,
        tab: hasSelection ? KeymapRightTab.detail : KeymapRightTab.history,
      );
    });
    return const KeymapPanelState();
  }

  /// 履歴が見えているなら右の部分を閉じる（キー選択中は詳細に戻す）。見えていなければ履歴タブで開く。
  void toggleHistory() {
    final hasSelection = ref.read(keymapControllerProvider).selected != null;
    final showing = state.historyOpen && state.historyVisible(hasSelection: hasSelection, chatOpen: false);
    state = showing ? const KeymapPanelState() : const KeymapPanelState(historyOpen: true, tab: KeymapRightTab.history);
  }

  void selectTab(KeymapRightTab tab) =>
      state = KeymapPanelState(historyOpen: state.historyOpen || tab == KeymapRightTab.history, tab: tab);
}

/// 画面を離れたら（誰も見なくなったら）閉じた状態に戻る。
final keymapPanelProvider = NotifierProvider.autoDispose<KeymapPanel, KeymapPanelState>(KeymapPanel.new);
