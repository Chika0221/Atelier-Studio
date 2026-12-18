import 'package:material_ui/material_ui.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../app/motion.dart';
import '../../app/theme.dart';
import '../../core/ipc/messages.dart';
import '../../core/keyboard/keycodes.dart';
import '../../data/keyboard_repository.dart';
import '../home/connection_status.dart';
import 'keycode_picker.dart';
import 'keymap_controller.dart';
import 'widgets/keyboard_view.dart';

/// ③ キーマップ画面: レイヤーごとの配列図、キーを選んでキーコードを選び、1キー書き込む。
class KeymapPage extends StatelessWidget {
  const KeymapPage({super.key});

  @override
  Widget build(BuildContext context) => const ConnectionGate(child: _KeymapBody());
}

class _KeymapBody extends ConsumerWidget {
  const _KeymapBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(keymapControllerProvider);
    final ctrl = ref.read(keymapControllerProvider.notifier);
    final kb = ref.watch(keyboardStatusProvider)?.keyboard;
    final data = st.data;

    if (data == null) {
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(keyboard: kb, data: data, state: st, onReload: ctrl.load),
          const SizedBox(height: 12),
          _LayerSelector(layers: data.layers, selected: st.layer, onSelected: ctrl.selectLayer),
          const SizedBox(height: 12),
          Expanded(
            flex: 5,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: KeyboardView(
                  data: data,
                  layer: st.layer,
                  selected: st.selected,
                  enabled: !st.writing,
                  onSelect: (p) => ctrl.select(st.selected == p ? null : p),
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
                  : _EditorPanel(key: const ValueKey('editor'), state: st, table: table),
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.keyboard, required this.data, required this.state, required this.onReload});

  final KeyboardInfo? keyboard;
  final KeymapData data;
  final KeymapViewState state;
  final VoidCallback onReload;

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
        if (state.loading || state.writing)
          const Padding(
            padding: EdgeInsets.only(right: 8),
            child: LoadingIndicator(constraints: BoxConstraints.tightFor(width: 40, height: 40)),
          ),
        IconButton.filledTonal(
          tooltip: 'キーボードから読み直す',
          onPressed: state.loading || state.writing ? null : onReload,
          icon: const Icon(Icons.refresh_rounded),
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
            Text(
              '書き込みは1キーずつ。書く前と後にキーボードから読み直して確かめます',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _EditorPanel extends ConsumerWidget {
  const _EditorPanel({super.key, required this.state, required this.table});

  final KeymapViewState state;
  final KeycodeTable table;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final sel = state.selected!;
    final current = state.selectedKeycode!;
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
                enabled: !state.writing,
                onPick: (entry) => _confirmAndWrite(context, ref, entry, current),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmAndWrite(BuildContext context, WidgetRef ref, KeycodeEntry entry, int current) async {
    final sel = state.selected!;
    final messenger = ScaffoldMessenger.of(context);
    final iconColor = Theme.of(context).colorScheme.inversePrimary;
    if (entry.code == current) {
      messenger.showSnackBar(const SnackBar(content: Text('既に同じキーコードです')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.save_as_rounded),
        title: const Text('キーボードに書き込みますか？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('レイヤー ${state.layer} の (${sel.row}, ${sel.col}) を書き換えます。EEPROM に保存され、すぐに効きます。'),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Column(
                  children: [KeyCapPreview(label: table.describe(current)), Text(table.qmkName(current))],
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Icon(Icons.arrow_forward_rounded),
                ),
                Column(
                  children: [
                    KeyCapPreview(label: KeycodeLabel(entry.label), highlighted: true),
                    Text(entry.qmkId),
                  ],
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('やめる')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('書き込む')),
        ],
      ),
    );
    if (ok != true) return;
    final outcome = await ref.read(keymapControllerProvider.notifier).write(entry.code);
    messenger.showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              outcome.ok ? Icons.check_circle_rounded : Icons.error_rounded,
              color: iconColor,
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(outcome.message)),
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
