import 'package:material_ui/material_ui.dart';

import '../../../app/motion.dart';
import '../../../app/theme.dart';
import '../../../core/ipc/messages.dart';
import '../../../core/keyboard/keycodes.dart';
import '../keymap_history.dart';

/// 履歴パネル（上位仕様 7.3.2「履歴パネル」）。キーマップ画面の右側に畳んで置く。
///
/// 上から古い順に並べ、現在地に ▶ を付ける。現在地より後ろ（Redo 側）は区切りの下に薄く出す。
/// 行にホバーすると [onHover] でその項目を知らせ（配列図に重ねて表示する）、クリックでその時点を下書きとして開く。
/// 一番上の「最初の状態」は位置 `0`（一番古い項目より前）。
class HistoryPanel extends StatelessWidget {
  const HistoryPanel({
    super.key,
    required this.timeline,
    required this.supported,
    required this.table,
    required this.openedAt,
    required this.onOpen,
    required this.onHover,
    required this.onClose,
    this.enabled = true,
    this.embedded = false,
    this.now,
  });

  /// 読めるまでは `null`。
  final HistoryTimeline? timeline;

  /// デーモンが履歴に対応しているか。
  final bool supported;
  final KeycodeTable table;

  /// 下書きとして開いている位置（開いていなければ `null`）。
  final int? openedAt;
  final ValueChanged<int> onOpen;
  final ValueChanged<HistorySummary?> onHover;
  final VoidCallback onClose;
  final bool enabled;

  /// true なら Card と見出しを付けず、一覧だけ返す（キーマップ画面の右の部分のタブに入れる）。
  final bool embedded;

  /// 時刻の表示に使う「今」（テスト用）。
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final t = timeline;

    final Widget body;
    if (!supported) {
      body = _Message(icon: Icons.history_toggle_off_rounded, text: 'このデーモンは履歴に対応していません。デーモンを更新してください');
    } else if (t == null) {
      body = const _Message(icon: Icons.hourglass_empty_rounded, text: '読み込んでいます…');
    } else if (t.isEmpty) {
      body = const _Message(icon: Icons.history_rounded, text: 'まだ適用した変更はありません。［適用］するとここに残り、Ctrl+Z で戻せます');
    } else {
      body = _list(context, t);
    }

    if (embedded) return body;

    return Card(
      color: scheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 4, 4),
            child: Row(
              children: [
                Icon(Icons.history_rounded, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(child: Text('履歴', style: text.titleMedium)),
                IconButton(tooltip: '履歴パネルを閉じる', onPressed: onClose, icon: const Icon(Icons.close_rounded)),
              ],
            ),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }

  Widget _list(BuildContext context, HistoryTimeline t) {
    final now = this.now ?? DateTime.now();
    final rows = <Widget>[
      _HistoryRow(
        key: const ValueKey('history-0'),
        time: '',
        icon: Icons.flag_rounded,
        iconTooltip: '最初の状態',
        label: '最初の状態',
        tooltip: '一番古い項目より前の状態',
        current: t.cursor == 0,
        opened: openedAt == 0,
        redo: false,
        enabled: enabled,
        onTap: () => onOpen(0),
        onHover: (_) => onHover(null),
      ),
      if (t.cursor == 0) const _RedoDivider(),
      for (final e in t.entries) ...[
        _HistoryRow(
          key: ValueKey('history-${e.id}'),
          time: formatHistoryTime(e.at, now),
          icon: sourceIcon(e.source),
          iconTooltip: historySourceLabel(e.source),
          label: describeHistory(e, table),
          tooltip: '${historySourceLabel(e.source)}: ${e.summary}',
          approval: e.approval,
          current: e.id == t.cursor,
          opened: e.id == openedAt,
          redo: t.isRedoSide(e.id),
          enabled: enabled,
          onTap: () => onOpen(e.id),
          onHover: (inside) => onHover(inside ? e : null),
        ),
        if (e.id == t.cursor && e != t.entries.last) const _RedoDivider(),
      ],
    ];
    // 新しいものが下に来るので、下端から見せる（reverse の ListView に逆順で渡す）。
    // 項目が少ないときは上に詰める
    return Align(
      alignment: Alignment.topCenter,
      child: ListView(
        reverse: true,
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        children: rows.reversed.toList(),
      ),
    );
  }
}

