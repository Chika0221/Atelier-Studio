import 'dart:async';

import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/ipc/messages.dart';
import '../data/daemon_connection.dart';
import '../data/keyboard_repository.dart';
import '../features/agent/agent_controller.dart';
import '../features/agent/approval_dialog.dart';
import '../features/agent/chat/chat_controller.dart';
import '../features/home/vial_mode.dart';
import '../features/keymap/draft_dialogs.dart';
import '../features/keymap/keymap_actions.dart';
import '../features/keymap/keymap_controller.dart';
import '../features/keymap/keymap_panel.dart';
import '../features/macros/macro_actions.dart';
import '../features/macros/macros_controller.dart';
import 'app_icons.dart';

/// タイトルバーの文字のメニューバー（ファイル・編集・表示・AI）。
///
/// 項目の有効・無効は、今の画面（[pageIndex]）と provider の状態だけから決める。画面の State は参照しないので、
/// 画面を移ると前の画面の操作は残らない。ショートカットは表示だけで、実際のキー操作はキーマップ画面が受ける。
class AppMenuBar extends ConsumerWidget {
  const AppMenuBar({super.key, required this.pageIndex, required this.onSelectPage, required this.onExit});

  /// NavigationRail と同じ順（キーマップ・マクロ・音量・診断・監査ログ）。
  final int pageIndex;
  final ValueChanged<int> onSelectPage;
  final VoidCallback onExit;

