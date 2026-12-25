import '../../core/ipc/messages.dart';
import '../../core/keyboard/keycodes.dart';

/// 下書きのキーの位置。
typedef DraftKey = ({int layer, int row, int col});

/// 実機（[KeymapDraft.base]）が外で変わり、しかも下書きしたキーだったもの。どちらを残すかユーザーに聞く。
class DraftConflict {
  const DraftConflict({required this.key, required this.draft, required this.oldBase, required this.newBase});

  final DraftKey key;

  /// 下書きの値。
  final int draft;

  /// 下書きを始めたときの実機の値。
  final int oldBase;

  /// 今の実機の値。
  final int newBase;
}

/// レイヤーの複製・入れ替えで置く値と、`QK_BOOT` のために変えなかったキー位置の数。
typedef LayerValues = ({Map<DraftKey, int> values, int skippedBoot});

/// [KeymapDraft.rebase] の結果。
class RebaseResult {
  const RebaseResult(this.draft, this.conflicts);
  final KeymapDraft draft;

  /// 聞く必要があるキー。下書きの値はまだ残してある（[KeymapDraft.resolve] で決める）。
  final List<DraftConflict> conflicts;
}

/// キーマップの下書き（上位仕様 7.3.2「下書きと［適用］」）。
///
/// 実機の写しではなく、**読み込んだ実機（[base]）に対する差分**として持つ。base と同じ値になった
/// キーは差分から消す。Undo / Redo は「1操作 ＝ 1段」のスタックで、書き込みは起きない。
///
/// 適用済みの履歴を遡ったとき（[withHistoryJump]）は、その時点の状態と base の差を下書きにし、
/// どの位置を開いたか（[historyCursor]）を覚えておく。［適用］はそれを `history_goto` として送る。
///
/// 変更しない（immutable）クラス。操作はすべて新しい [KeymapDraft] を返す（Riverpod の state にそのまま載せられる）。
class KeymapDraft {
  KeymapDraft(this.base) : entries = const {}, _undo = const [], _redo = const [], historyCursor = null, _jump = null;

  KeymapDraft._(this.base, this.entries, this._undo, this._redo, this.historyCursor, this._jump);

  /// 下書きの土台にしている実機のキーマップ。
  final KeymapData base;

  /// base と違うキーだけ。
  final Map<DraftKey, int> entries;

  /// 各操作の**前**の entries。
  final List<Map<DraftKey, int>> _undo;

  /// Undo で戻した操作の**後**の entries。
  final List<Map<DraftKey, int>> _redo;

  /// 適用済みの履歴のどの位置を開いた下書きか（ipc.md「現在地」の位置）。開いていなければ `null`。
  final int? historyCursor;

  /// 開いたときの entries（その後に手で変えたかを見分ける）。
  final Map<DraftKey, int>? _jump;

  /// 履歴の時点を開いた下書きか。
  bool get isHistoryJump => historyCursor != null;

  /// 開いた時点の状態のまま（手で変えていない。変えて戻した場合も含む）か。
  bool get isPureJump {
    final j = _jump;
    if (historyCursor == null || j == null || j.length != entries.length) return false;
    return entries.entries.every((e) => j[e.key] == e.value);
  }

  /// ［適用］に付ける `history_goto`。手で変えていたら付けない（新しい1件になる）。
  int? get historyGoto => isPureJump ? historyCursor : null;

  int get count => entries.length;
  bool get isEmpty => entries.isEmpty;
  bool get isNotEmpty => entries.isNotEmpty;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// 表示する値（下書きがあればその値、無ければ実機の値）。
  int valueAt(int layer, int row, int col) =>
      entries[(layer: layer, row: row, col: col)] ?? base.keycodeAt(layer, row, col);

  /// 未適用のキーか。
  bool isPending(int layer, int row, int col) => entries.containsKey((layer: layer, row: row, col: col));

  /// 1キー置く（1操作）。表示中の値と同じなら何もしない。新しい操作なので Redo 側は捨てる。
  KeymapDraft edit(DraftKey key, int keycode) => editAll({key: keycode});

