import '../../core/ipc/messages.dart';
import '../../core/keyboard/keycodes.dart';

/// 適用済みの履歴の線と現在地（ipc.md §4.17 の result を GUI で辿りやすくしたもの）。
///
/// 位置（position）は ipc.md「現在地」と同じ: `0` は一番古い項目より前、それ以外は項目の `id`（その項目の後）。
class HistoryTimeline {
  const HistoryTimeline({required this.cursor, required this.entries});

  factory HistoryTimeline.from(HistoryListResult r) => HistoryTimeline(cursor: r.cursor, entries: r.entries);

  /// 現在地（実機が今この位置の状態のはず）。
  final int cursor;

  /// 古い順。
  final List<HistorySummary> entries;

  bool get isEmpty => entries.isEmpty;

  int _index(int id) => entries.indexWhere((e) => e.id == id);

  /// その位置があるか。
  bool hasPosition(int pos) => pos == 0 ? entries.isNotEmpty : _index(pos) >= 0;

  HistorySummary? entry(int id) {
    final i = _index(id);
    return i < 0 ? null : entries[i];
  }

  /// `pos` の1つ前の位置。`pos` が `0`・無い位置なら `null`。
  int? prevOf(int pos) {
    if (pos == 0) return null;
    final i = _index(pos);
    if (i < 0) return null;
    return i == 0 ? 0 : entries[i - 1].id;
  }

  /// `pos` の1つ後の位置。無ければ `null`。
  int? nextOf(int pos) {
    final i = pos == 0 ? 0 : _index(pos) + 1;
    if (pos != 0 && i == 0) return null; // 無い位置
    return i < entries.length ? entries[i].id : null;
  }

  /// `pos` から1つ戻すときに取り消す項目（`pos` の項目）。
  HistorySummary? undoEntryFrom(int pos) => pos == 0 ? null : entry(pos);

  /// `pos` から1つ進めるときにやり直す項目（次の項目）。
  HistorySummary? redoEntryFrom(int pos) {
    final next = nextOf(pos);
    return next == null ? null : entry(next);
  }

  /// Redo 側（現在地より後ろ）の項目か。
  bool isRedoSide(int id) {
    final i = _index(id);
    if (i < 0) return false;
    return cursor == 0 || i > _index(cursor);
  }
}

/// 変わったキー1個の説明（例「L2 R1C4 KC_F → KC_MS_BTN1」）。`reverse` なら戻す向き（after → before）。
String describeKeyDiff(KeyDiff d, KeycodeTable table, {bool reverse = false}) {
  final (from, to) = reverse ? (d.after, d.before) : (d.before, d.after);
  return 'L${d.layer} R${d.row}C${d.col} ${table.qmkName(from)} → ${table.qmkName(to)}';
}

/// 履歴1件の説明。1キーならキーコード名で、複数なら「3 キー（L0, L2）」。外部変更は頭に「外部変更 」。
String describeHistory(HistorySummary e, KeycodeTable table, {bool reverse = false}) {
  final String body;
  if (e.changedCount == 1 && e.changes.isNotEmpty) {
    body = describeKeyDiff(e.changes.first, table, reverse: reverse);
  } else if (e.changes.isEmpty) {
    body = e.summary;
  } else {
    final layers = {for (final c in e.changes) c.layer}.toList()..sort();
    body = '${e.changedCount} キー（${layers.map((l) => 'L$l').join(', ')}）';
  }
  return e.source == HistorySource.external ? '外部変更 $body' : body;
}

/// 出どころの名前。
String historySourceLabel(String source) => switch (source) {
  HistorySource.gui => 'GUI',
  HistorySource.cli => 'CLI',
  HistorySource.agent => 'エージェント',
  HistorySource.external => '外部',
  HistorySource.trial => '試し打ち',
  _ => source,
};

/// 時刻の表示（今日なら `21:04`、それ以外は `12/18 21:04`）。読めなければそのまま。
String formatHistoryTime(String at, DateTime now) {
  final t = DateTime.tryParse(at)?.toLocal();
  if (t == null) return at;
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  final today = t.year == now.year && t.month == now.month && t.day == now.day;
  return today ? hm : '${t.month}/${t.day} $hm';
}

/// 2つの状態の違うキー（layer → row → col の順）。形が違えば重なる範囲だけ。
List<KeyDiff> diffStates(KeymapState before, KeymapState after) => [
  for (var l = 0; l < before.layers && l < after.layers; l++)
    for (var r = 0; r < before.rows && r < after.rows; r++)
      for (var c = 0; c < before.cols && c < after.cols; c++)
        if (before.keycodeAt(l, r, c) != after.keycodeAt(l, r, c))
          KeyDiff(layer: l, row: r, col: c, before: before.keycodeAt(l, r, c), after: after.keycodeAt(l, r, c)),
];
