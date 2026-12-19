import '../../core/ipc/messages.dart';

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
/// 変更しない（immutable）クラス。操作はすべて新しい [KeymapDraft] を返す（Riverpod の state にそのまま載せられる）。
class KeymapDraft {
  KeymapDraft(this.base) : entries = const {}, _undo = const [], _redo = const [];

  KeymapDraft._(this.base, this.entries, this._undo, this._redo);

  /// 下書きの土台にしている実機のキーマップ。
  final KeymapData base;

  /// base と違うキーだけ。
  final Map<DraftKey, int> entries;

  /// 各操作の**前**の entries。
  final List<Map<DraftKey, int>> _undo;

  /// Undo で戻した操作の**後**の entries。
  final List<Map<DraftKey, int>> _redo;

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
  KeymapDraft edit(DraftKey key, int keycode) {
    if (!_valid(base, key) || valueAt(key.layer, key.row, key.col) == keycode) return this;
    final next = Map.of(entries);
    if (base.keycodeAt(key.layer, key.row, key.col) == keycode) {
      next.remove(key);
    } else {
      next[key] = keycode;
    }
    return KeymapDraft._(base, Map.unmodifiable(next), [..._undo, entries], const []);
  }

  /// 1操作戻す。戻せる操作が無ければ `null`（呼び出し側が「適用済みの履歴へ続ける」などを決める）。
  KeymapDraft? undo() {
    if (_undo.isEmpty) return null;
    final prev = _normalize(base, _undo.last);
    return KeymapDraft._(base, prev, _undo.sublist(0, _undo.length - 1), [..._redo, entries]);
  }

  /// 1操作やり直す。やり直せる操作が無ければ `null`。
  KeymapDraft? redo() {
    if (_redo.isEmpty) return null;
    final next = _normalize(base, _redo.last);
    return KeymapDraft._(base, next, [..._undo, entries], _redo.sublist(0, _redo.length - 1));
  }

  /// 下書きを捨てる（Undo / Redo も消す）。
  KeymapDraft discard() => KeymapDraft(base);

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
    return RebaseResult(KeymapDraft._(newBase, Map.unmodifiable(next), _undo, _redo), conflicts);
  }

  /// [rebase] で聞いたキーの答えを入れる。`keepDraft` が false なら実機の値にする（下書きから消す）。
  /// 答えは操作として積まない（Undo で戻す対象ではない）。
  KeymapDraft resolve(Iterable<DraftKey> keys, {required bool keepDraft}) {
    if (keepDraft) return this;
    final next = Map.of(entries)..removeWhere((k, _) => keys.contains(k));
    return KeymapDraft._(base, Map.unmodifiable(next), _undo, _redo);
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