  static const _pageNames = ['キーマップ', 'マクロ', '音量', '診断', '監査ログ'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final onKeymap = pageIndex == 0;
    final onMacros = pageIndex == 1;
    final chatOpen = ref.watch(chatPanelOpenProvider);
    final pending = ref.watch(agentControllerProvider.select((s) => s.pending.length));

    // キーマップ画面の操作（キーボードが使えないときは、画面と同じく出来ない）
    final keyboardReady = onKeymap && ref.watch(keymapShownProvider);
    final keymap = keyboardReady ? ref.watch(keymapControllerProvider) : null;
    final keymapCtrl = keyboardReady ? ref.read(keymapControllerProvider.notifier) : null;
    final panel = keyboardReady ? ref.watch(keymapPanelProvider) : null;
    // 読み込みが済んでいるときだけ
    final loaded = keymap?.draft == null ? null : keymap;
    // 下書きに載せる操作とファイルの読み書き（Vialモード中・適用中は出来ない）
    final editable = loaded != null && loaded.editable;
    final canEditLayers = editable && loaded.data!.layers > 1;
    final historyEnabled = loaded != null && !chatOpen;
    final historyShown =
        historyEnabled && panel!.historyVisible(hasSelection: loaded.selected != null, chatOpen: chatOpen);

    final daemonReady =
        ref.watch(daemonConnectionProvider.select((s) => s.phase == DaemonPhase.connected)) &&
        ref.watch(keyboardStatusProvider) != null;
    final vialMode = ref.watch(keyboardStatusProvider.select((s) => s?.state == KeyboardState.closedByVialMode));

    // マクロ画面の操作（デーモンに繋がっている間だけ）
    final macrosReady = onMacros && ref.watch(daemonConnectionProvider.select((s) => s.phase == DaemonPhase.connected));
    final macros = macrosReady ? ref.watch(macrosControllerProvider) : null;
    final idle = macros != null && !macros.busy;
    final openedMacro = idle ? macros.original : null;
    final action = idle ? macros.selectedAction : null;
    final exportableAction = action != null && action.status != ApprovalStatus.invalid ? action : null;

    final VoidCallback? reload = keymap != null && keymap.canReload
        ? () => unawaited(keymapCtrl!.load())
        : macros != null && !macros.loading
        ? () => unawaited(ref.read(macrosControllerProvider.notifier).refresh())
        : null;

    Widget item(
      String key,
      String label,
      VoidCallback? onPressed, {
      MenuSerializableShortcut? shortcut,
      Widget? leading,
      String? tooltip,
    }) {
      final button = MenuItemButton(
        key: ValueKey(key),
        onPressed: onPressed,
        shortcut: shortcut,
        leadingIcon: leading,
        child: Text(label),
      );
      return tooltip == null ? button : Tooltip(message: tooltip, child: button);
    }

    Widget check(bool on) => SizedBox(width: 18, child: on ? const Icon(AppIcons.check, size: 18) : null);

    Widget menu(String key, String label, List<Widget> children) => SubmenuButton(
      key: ValueKey(key),
      style: const ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(0, 32)),
        padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
      ),
      menuStyle: MenuStyle(backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh)),
      menuChildren: children,
      child: Text(label),
    );

    const divider = Divider(height: 9, indent: 12, endIndent: 12);

    return MenuBar(
      style: const MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(Colors.transparent),
        elevation: WidgetStatePropertyAll(0),
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
        minimumSize: WidgetStatePropertyAll(Size(0, 32)),
      ),
      children: [
        menu('menu-file', 'ファイル', [
          item(
            'menu-apply',
            '適用',
            loaded != null && loaded.canApply ? () => unawaited(applyKeymapDraft(context, ref)) : null,
            shortcut: const SingleActivator(LogicalKeyboardKey.keyS, control: true),
          ),
          item(
            'menu-discard',
            '下書きを破棄',
            loaded != null && loaded.canDiscard ? () => discardKeymapDraft(context, ref) : null,
          ),
          divider,
          item(
            'menu-keymap-import',
            'キーマップを読み込む…',
            editable ? () => unawaited(importKeymapFile(context, ref)) : null,
            tooltip: 'YAML ファイルと今のキーボードの差を下書きに載せる',
          ),
          item(
            'menu-keymap-export',
            'キーマップを書き出す…',
            editable ? () => unawaited(exportKeymapFile(context, ref)) : null,
            tooltip: '今のキーボードの内容を YAML ファイルにする（未適用の変更は含まない）',
          ),
          divider,
          item('menu-reload', onKeymap ? 'キーボードから読み直す' : '読み直す', reload),
          item(
            'menu-vial-mode',
            vialMode ? 'Vialモードを解除' : 'Vialモードに切り替える',
            daemonReady ? () => unawaited(setVialMode(context, ref, !vialMode)) : null,
            tooltip: 'Vial アプリを使う間、デーモンがキーボードを手放します',
          ),
          divider,
          item(
            'bundle-import',
            'インポート…',
            idle ? () => unawaited(importBundle(context, ref)) : null,
            tooltip: '.atpack からマクロ・アクションを取り込む',
          ),
          item(
            'bundle-export-macro',
            '開いているマクロを書き出す…',
            openedMacro == null
                ? null
                : () => unawaited(
                    exportBundle(context, ref, BundleKind.macro, openedMacro.id, hasUnsavedChanges: macros!.dirty),
                  ),
            tooltip: openedMacro == null ? '保存済みのマクロを開くと書き出せます' : '呼び出すアクション・マクロも同梱。$exportNotice',
          ),
          item(
            'bundle-export-action',
            '選んでいるアクションを書き出す…',
            exportableAction == null
                ? null
                : () => unawaited(exportBundle(context, ref, BundleKind.action, exportableAction.id)),
            tooltip: exportableAction == null ? 'アクションタブで選ぶと書き出せます' : exportNotice,
          ),
          divider,
          item('menu-exit', '終了', onExit),
        ]),
        menu('menu-edit', '編集', [
          item(
            'menu-undo',
            '元に戻す',
            loaded != null && loaded.canUndo ? keymapCtrl!.undo : null,
            shortcut: const SingleActivator(LogicalKeyboardKey.keyZ, control: true),
          ),
          item(
            'menu-redo',
            'やり直す',
            loaded != null && loaded.canRedo ? keymapCtrl!.redo : null,
            shortcut: const SingleActivator(LogicalKeyboardKey.keyY, control: true),
          ),
          divider,
          item(
            'menu-layer-copy',
            'レイヤーをコピー…',
            canEditLayers ? () => unawaited(showLayerDialog(context, ref, LayerOp.copy)) : null,
          ),
          item(
            'menu-layer-swap',
            'レイヤーを入れ替え…',
            canEditLayers ? () => unawaited(showLayerDialog(context, ref, LayerOp.swap)) : null,
          ),
        ]),
        menu('menu-view', '表示', [
          for (final (i, name) in _pageNames.indexed)
            item('menu-page-$i', name, () => onSelectPage(i), leading: check(i == pageIndex)),
          divider,
          item(
            'menu-history',
            '履歴パネル',
            historyEnabled ? () => ref.read(keymapPanelProvider.notifier).toggleHistory() : null,
            leading: check(historyShown),
          ),
        ]),
        menu('menu-ai', 'AI', [
          item('menu-chat', chatOpen ? 'チャットを閉じる' : 'チャットを開く', ref.read(chatPanelOpenProvider.notifier).toggle),
          item('menu-new-chat', '新しい会話', () {
            // 閉じていたら開いて、新しい会話を見せる
            if (!chatOpen) ref.read(chatPanelOpenProvider.notifier).toggle();
            ref.read(chatControllerProvider.notifier).newConversation();
          }),
          item(
            'menu-pending',
            '承認待ちを確かめる（$pending 件）',
            pending == 0 ? null : () => unawaited(showApprovalDialog(context)),
          ),
        ]),
      ],
    );
  }
}