  /// 複数のキーをまとめて置く（全部で1操作。Undo 1回で戻る）。何も変わらなければ自分を返す。
  KeymapDraft editAll(Map<DraftKey, int> values) {
    final next = Map.of(entries);
    var changed = false;
    for (final MapEntry(:key, value: keycode) in values.entries) {
      if (!_valid(base, key) || valueAt(key.layer, key.row, key.col) == keycode) continue;
      changed = true;
      if (base.keycodeAt(key.layer, key.row, key.col) == keycode) {
        next.remove(key);
      } else {
        next[key] = keycode;
      }
    }
    if (!changed) return this;
    return KeymapDraft._(base, Map.unmodifiable(next), [..._undo, entries], const [], historyCursor, _jump);
  }

  /// レイヤー [from] の表示中の内容を [to] に上書きする値（[editAll] に渡す）。
  LayerValues copyLayerValues(int from, int to) => _layerValues((k) {
    return {(layer: to, row: k.row, col: k.col): valueAt(from, k.row, k.col)};
  });

  /// レイヤー [a] と [b] の表示中の内容を交換する値（[editAll] に渡す）。
  LayerValues swapLayerValues(int a, int b) => _layerValues((k) {
    return {
      (layer: a, row: k.row, col: k.col): valueAt(b, k.row, k.col),
      (layer: b, row: k.row, col: k.col): valueAt(a, k.row, k.col),
    };
  });

  /// 配列図のキー位置ごとに値を作る。`QK_BOOT` はデーモンが書き込みを拒むので、`QK_BOOT` が新しい場所に
  /// 移る位置は丸ごと（入れ替えなら両方のレイヤーとも）変えない。載せると［適用］全体が失敗するため。
  LayerValues _layerValues(Map<DraftKey, int> Function(LayoutKey k) at) {
    final boot = KeycodeTable(base.keycodeVersion).qkBoot;
    final values = <DraftKey, int>{};
    final skipped = <(int, int)>{};
    for (final k in base.layout.keys) {
      if (k.row >= base.rows || k.col >= base.cols) continue;
      final part = at(k);
      final blocked = part.entries.any(
        (e) =>
            e.value == boot &&
            valueAt(e.key.layer, k.row, k.col) != boot &&
            base.keycodeAt(e.key.layer, k.row, k.col) != boot,
      );
      if (blocked) {
        skipped.add((k.row, k.col));
      } else {
        values.addAll(part);
      }
    }
    return (values: values, skippedBoot: skipped.length);
  }

  /// 1操作戻す。戻せる操作が無ければ `null`（呼び出し側が「適用済みの履歴へ続ける」などを決める）。
  KeymapDraft? undo() {
    if (_undo.isEmpty) return null;
    final prev = _normalize(base, _undo.last);
    return KeymapDraft._(base, prev, _undo.sublist(0, _undo.length - 1), [..._redo, entries], historyCursor, _jump);
  }

  /// 1操作やり直す。やり直せる操作が無ければ `null`。
  KeymapDraft? redo() {
    if (_redo.isEmpty) return null;
    final next = _normalize(base, _redo.last);
    return KeymapDraft._(base, next, [..._undo, entries], _redo.sublist(0, _redo.length - 1), historyCursor, _jump);
  }

  /// 下書きを捨てる（Undo / Redo・開いた履歴の時点も消す）。
  KeymapDraft discard() => KeymapDraft(base);

  /// 適用済みの履歴の位置 `cursor` の状態 `target` を開く（上位仕様 7.3.2「戻した状態を下書きとして開く」）。
  ///
  /// target と base の差がそのまま下書きになる。配列図に無いキーは載せない。今の下書きと Undo / Redo は捨てる
  /// （履歴を辿る操作は下書きの操作として積まない。もう一度 Ctrl+Z を押すと、さらに前の時点を開く）。
  KeymapDraft withHistoryJump(int cursor, KeymapState target) {
    final next = <DraftKey, int>{};
    for (var l = 0; l < base.layers && l < target.layers; l++) {
      for (final k in base.layout.keys) {
        if (k.row >= base.rows || k.col >= base.cols || k.row >= target.rows || k.col >= target.cols) continue;
        final v = target.keycodeAt(l, k.row, k.col);
        if (v != base.keycodeAt(l, k.row, k.col)) next[(layer: l, row: k.row, col: k.col)] = v;
      }
    }
    final m = Map<DraftKey, int>.unmodifiable(next);
    return KeymapDraft._(base, m, const [], const [], cursor, m);
  }

