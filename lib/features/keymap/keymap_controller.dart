import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../core/ipc/messages.dart';
import '../../data/daemon_connection.dart';
import '../../data/keyboard_repository.dart';
import '../../data/keymap_repository.dart';
import '../home/connection_status.dart';
import 'keymap_draft.dart';
import 'keymap_history.dart';

/// 選択中のキー。
typedef KeyPos = ({int row, int col});

/// キーマップ画面の状態。
class KeymapViewState {
  const KeymapViewState({
    this.loading = false,
    this.draft,
    this.error,
    this.layer = 0,
    this.selected,
    this.applying = false,
    this.vialMode = false,
    this.conflicts = const [],
    this.history,
    this.historySupported = true,
    this.historyBusy = false,
    this.notice,
  });

  final bool loading;

  /// 読み込んだ実機（`draft.base`）と、その上の下書き。読めるまでは `null`。
  final KeymapDraft? draft;
  final String? error;
  final int layer;
  final KeyPos? selected;

  /// ［適用］の書き込み中。編集できない。
  final bool applying;

  /// Vialモード中（読み取り専用）。
  final bool vialMode;

  /// 実機が外で変わり、どちらを残すか聞く必要があるキー。
  final List<DraftConflict> conflicts;

  /// 適用済みの履歴（デーモンの `history.list`）。読めるまでは `null`。
  final HistoryTimeline? history;

  /// デーモンが履歴に対応しているか（古いデーモンは `unknown_method`）。
  final bool historySupported;

  /// 履歴の時点を問い合わせ中。
  final bool historyBusy;

  /// 画面に一度だけ出す知らせ（履歴を辿れなかった理由など）。
  final ({int seq, String message})? notice;

  /// 読み込んだ実機のキーマップ。
  KeymapData? get data => draft?.base;

  /// 下書きを編集できるか。
  bool get editable => draft != null && !applying && !vialMode;

  // 画面のボタンとメニューが同じ有効条件を使う。
  bool get canApply => editable && draft!.count > 0;
  bool get canDiscard => !applying && (draft?.count ?? 0) > 0;
  bool get canUndo => editable && !historyBusy && (draft!.canUndo || historyUndoEntry != null);
  bool get canRedo => editable && !historyBusy && (draft!.canRedo || historyRedoEntry != null);
  bool get canReload => !loading && !applying && !vialMode;

  /// 履歴を辿る起点（開いている時点、無ければ現在地）。
  int? get historyFrom => draft?.historyCursor ?? history?.cursor;

  /// 下書きの Undo が尽きたとき、適用済みの履歴へ続けて戻れるか。
  ///
  /// 下書きが空か、開いた時点のままのときだけ（手で変えた下書きを黙って捨てないため）。
  bool get canHistoryUndo {
    final d = draft, h = history, from = historyFrom;
    if (d == null || h == null || from == null || d.canUndo) return false;
    if (!(d.isEmpty || d.isPureJump)) return false;
    return h.prevOf(from) != null;
  }

  /// 下書きの Redo が尽きたとき、適用済みの履歴へ続けて進めるか（手で変えていないときだけ）。
  bool get canHistoryRedo {
    final d = draft, h = history, from = historyFrom;
    if (d == null || h == null || from == null || d.canRedo || d.canUndo) return false;
    if (!(d.isEmpty || d.isPureJump)) return false;
    return h.nextOf(from) != null;
  }

  /// Ctrl+Z で取り消す履歴の項目（下書きの Undo が先なら `null`）。
  HistorySummary? get historyUndoEntry => canHistoryUndo ? history!.undoEntryFrom(historyFrom!) : null;

  /// Ctrl+Shift+Z でやり直す履歴の項目（下書きの Redo が先なら `null`）。
  HistorySummary? get historyRedoEntry => canHistoryRedo ? history!.redoEntryFrom(historyFrom!) : null;

  /// 選択中のキーの表示値（下書きがあればその値）。
  int? get selectedKeycode {
    final d = draft, s = selected;
    if (d == null || s == null) return null;
    return d.valueAt(layer, s.row, s.col);
  }

  /// 選択中のキーの実機の値。
  int? get selectedBaseKeycode {
    final d = draft, s = selected;
    if (d == null || s == null) return null;
    return d.base.keycodeAt(layer, s.row, s.col);
  }