/// 出どころのアイコン（🖱 GUI / ⌨ CLI / 🤖 エージェント / 🔌 外部 / ⏱ 試し打ち）。
IconData sourceIcon(String source) => switch (source) {
  HistorySource.gui => Icons.mouse_rounded,
  HistorySource.cli => Icons.terminal_rounded,
  HistorySource.agent => Icons.smart_toy_rounded,
  HistorySource.external => Icons.power_rounded,
  HistorySource.trial => Icons.timer_rounded,
  _ => Icons.help_outline_rounded,
};

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    super.key,
    required this.time,
    required this.icon,
    required this.iconTooltip,
    required this.label,
    required this.tooltip,
    required this.current,
    required this.opened,
    required this.redo,
    required this.enabled,
    required this.onTap,
    required this.onHover,
    this.approval,
  });

  final String time;
  final IconData icon;
  final String iconTooltip;
  final String label;
  final String tooltip;
  final String? approval;
  final bool current;
  final bool opened;
  final bool redo;
  final bool enabled;
  final VoidCallback onTap;
  final ValueChanged<bool> onHover;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final fg = current ? scheme.onSecondaryContainer : scheme.onSurface;
    final sub = current ? scheme.onSecondaryContainer : scheme.onSurfaceVariant;
    final effects = SpringMotion.defaultEffects;

    final row = AnimatedContainer(
      duration: effects.durationOf(context),
      curve: effects.curve,
      margin: const EdgeInsets.symmetric(vertical: 2),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        color: current ? scheme.secondaryContainer : Colors.transparent,
        borderRadius: AppShapes.large,
        border: opened ? Border.all(color: scheme.primary, width: 2) : null,
      ),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            child: current
                ? Semantics(
                    label: '現在地',
                    child: Icon(Icons.play_arrow_rounded, size: 18, color: fg),
                  )
                : null,
          ),
          SizedBox(
            width: 40,
            child: Text(
              time,
              style: text.labelSmall?.copyWith(color: sub, fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
          Tooltip(
            message: iconTooltip,
            child: Icon(icon, size: 18, color: sub),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium?.copyWith(color: fg, fontWeight: current ? FontWeight.w700 : null),
                ),
                if (approval != null) Text('承認済 #$approval', style: text.labelSmall?.copyWith(color: scheme.tertiary)),
              ],
            ),
          ),
        ],
      ),
    );

    return Opacity(
      opacity: redo ? 0.55 : 1,
      child: MouseRegion(
        onEnter: (_) => onHover(true),
        onExit: (_) => onHover(false),
        child: Tooltip(
          message: '$tooltip\nクリックでこの時点を下書きとして開く',
          waitDuration: const Duration(milliseconds: 600),
          child: Material(
            color: Colors.transparent,
            child: InkWell(borderRadius: AppShapes.large, onTap: enabled ? onTap : null, child: row),
          ),
        ),
      ),
    );
  }
}

/// 「ここから下は Redo 側」の区切り（破線）。
class _RedoDivider extends StatelessWidget {
  const _RedoDivider();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget dash() => Expanded(
      child: CustomPaint(size: const Size.fromHeight(1), painter: _DashPainter(scheme.outline)),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      child: Row(
        children: [
          dash(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              'ここから下は Redo 側',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          dash(),
        ],
      ),
    );
  }
}

class _DashPainter extends CustomPainter {
  const _DashPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 6) {
      canvas.drawLine(Offset(x, size.height / 2), Offset(x + 3, size.height / 2), paint);
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) => old.color != color;
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 32, color: scheme.onSurfaceVariant),
          const SizedBox(height: 8),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