  /// 開いた履歴の時点を忘れる（下書きはそのまま。その位置が履歴から消えたときなど）。
  KeymapDraft withoutHistoryJump() => KeymapDraft._(base, entries, _undo, _redo, null, null);

  /// ［適用］に渡す変更。`expected` は base の値。並びは layer → row → col。
  List<ApplyChange> toChanges() {
    final keys = entries.keys.toList()
      ..sort((a, b) {
        final l = a.layer.compareTo(b.layer);
        if (l != 0) return l;
        final r = a.row.compareTo(b.row);
        return r != 0 ? r : a.col.compareTo(b.col);
      });
    return [
      for (final k in keys)
        ApplyChange(
          layer: k.layer,
          row: k.row,
          col: k.col,
          keycode: entries[k]!,
          expected: base.keycodeAt(k.layer, k.row, k.col),
        ),
    ];
  }

  /// 新しい実機の上に載せ直す。
  ///
  /// - 新しい実機が下書きの値と同じになったキーは消す
  /// - 下書きしたキーの実機の値が外で変わっていたら（[detectConflicts] のとき）[RebaseResult.conflicts] に入れる。
  ///   下書きの値はひとまず残す
  /// - それ以外は黙って載せ直す。配列図から消えたキーは捨てる
  ///
  /// Undo / Redo は残す（戻したときに新しい base と同じ値は消える）。
  RebaseResult rebase(KeymapData newBase, {bool detectConflicts = true}) {
    final next = <DraftKey, int>{};
    final conflicts = <DraftConflict>[];
    for (final MapEntry(:key, :value) in entries.entries) {
      if (!_valid(newBase, key)) continue;
      final now = newBase.keycodeAt(key.layer, key.row, key.col);
      if (now == value) continue;
      next[key] = value;
      final old = _valid(base, key) ? base.keycodeAt(key.layer, key.row, key.col) : now;
      if (detectConflicts && old != now) {
        conflicts.add(DraftConflict(key: key, draft: value, oldBase: old, newBase: now));
      }
    }
    final jump = _jump == null ? null : _normalize(newBase, _jump);
    return RebaseResult(KeymapDraft._(newBase, Map.unmodifiable(next), _undo, _redo, historyCursor, jump), conflicts);
  }

  /// [rebase] で聞いたキーの答えを入れる。`keepDraft` が false なら実機の値にする（下書きから消す）。
  /// 答えは操作として積まない（Undo で戻す対象ではない）。
  KeymapDraft resolve(Iterable<DraftKey> keys, {required bool keepDraft}) {
    if (keepDraft) return this;
    final next = Map.of(entries)..removeWhere((k, _) => keys.contains(k));
    return KeymapDraft._(base, Map.unmodifiable(next), _undo, _redo, historyCursor, _jump);
  }

  static bool _valid(KeymapData d, DraftKey k) =>
      k.layer >= 0 &&
      k.layer < d.layers &&
      k.row >= 0 &&
      k.row < d.rows &&
      k.col >= 0 &&
      k.col < d.cols &&
      d.layout.keys.any((lk) => lk.row == k.row && lk.col == k.col);

  /// base と同じ値・配列図に無いキーを落とす。
  static Map<DraftKey, int> _normalize(KeymapData base, Map<DraftKey, int> m) => Map.unmodifiable({
    for (final MapEntry(:key, :value) in m.entries)
      if (_valid(base, key) && base.keycodeAt(key.layer, key.row, key.col) != value) key: value,
  });
}