  KeymapViewState copyWith({
    bool? loading,
    KeymapDraft? draft,
    String? error,
    bool clearError = false,
    int? layer,
    KeyPos? selected,
    bool clearSelected = false,
    bool? applying,
    bool? vialMode,
    List<DraftConflict>? conflicts,
    HistoryTimeline? history,
    bool? historySupported,
    bool? historyBusy,
    ({int seq, String message})? notice,
  }) => KeymapViewState(
    loading: loading ?? this.loading,
    draft: draft ?? this.draft,
    error: clearError ? null : (error ?? this.error),
    layer: layer ?? this.layer,
    selected: clearSelected ? null : (selected ?? this.selected),
    applying: applying ?? this.applying,
    vialMode: vialMode ?? this.vialMode,
    conflicts: conflicts ?? this.conflicts,
    history: history ?? this.history,
    historySupported: historySupported ?? this.historySupported,
    historyBusy: historyBusy ?? this.historyBusy,
    notice: notice ?? this.notice,
  );
}

/// ［適用］の結果（画面にスナックバーで出す）。
class ApplyOutcome {
  const ApplyOutcome({required this.ok, required this.message});
  final bool ok;
  final String message;
}

/// 破棄・置き換えの前の下書き。［元に戻す］で [KeymapController.restoreDraft] に渡す。
///
/// どのキーボードの下書きか（[uid]）も覚えておき、別のキーボードには戻さない。
class KeymapDraftSnapshot {
  const KeymapDraftSnapshot._(this.draft, this.uid);

  final KeymapDraft draft;
  final String? uid;
}

/// キーマップ画面の状態を持つ。正はキーボードの EEPROM なので、
/// 繋がったとき・Vialモードを抜けたとき・書き込みが食い違ったときに読み直す（上位仕様 6.3）。
///
/// 編集は下書き（[KeymapDraft]）に溜め、［適用］（[apply]）でまとめて書く（上位仕様 7.3.2）。
///
/// **キーボードが抜けても下書きは消さない**。メモリに残し、同じ UID のキーボードが繋がり直したら
/// 読み直した実機の上に載せ直す（[KeymapDraft.rebase]）。別の UID なら捨てる。
/// そのため UID の変化は `ref.watch` で作り直さず、`ref.listen` で受けて自分で扱う。
class KeymapController extends Notifier<KeymapViewState> {
  StreamSubscription<IpcEvent>? _sub;
  DaemonApi? _api;

  /// 今繋がっているキーボードの UID（抜けている間は `null`）。
  String? _uid;

  /// 下書きが属するキーボードの UID（抜けても残す）。
  String? _draftUid;

  /// 履歴の項目の変わったキー全部（ホバーの重ね表示用。id → キー）。
  final _diffCache = <int, List<KeyDiff>>{};
  var _noticeSeq = 0;

  static String? _uidOf(KeyboardStatus? s) => s != null && s.isConnected ? s.keyboard!.keyboardUid : null;

  @override
  KeymapViewState build() {
    ref.onDispose(() => _sub?.cancel());
    ref.listen(daemonConnectionProvider.select((s) => s.api), (_, api) => _attach(api));
    ref.listen(keyboardStatusProvider.select(_uidOf), (_, uid) => _onKeyboard(uid));
    _attach(ref.read(daemonConnectionProvider).api);
    _uid = _draftUid = _uidOf(ref.read(keyboardStatusProvider));
    if (_api == null || _uid == null) return const KeymapViewState();
    scheduleMicrotask(_reload);
    return const KeymapViewState(loading: true);
  }

  void _attach(DaemonApi? api) {
    _sub?.cancel();
    _api = api;
    _sub = api?.events.listen(_onEvent);
  }

  /// 繋がっているキーボードが変わったとき。
  void _onKeyboard(String? uid) {
    _uid = uid;
    if (uid == null) {
      // 抜けた（通信エラーを含む）: 下書きはメモリに残す
      if (state.loading) state = state.copyWith(loading: false);
      return;
    }
    if (uid != _draftUid) {
      // 別のキーボード: 下書きと履歴を捨てて読み直す
      _draftUid = uid;
      _diffCache.clear();
      state = const KeymapViewState(loading: true);
    } else {
      // 同じキーボードが繋がり直した: 読み直した実機の上に下書きを載せ直す（load の中で rebase）
      state = state.copyWith(loading: true, clearError: true);
    }
    scheduleMicrotask(_reload);
  }

  Future<void> _reload() async {
    final api = _api;
    if (api == null) return;
    await _fetchVialMode(api);
    await load();
    await refreshHistory();
  }

