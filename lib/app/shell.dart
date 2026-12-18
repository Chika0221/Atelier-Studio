import 'package:material_ui/material_ui.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../data/daemon_connection.dart';
import '../data/keyboard_repository.dart';
import '../features/keymap/keymap_page.dart';
import '../features/settings/diagnostics/diagnostics_page.dart';
import '../shared/widgets/window_title_bar.dart';
import 'motion.dart';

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

  static const _pages = <Widget>[KeymapPage(), DiagnosticsPage()];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final conn = ref.watch(daemonConnectionProvider);
    final kb = ref.watch(keyboardStatusProvider);
    final spatial = SpringMotion.defaultSpatial;

    final (statusColor, statusText) = switch ((conn.phase, kb?.isConnected)) {
      (DaemonPhase.connected, true) => (scheme.primary, kb!.keyboard!.name),
      (DaemonPhase.connected, _) => (scheme.tertiary, 'キーボード未接続'),
      (DaemonPhase.connecting, _) => (scheme.outline, '接続中…'),
      _ => (scheme.error, 'デーモン未接続'),
    };

    return Scaffold(
      body: Column(
        children: [
          if (widget.showTitleBar)
            WindowTitleBar(
              title: 'Atelier Studio',
              trailing: Padding(
                padding: const EdgeInsets.only(right: 12),
                child: _StatusPill(color: statusColor, text: statusText),
              ),
            ),
          Expanded(
            child: Row(
              children: [
                NavigationRail(
                  selectedIndex: _index,
                  onDestinationSelected: (i) => setState(() => _index = i),
                  groupAlignment: -0.9,
                  destinations: const [
                    NavigationRailDestination(
                      icon: Icon(Icons.keyboard_outlined),
                      selectedIcon: Icon(Icons.keyboard_rounded),
                      label: Text('キーマップ'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.monitor_heart_outlined),
                      selectedIcon: Icon(Icons.monitor_heart_rounded),
                      label: Text('診断'),
                    ),
                  ],
                ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: spatial.duration,
                    switchInCurve: spatial.curve,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: ScaleTransition(scale: Tween(begin: 0.98, end: 1.0).animate(anim), child: child),
                    ),
                    child: KeyedSubtree(key: ValueKey(_index), child: _pages[_index]),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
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
      duration: effects.duration,
      curve: effects.curve,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: ShapeDecoration(color: scheme.surfaceContainerHighest, shape: const StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: effects.duration,
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Text(text, style: Theme.of(context).textTheme.labelMedium),
        ],
      ),
    );
  }
}
