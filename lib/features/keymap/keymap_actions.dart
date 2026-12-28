/// レイヤーの複製・入れ替えと、キーマップのファイル入出力（画面のボタンとメニューバーで共有する）。
///
/// どれもキーボードには書かない。変更は下書きに載るだけで、書き込みは［適用］から。
library;

import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ipc/messages.dart';
import '../../data/keymap_files.dart';
import '../../shared/widgets/app_popup_menu_item.dart';
import 'keymap_controller.dart';
import 'keymap_draft.dart';
import 'keymap_yaml.dart';

/// レイヤーの操作。
enum LayerOp { copy, swap }

/// [LayerMenuButton] の項目。
enum _LayerMenu { copy, swap, import, export }

/// レイヤータブの右の「レイヤーの操作」ボタン。
class LayerMenuButton extends ConsumerWidget {
  const LayerMenuButton({super.key, required this.onDone});

  /// 操作が終わったとき（ショートカット用のフォーカスを戻す）。
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (editable, layers) = ref.watch(
      keymapControllerProvider.select((s) => (s.editable, s.draft?.base.layers ?? 0)),
    );
    return PopupMenuButton<_LayerMenu>(
      key: const ValueKey('keymap-layer-menu'),
      tooltip: editable ? 'レイヤーの操作' : '今は編集できません',
      enabled: editable,
      icon: const Icon(Icons.more_vert_rounded),
      padding: EdgeInsets.zero,
      onSelected: (value) async {
        await switch (value) {
          _LayerMenu.copy => showLayerDialog(context, ref, LayerOp.copy),
          _LayerMenu.swap => showLayerDialog(context, ref, LayerOp.swap),
          _LayerMenu.import => importKeymapFile(context, ref),
          _LayerMenu.export => exportKeymapFile(context, ref),
        };
        if (context.mounted) onDone();
      },
      itemBuilder: (_) => [
        if (layers > 1) ...const [
          AppPopupMenuItem(value: _LayerMenu.copy, child: Text('このレイヤーを別のレイヤーにコピー…')),
          AppPopupMenuItem(value: _LayerMenu.swap, child: Text('このレイヤーを別のレイヤーと入れ替え…')),
          PopupMenuDivider(),
        ],
        const AppPopupMenuItem(value: _LayerMenu.import, child: Text('キーマップを読み込む…')),
        const AppPopupMenuItem(value: _LayerMenu.export, child: Text('キーマップを書き出す…')),
      ],
    );
  }
}

/// 相手のレイヤーを選んで、表示中のレイヤーを複製する・入れ替える。
Future<void> showLayerDialog(BuildContext context, WidgetRef ref, LayerOp op) async {
  final st = ref.read(keymapControllerProvider);
  final data = st.data;
  if (!st.editable || data == null) return;
  final from = st.layer;
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context);

  final to = await showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: Icon(op == LayerOp.copy ? Icons.content_copy_rounded : Icons.swap_horiz_rounded),
      title: Text(op == LayerOp.copy ? 'レイヤー $from をコピー' : 'レイヤー $from を入れ替え'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                op == LayerOp.copy
                    ? 'レイヤー $from の内容（未適用の変更を含む）を、選んだレイヤーに上書きします。'
                    : 'レイヤー $from と選んだレイヤーの内容（未適用の変更を含む）を交換します。',
              ),
              const SizedBox(height: 8),
              const Text('［適用］するまでキーボードには書きません。MO(n) などのレイヤー番号は書き換えません。'),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var i = 0; i < data.layers; i++)
                    if (i != from)
                      FilledButton.tonal(
                        key: ValueKey('layer-target-$i'),
                        onPressed: () => Navigator.pop(ctx, i),
                        child: Text('レイヤー $i'),
                      ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('キャンセル'))],
    ),
  );
  if (to == null) return;

  // ダイアログを開いている間に状態が変わることがあるので、今の下書きから作る
  final draft = container.read(keymapControllerProvider).draft;
  if (draft == null || from >= draft.base.layers || to >= draft.base.layers) return;
  final values = op == LayerOp.copy ? draft.copyLayerValues(from, to) : draft.swapLayerValues(from, to);
  final what = op == LayerOp.copy ? 'レイヤー $from をレイヤー $to にコピーしました' : 'レイヤー $from と $to を入れ替えました';
  final boot = values.skippedBoot == 0 ? '' : '。Boot キーが動く ${values.skippedBoot} か所は、書き込めないので変えていません';
  _putValues(messenger, container, values.values, (n) => n == 0 ? '変わるキーはありません$boot' : '$what（$n キー）$boot');
}