  KeymapRepository? get _repo {
    final api = _api;
    return api == null ? null : KeymapRepository(api);
  }

  void _notify(String message) => state = state.copyWith(notice: (seq: ++_noticeSeq, message: message));

  Future<void> _fetchVialMode(DaemonApi api) async {
    try {
      final r = await api.request(IpcMethods.vialModeGet);
      state = state.copyWith(vialMode: VialMode.fromJson((r as Map).cast()).active);
    } catch (_) {
      // 古いデーモン・切断。読み取り専用にはしない（書き込みはデーモン側でも弾かれる）
    }
  }

  void _onEvent(IpcEvent e) {
    switch (e) {
      case KeymapChangedEvent(:final change):
        final d = state.draft;
        if (d == null) return;
        final base = d.base;
        if (change.layer >= base.layers || change.row >= base.rows || change.col >= base.cols) return;
        _rebase(base.withKey(change.layer, change.row, change.col, change.keycode));
      case VialModeChanged(:final mode):
        state = state.copyWith(vialMode: mode.active);
        if (!mode.active) unawaited(load());
      case HistoryChangedEvent(:final change):
        if (change.keyboardUid == _uid) unawaited(refreshHistory());
      default:
        break;
    }
  }

  /// 新しい実機の上に下書きを載せ直す。外で変わった下書きのキーは [KeymapViewState.conflicts] に足す。
  void _rebase(KeymapData newBase, {bool detectConflicts = true}) {
    final d = state.draft;
    if (d == null) {
      state = state.copyWith(draft: KeymapDraft(newBase));
      return;
    }
    final r = d.rebase(newBase, detectConflicts: detectConflicts);
    // まだ答えていない分は残し、同じキーは新しいほうで置き換える
    final keys = {for (final c in r.conflicts) c.key};
    final conflicts = [
      for (final c in state.conflicts)
        if (!keys.contains(c.key) && r.draft.isPending(c.key.layer, c.key.row, c.key.col)) c,
      ...r.conflicts,
    ];
    state = state.copyWith(draft: r.draft, conflicts: conflicts);
  }

  /// キーボードから読み直し、下書きを載せ直す。
  Future<void> load({bool detectConflicts = true}) async {
    final repo = _repo;
    if (repo == null || _uid == null) return;
    state = state.copyWith(loading: true, clearError: true);
    try {
      final data = await repo.fetch();
      final layer = state.layer < data.layers ? state.layer : 0;
      final sel = state.selected;
      final keepSel = sel != null && data.layout.keys.any((k) => k.row == sel.row && k.col == sel.col);
      _rebase(data, detectConflicts: detectConflicts);
      state = state.copyWith(loading: false, layer: layer, clearSelected: !keepSel);
    } on IpcError catch (e) {
      state = state.copyWith(loading: false, error: e.message);
    } catch (e) {
      state = state.copyWith(loading: false, error: '$e');
    }
  }

  void selectLayer(int layer) => state = state.copyWith(layer: layer);

  void select(KeyPos? pos) => state = pos == null ? state.copyWith(clearSelected: true) : state.copyWith(selected: pos);

  /// 選択中のキーに `keycode` を置く（下書きに入るだけ。書き込みは起きない）。
  void edit(int keycode) {
    final d = state.draft, sel = state.selected;
    if (!state.editable || d == null || sel == null) return;
    state = state.copyWith(draft: d.edit((layer: state.layer, row: sel.row, col: sel.col), keycode));
  }

  /// 複数のキーをまとめて下書きに置く（Undo 1回で戻る）。
  ///
  /// 変わったキー数と、置いた後の下書きを返す（［元に戻す］で [undoBatch] に渡す）。編集できないときは `null`。
  ({int changed, KeymapDraft after})? editMany(Map<DraftKey, int> values) {
    final d = state.draft;
    if (!state.editable || d == null) return null;
    final next = d.editAll(values);
    final changed = values.keys.where((k) {
      return next.valueAt(k.layer, k.row, k.col) != d.valueAt(k.layer, k.row, k.col);
    }).length;
    state = state.copyWith(draft: next);
    return (changed: changed, after: next);
  }

  /// [editMany] を取り消す。戻せたら `null`、戻さなかったときはその理由（画面に出す文）。
  ///
  /// その後に下書きが動いていたら戻さない（別の操作を取り消さないため）。
  String? undoBatch(KeymapDraft after) {
    if (!identical(state.draft, after)) return 'その後に下書きが変わったため、戻しませんでした。Ctrl+Z で順に戻せます';
    if (!state.editable) return '今は編集できないため、元に戻せませんでした';
    state = state.copyWith(draft: after.undo());
    return null;
  }

  /// 実機のキーマップを読み直して返す（ファイルへの書き出し用。画面の下書きには触れない）。
  Future<KeymapData> readDevice() {
    final repo = _repo;
    if (repo == null) throw const IpcError(IpcError.notConnected, 'キーボードが繋がっていません');
    return repo.fetch();
  }

  /// 下書きを1操作戻す。
  void undo() {
    final d = state.draft;
    if (!state.editable || d == null) return;
    final prev = d.undo();
    if (prev == null) {
      _onDraftUndoExhausted();
      return;
    }
    state = state.copyWith(draft: prev);
  }

  /// 下書きを1操作やり直す。尽きていたら適用済みの履歴へ続けて進む。
  void redo() {
    final d = state.draft;
    if (!state.editable || d == null) return;
    final next = d.redo();
    if (next == null) {
      _onDraftRedoExhausted();
      return;
    }
    state = state.copyWith(draft: next);
  }

  /// 下書きの Undo が尽きたときに呼ばれる。適用済みの履歴へ続けて遡る（上位仕様 7.3.2）。
  ///
  /// 1つ前の時点の状態を下書きとして開くだけで、書き込みは［適用］まで起きない。
  void _onDraftUndoExhausted() {
    if (!state.canHistoryUndo) return;
    unawaited(openHistory(state.history!.prevOf(state.historyFrom!)!));
  }

  /// 下書きの Redo が尽きたときに呼ばれる。適用済みの履歴の Redo 側へ続けて進む。
  void _onDraftRedoExhausted() {
    if (!state.canHistoryRedo) return;
    unawaited(openHistory(state.history!.nextOf(state.historyFrom!)!));
  }

  /// 履歴の一覧を取り直す。開いている時点が履歴から消えていたら、その印だけ外す。
  Future<void> refreshHistory() async {
    final repo = _repo, uid = _uid;
    if (repo == null || uid == null) return;
    try {
      final r = await repo.historyList();
      if (r.keyboardUid != _uid) return;
      final timeline = HistoryTimeline.from(r);
      var d = state.draft;
      final opened = d?.historyCursor;
      if (d != null && opened != null && !timeline.hasPosition(opened)) d = d.withoutHistoryJump();
      state = state.copyWith(history: timeline, historySupported: true, draft: d);
    } on IpcError catch (e) {
      if (e.code == IpcError.unknownMethod) state = state.copyWith(historySupported: false);
    } catch (_) {
      // 切断など。次の history.changed / 再接続で取り直す
    }
  }

  /// 適用済みの履歴の位置 `pos` の状態を下書きとして開く（履歴パネルのクリック・Ctrl+Z の続き）。
  ///
  /// デーモンは書き込まず、照合のうえ状態を返す（ipc.md §4.19〜§4.21）。現在地なら下書きを空に戻すだけ。
  /// 手で変えた下書きを置き換えたときは、呼ぶ側が［元に戻す］用に [snapshotDraft] を先に取っておく。
  ///
  /// 下書きを置き換えたら `true`。開けなかったときは下書きに触れず `false`。
  Future<bool> openHistory(int pos) async {
    final repo = _repo, d = state.draft, h = state.history;
    if (repo == null || d == null || h == null || state.historyBusy || !state.editable) return false;
    if (pos == h.cursor) {
      state = state.copyWith(draft: d.discard(), conflicts: const []);
      return true;
    }
    final from = state.historyFrom ?? h.cursor;
    // 現在地から1つ動くだけなら undo / redo（デーモンの現在地が基準）、それ以外は goto
    final (method, id) = from == h.cursor && pos == h.prevOf(from)
        ? (IpcMethods.historyUndo, null)
        : from == h.cursor && pos == h.nextOf(from)
        ? (IpcMethods.historyRedo, null)
        : (IpcMethods.historyGoto, pos);
    state = state.copyWith(historyBusy: true);
    try {
      final r = await repo.historyMove(method, id);
      // 照合で外部変更が記録された = 実機が読み込んだときと違う。読み直してから下書きを作る
      if (r.external != null) await load(detectConflicts: false);
      final base = state.draft?.base;
      if (base == null) return false;
      state = state.copyWith(draft: KeymapDraft(base).withHistoryJump(r.cursor, r.keymap), conflicts: const []);
      if (r.external != null) {
        _notify('キーボードが外で変更されていたので、外部変更として履歴に記録しました');
      }
      return true;
    } on IpcError catch (e) {
      _notify(switch (e.code) {
        IpcError.notFound => '履歴が変わったため開けませんでした。もう一度お試しください',
        IpcError.vialModeActive => 'Vialモード中は履歴を辿れません',
        IpcError.notConnected => 'キーボードが繋がっていません',
        _ => e.message,
      });
      unawaited(refreshHistory());
      return false;
    } catch (e) {
      _notify('$e');
      return false;
    } finally {
      state = state.copyWith(historyBusy: false);
    }
  }