/// YAML ファイルを選び、今の実機との差を1操作として下書きに載せる。
Future<void> importKeymapFile(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context);
  final files = container.read(keymapFilesProvider);
  try {
    final picked = await files.pickKeymap();
    if (picked == null) return;
    // 読み込んでから外（Vial など）で変わっていることがあるので、比べる前に実機を読み直す
    final ctrl = container.read(keymapControllerProvider.notifier);
    await ctrl.load();
    final st = container.read(keymapControllerProvider);
    final data = st.data;
    if (!st.editable || data == null) throw const KeymapFileException('今は編集できないため、読み込みませんでした');
    if (st.error != null) throw KeymapFileException('キーボードを読めないため、読み込みませんでした: ${st.error}');
    if (st.conflicts.isNotEmpty) {
      throw const KeymapFileException('下書きしたキーが外で変わっています。どちらを残すか選んでから、もう一度読み込んでください');
    }
    final values = parseKeymapYaml(picked.text, data);
    _putValues(
      messenger,
      container,
      values,
      (n) => n == 0 ? '${picked.name} は今の内容と同じです' : '${picked.name} を下書きに読み込みました（$n キー）',
    );
  } on Exception catch (e) {
    if (context.mounted) await _showError(context, 'キーマップを読み込めません', '$e');
  }
}

/// 今の実機の内容を YAML ファイルに書き出す（未適用の下書きは含まない）。
Future<void> exportKeymapFile(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context);
  final files = container.read(keymapFilesProvider);
  try {
    final data = await container.read(keymapControllerProvider.notifier).readDevice();
    final name = await files.saveKeymap(suggestedName: 'keymap.yaml', text: exportKeymapYaml(data));
    if (name == null) return;
    final pending = container.read(keymapControllerProvider).draft?.count ?? 0;
    final note = pending == 0 ? '' : '。未適用の $pending キーは含まれていません（今のキーボードの内容です）';
    // ［元に戻す］付きのトーストが残っていても、すぐ見せる
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text('$name に書き出しました$note')));
  } on IpcError catch (e) {
    if (context.mounted) await _showError(context, 'キーマップを書き出せません', e.message);
  } on Exception catch (e) {
    if (context.mounted) await _showError(context, 'キーマップを書き出せません', '$e');
  }
}

/// [values] を下書きに載せ、［元に戻す］付きのトーストを出す。
void _putValues(
  ScaffoldMessengerState messenger,
  ProviderContainer container,
  Map<DraftKey, int> values,
  String Function(int changed) message,
) {
  final result = container.read(keymapControllerProvider.notifier).editMany(values);
  messenger.hideCurrentSnackBar();
  if (result == null) {
    messenger.showSnackBar(const SnackBar(content: Text('今は編集できません')));
    return;
  }
  messenger.showSnackBar(
    SnackBar(
      content: Text(message(result.changed)),
      persist: false,
      action: result.changed == 0
          ? null
          : SnackBarAction(
              label: '元に戻す',
              onPressed: () {
                final failure = container.read(keymapControllerProvider.notifier).undoBatch(result.after);
                if (failure != null) messenger.showSnackBar(SnackBar(content: Text(failure)));
              },
            ),
    ),
  );
}

Future<void> _showError(BuildContext context, String title, String message) => showDialog<void>(
  context: context,
  builder: (ctx) => AlertDialog(
    icon: const Icon(Icons.error_outline_rounded),
    title: Text(title),
    content: SizedBox(width: 420, child: SingleChildScrollView(child: Text(message))),
    actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('閉じる'))],
  ),
);