  /// AI が書いた項目 `entryId` を、その1つ前の時点を下書きとして開くことで取り消す（バナーの［元に戻す］）。
  ///
  /// 書き込みは［適用］まで起きない（上位仕様 7.3.2 の履歴の Undo と同じ。承認不要で即時に書く経路は GUI に作らない）。
  Future<bool> openBeforeEntry(int entryId) async {
    if (state.history == null) await refreshHistory();
    final prev = state.history?.prevOf(entryId);
    if (prev == null) {
      _notify('その変更はもう履歴にありません');
      return false;
    }
    return openHistory(prev);
  }

  /// 履歴の項目で変わったキー全部（ホバーの重ね表示用。一度読んだら覚えておく）。
  Future<List<KeyDiff>?> entryDiff(int id) async {
    final cached = _diffCache[id];
    if (cached != null) return cached;
    final repo = _repo;
    if (repo == null) return null;
    try {
      final e = await repo.historyGet(id);
      final before = e.keymapBefore, after = e.keymapAfter;
      if (before == null || after == null) return null;
      final diff = diffStates(before, after);
      _diffCache[id] = diff;
      return diff;
    } catch (_) {
      return null;
    }
  }

  /// 今の下書きの写し。空・無ければ `null`（［元に戻す］で戻すものが無い）。
  KeymapDraftSnapshot? snapshotDraft() {
    final d = state.draft;
    if (d == null || d.isEmpty) return null;
    return KeymapDraftSnapshot._(d, _draftUid);
  }

  /// 破棄・置き換えた下書き [s] を戻す。戻せたら `null`、戻さなかったときはその理由（画面に出す文）。
  ///
  /// 下書きに戻すだけで、キーボードへは書き込まない。
  /// - 適用中・履歴を開いている最中・別のキーボード（未接続を含む）・新しい下書きができているときは戻さない
  /// - 破棄した後に実機の値が変わっていたら、今の実機の上に載せ直し、食い違ったキーは競合として聞く
  String? restoreDraft(KeymapDraftSnapshot s) {
    final cur = state.draft;
    if (cur == null) return 'キーマップを読み込めていないため、下書きを元に戻せませんでした';
    if (state.applying || state.historyBusy) return '処理中のため、下書きを元に戻せませんでした';
    if (_uid == null || _uid != s.uid || _draftUid != s.uid) {
      return 'キーボードが替わった（または未接続）ため、下書きを元に戻せませんでした';
    }
    // 破棄の直後（空）か、履歴から開いただけ（手で変えていない）の下書きなら置き換えてよい
    if (!(cur.isEmpty || cur.isPureJump)) return '新しい下書きがあるため、元に戻しませんでした';
    final r = s.draft.rebase(cur.base);
    state = state.copyWith(draft: r.draft, conflicts: r.conflicts);
    return null;
  }

  /// 下書きを捨てる。
  void discard() {
    final d = state.draft;
    if (d == null || state.applying) return;
    state = state.copyWith(draft: d.discard(), conflicts: const []);
  }

  /// 外で変わったキーの答え。`keepDraft` が false なら実機の値にする。
  void resolveConflicts({required bool keepDraft}) {
    final d = state.draft;
    if (d == null) return;
    state = state.copyWith(
      draft: d.resolve(state.conflicts.map((c) => c.key), keepDraft: keepDraft),
      conflicts: const [],
    );
  }

  /// 下書きをまとめて書き込む（ipc.md §4.7）。
  Future<ApplyOutcome> apply() async {
    final repo = _repo, d = state.draft;
    if (repo == null || d == null) {
      return const ApplyOutcome(ok: false, message: 'キーボードが繋がっていません');
    }
    if (state.applying) return const ApplyOutcome(ok: false, message: '書き込み中です');
    if (state.vialMode) return const ApplyOutcome(ok: false, message: 'Vialモード中は書き込めません');
    if (d.isEmpty) return const ApplyOutcome(ok: true, message: '未適用の変更はありません');

    final changes = d.toChanges();
    state = state.copyWith(applying: true);
    try {
      // 履歴の時点を開いたまま（手で変えていない）なら、その位置を添える（デーモンが goto として記録する）
      final r = await repo.apply(changes, historyGoto: d.historyGoto);
      // 書けた値を実機として取り込み、下書きと Undo を空にする
      var base = state.draft!.base;
      for (final c in r.changes) {
        base = base.withKey(c.layer, c.row, c.col, c.after);
      }
      state = state.copyWith(applying: false, draft: KeymapDraft(base), conflicts: const []);
      final written = r.changes.where((c) => c.written).length;
      return ApplyOutcome(
        ok: true,
        message: written == r.changes.length
            ? '$written キーを書き込みました（読み直して一致を確認済み）'
            : '$written キーを書き込みました（${r.changes.length - written} キーは既に同じ値でした）',
      );
    } on IpcError catch (e) {
      state = state.copyWith(applying: false);
      switch (e.code) {
        // 試し打ち中は何も書いていない。下書きは残して、デーモンの文をそのまま出す
        case IpcError.conflict when e.data?['trial_active'] == true:
          return ApplyOutcome(ok: false, message: e.message);
        case IpcError.conflict:
          // 何も書かれていない。読み直して載せ直す（食い違ったキーは conflicts で聞く）
          await load();
          return ApplyOutcome(ok: false, message: _explain(e));
        case IpcError.verifyFailed || IpcError.deviceError:
          return _afterPartialFailure(e, changes.length);
        default:
          return ApplyOutcome(ok: false, message: _explain(e));
      }
    } catch (e) {
      state = state.copyWith(applying: false);
      return ApplyOutcome(ok: false, message: '$e');
    }
  }

  /// 途中で止まったとき。書けた分を実機として取り込み、読み直す。残りは下書きに残る。
  Future<ApplyOutcome> _afterPartialFailure(IpcError e, int total) async {
    final data = e.data;
    final partial = data == null ? null : ApplyPartialData.fromJson(data);
    final d = state.draft;
    if (partial != null && d != null) {
      var base = d.base;
      for (final c in partial.applied) {
        base = base.withKey(c.layer, c.row, c.col, c.after);
      }
      // 自分が書いた結果なので「外で変わった」とは扱わない
      _rebase(base, detectConflicts: false);
    }
    await load(detectConflicts: false);
    final done = partial?.applied.length;
    final where = partial == null
        ? ''
        : 'レイヤー ${partial.failed.layer} の (${partial.failed.row}, ${partial.failed.col}) で';
    final reason = e.code == IpcError.verifyFailed ? '書いた後に読み直した値が一致しませんでした' : 'キーボードとの通信に失敗しました';
    return ApplyOutcome(
      ok: false,
      message: done == null
          ? '$reason。読み直したので、下書きに残ったキーを確認してください'
          : '$where止まりました（$reason）。$total キー中 $done キーは処理済みで、残りは下書きに残しています',
    );
  }

  String _explain(IpcError e) => switch (e.code) {
    IpcError.conflict => '別の場所（Vial など）で先に変更されていたキーがあったので、何も書き込んでいません。読み直しました',
    IpcError.forbiddenKeycode => '書き込めないキーコードが含まれています（${e.message}）。何も書き込んでいません',
    IpcError.vialModeActive => 'Vialモード中は書き込めません',
    IpcError.notConnected => 'キーボードが繋がっていません',
    IpcError.unknownMethod => 'デーモンが古いため［適用］できません。デーモンを更新してください',
    _ => e.message,
  };
}

final keymapControllerProvider = NotifierProvider<KeymapController, KeymapViewState>(KeymapController.new);

/// キーマップ画面の中身を出せるか。Vialモード中は、最後に読んだ内容があれば出す（読み取り専用）。
final keymapShownProvider = Provider<bool>((ref) {
  if (ref.watch(keyboardReadyProvider)) return true;
  final vial =
      ref.watch(daemonConnectionProvider).phase == DaemonPhase.connected &&
      ref.watch(keyboardStatusProvider)?.state == KeyboardState.closedByVialMode;
  return vial && ref.watch(keymapControllerProvider.select((s) => s.draft != null));
});
