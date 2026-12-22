import 'dart:async';
import 'dart:convert';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../core/ipc/messages.dart';
import '../../data/bundle_files.dart';
import '../../data/daemon_connection.dart';
import '../../data/folder_opener.dart';
import '../../data/macro_repository.dart';
import 'macro_draft.dart';

/// 操作の結果（画面にスナックバーで出す）。
class MacroOutcome {
  const MacroOutcome({required this.ok, required this.message, this.folder});
  final bool ok;
  final String message;

  /// 結果のトーストに［フォルダを開く］を付けるときの、開くフォルダ（絶対パス）。
  final String? folder;
}

/// ④ マクロ画面の状態。
class MacrosState {
  const MacrosState({
    this.loading = false,
    this.error,
    this.macros = const [],
    this.actions = const [],
    this.draft,
    this.original,
    this.originalStatus,
    this.fromUnapproved = false,
    this.selectedActionId,
    this.actionDetails = const {},
    this.busy = false,
    this.testing = const {},
    this.externalResult,
    this.resultSeq = 0,
  });

  final bool loading;
  final String? error;
  final List<MacroSummary> macros;
  final List<ActionSummary> actions;

  /// 編集中のマクロ。何も選んでいなければ null。
  final MacroDraft? draft;

  /// 編集中のマクロの保存済みの内容（新規なら null）。
  final MacroDef? original;
  final String? originalStatus;

  /// 承認済みでないマクロを［複製］した下書き。中身を確かめずに承認できてしまうため、保存でも承認ダイアログを出す。
  final bool fromUnapproved;

  /// 「ユーザー定義アクション」で選んでいるもの。
  final String? selectedActionId;

  /// 読み込んだアクションの詳細（引数定義・全文）。custom のフォームと詳細表示に使う。
  final Map<String, ActionDetail> actionDetails;

  /// 保存・承認の途中。
  final bool busy;

  /// ［テスト実行］の応答待ちのマクロ ID。
  final Set<String> testing;

  /// この画面のテスト以外で実行されたマクロの結果（キーボードから起動されたときなど）。
  final MacroExecuted? externalResult;

  /// [externalResult] が変わるたびに増える（同じ内容でも知らせるため）。
  final int resultSeq;

  /// ［保存］で承認ダイアログを出すか。保存する下書きの状態だけで決め、判定できなければ出す側に倒す。
  /// 出さないのは「新規（承認済みでない複製を除く）」と「承認済みのマクロを自分で編集した保存」だけ。
  bool get needsApprovalDialog {
    final d = draft;
    if (d == null || fromUnapproved) return true;
    if (d.isNew) return false;
    return originalStatus != ApprovalStatus.approved;
  }

  bool get dirty => draft != null && draft!.differsFrom(original);
  ActionDetail? get selectedAction => selectedActionId == null ? null : actionDetails[selectedActionId];

  MacrosState copyWith({
    bool? loading,
    String? error,
    bool clearError = false,
    List<MacroSummary>? macros,
    List<ActionSummary>? actions,
    MacroDraft? draft,
    bool clearDraft = false,
    MacroDef? original,
    String? originalStatus,
    bool? fromUnapproved,
    bool clearOriginal = false,
    String? selectedActionId,
    bool clearSelectedAction = false,
    Map<String, ActionDetail>? actionDetails,
    bool? busy,
    Set<String>? testing,
    MacroExecuted? externalResult,
    int? resultSeq,
  }) => MacrosState(
    loading: loading ?? this.loading,
    error: clearError ? null : (error ?? this.error),
    macros: macros ?? this.macros,
    actions: actions ?? this.actions,
    draft: clearDraft ? null : (draft ?? this.draft),
    original: clearOriginal || clearDraft ? null : (original ?? this.original),
    originalStatus: clearOriginal || clearDraft ? null : (originalStatus ?? this.originalStatus),
    fromUnapproved: clearOriginal || clearDraft ? (fromUnapproved ?? false) : (fromUnapproved ?? this.fromUnapproved),
    selectedActionId: clearSelectedAction ? null : (selectedActionId ?? this.selectedActionId),
    actionDetails: actionDetails ?? this.actionDetails,
    busy: busy ?? this.busy,
    testing: testing ?? this.testing,
    externalResult: externalResult ?? this.externalResult,
    resultSeq: resultSeq ?? this.resultSeq,
  );
}

/// 編集中のマクロの写し（別のマクロを開く・新規・複製で置き換える前）。［元に戻す］で [MacrosController.restoreEditor] に渡す。
///
/// 下書きだけでなく、保存時の動き（承認ダイアログの要否・conflict の検出）を決める状態も一緒に持つ。
/// `fromUnapproved` と `originalStatus` を落とすと、未承認マクロの保存で承認ダイアログが出なくなる。
class MacroEditorSnapshot {
  const MacroEditorSnapshot._({
    required this.draft,
    required this.original,
    required this.originalStatus,
    required this.fromUnapproved,
  });

  /// `baseRevision` もこの中にある。
  final MacroDraft draft;
  final MacroDef? original;
  final String? originalStatus;
  final bool fromUnapproved;
}

/// 取り込む前の確認画面に出す内容（選んだファイルをデーモンが検証したもの）。
class PackPreview {
  const PackPreview({required this.fileName, required this.pack, required this.info});
  final String fileName;

  /// 読み込んだ `.atpack` の中身。取り込むときはこれをそのままデーモンへ渡す。
  final Map<String, Object?> pack;
  final BundleInspectResult info;
}

/// 書き出しの注意（コマンドや定型文などがそのまま入る）。メニューとトーストで同じ文を使う。
const String exportNotice = 'コマンドや定型文などの中身がそのまま入ります';

/// エラーを人が読む文に。
String explainMacroError(IpcError e) => switch (e.code) {
  IpcError.conflict => '${e.message}。一覧を読み直しました',
  IpcError.planExpired => '承認の期限が切れました（10 分）。もう一度保存してください',
  IpcError.unknownMethod => 'デーモンが古いためマクロを扱えません。デーモンを更新してください',
  _ => e.message,
};

/// ④ マクロ画面の状態を持つ。正はデーモンのファイル（`<config>/macros/`）なので、イベントで読み直す。
///
/// 保存・削除・アクションの承認は必ず plan → apply の2段。承認ダイアログは、承認済みでないマクロの保存・削除・
/// ユーザー定義アクションの承認で出す（新規と承認済みマクロの自分での編集保存は［保存］操作自体を承認とみなす。
/// [MacrosState.needsApprovalDialog]）。
class MacrosController extends Notifier<MacrosState> {
  StreamSubscription<IpcEvent>? _sub;

  @override
  MacrosState build() {
    final api = ref.watch(daemonConnectionProvider.select((s) => s.api));
    ref.onDispose(() => _sub?.cancel());
    if (api == null) return const MacrosState();
    _sub = api.events.listen(_onEvent);
    scheduleMicrotask(refresh);
    return const MacrosState(loading: true);
  }

  MacroRepository? get _repo {
    final api = ref.read(daemonConnectionProvider).api;
    return api == null ? null : MacroRepository(api);
  }

  void _onEvent(IpcEvent e) {
    switch (e) {
      case MacroChangedEvent(:final change):
        unawaited(_refreshMacros());
        final d = state.draft;
        // 開いているマクロが外で変わった。編集していなければ読み直す（編集中なら保存時に conflict で気づく）
        if (d != null && !d.isNew && d.id == change.id && !state.dirty) {
          if (change.change == 'deleted') {
            state = state.copyWith(clearDraft: true);
          } else {
            unawaited(openMacro(change.id));
          }
        }
      case MacroExecutedEvent(:final result):
        // 自分の［テスト実行］の結果は応答で出すので、ここでは出さない
        if (state.testing.contains(result.id)) return;
        state = state.copyWith(externalResult: result, resultSeq: state.resultSeq + 1);
      case ActionChangedEvent(:final change):
        final details = Map.of(state.actionDetails)..remove(change.id);
        state = state.copyWith(actionDetails: details);
        unawaited(_refreshActions());
        if (state.selectedActionId == change.id && change.status != ApprovalStatus.removed) {
          unawaited(selectAction(change.id));
        } else if (state.selectedActionId == change.id) {
          state = state.copyWith(clearSelectedAction: true);
        }
      default:
        break;
    }
  }

  /// 一覧を読み直す。
  Future<void> refresh() async {
    final repo = _repo;
    if (repo == null) return;
    state = state.copyWith(loading: true, clearError: true);
    try {
      final macros = await repo.list();
      final actions = await repo.listActions();
      state = state.copyWith(loading: false, macros: macros, actions: actions);
      // 選んでいるアクションは、外で編集されたかもしれないので中身も読み直す
      final sel = state.selectedActionId;
      if (sel != null) await _loadActionDetail(sel);
    } on IpcError catch (e) {
      state = state.copyWith(loading: false, error: explainMacroError(e));
    } catch (e) {
      state = state.copyWith(loading: false, error: '$e');
    }
  }

  Future<void> _refreshMacros() async {
    try {
      final macros = await _repo?.list();
      if (macros != null) state = state.copyWith(macros: macros);
    } catch (_) {}
  }

  Future<void> _refreshActions() async {
    try {
      final actions = await _repo?.listActions();
      if (actions != null) state = state.copyWith(actions: actions);
    } catch (_) {}
  }

  // --- マクロの編集 -----------------------------------------------------

  /// 保存済みのマクロを開く。
  Future<MacroOutcome?> openMacro(String id) async {
    final repo = _repo;
    if (repo == null) return null;
    try {
      final r = await repo.get(id);
      state = state.copyWith(
        draft: MacroDraft.fromDef(r.macro, r.revision),
        original: r.macro,
        originalStatus: r.status,
        fromUnapproved: false,
      );
      await _loadCustomDetails(r.macro.actions);
      return null;
    } on IpcError catch (e) {
      return MacroOutcome(ok: false, message: explainMacroError(e));
    }
  }

  void newMacro() => state = state.copyWith(
    draft: MacroDraft.blank(state.macros.map((m) => m.id)),
    clearOriginal: true,
    fromUnapproved: false,
  );

  /// 開いているマクロ（保存済みの内容）を複製する。
  void duplicate() {
    final o = state.original;
    if (o == null) return;
    state = state.copyWith(
      draft: MacroDraft.duplicate(o, state.macros.map((m) => m.id)),
      clearOriginal: true,
      // 複製元が承認済みでなければ、その下書きの保存でも承認ダイアログを出す
      fromUnapproved: state.originalStatus != ApprovalStatus.approved,
    );
  }

  /// 保存・削除の plan → apply の間、二重に走らないようにする。
  void setBusy(bool busy) => state = state.copyWith(busy: busy);

  void closeEditor() => state = state.copyWith(clearDraft: true);

  void updateDraft(MacroDraft draft) => state = state.copyWith(draft: draft);

  /// 編集を捨てて保存済みの内容に戻す。
  void revert() {
    final o = state.original, d = state.draft;
    if (o == null || d == null) return;
    state = state.copyWith(draft: MacroDraft.fromDef(o, d.baseRevision ?? ''));
  }

  /// 置き換える前の編集中の状態。守るべき変更が無ければ `null`（未保存の変更が無い・触っていない新規）。
  MacroEditorSnapshot? snapshotEditor() {
    final d = state.draft;
    if (d == null || !state.dirty) return null;
    if (d.isNew && !state.fromUnapproved) {
      // 追加しただけで何も触っていない新規は、戻すほどのものではない
      final blank = MacroDraft.blank(const []);
      if (d.name == blank.name && jsonEncode(d.toDef().toJson()['actions']) == jsonEncode(blank.toDef().toJson()['actions'])) {
        return null;
      }
    }
    return MacroEditorSnapshot._(
      draft: d,
      original: state.original,
      originalStatus: state.originalStatus,
      fromUnapproved: state.fromUnapproved,
    );
  }

  /// 置き換えた編集 [s] を戻す。戻せたら `null`、戻さなかったときはその理由（画面に出す文）。
  ///
  /// [replacedBy] は置き換えた直後の下書き。その後に手で触っていれば、その変更を黙って捨てないため戻さない。
  /// 元のファイルが外で変わっていたら、古い `baseRevision` のまま保存して conflict になる（既存の動き）。
  String? restoreEditor(MacroEditorSnapshot s, {required MacroDraft? replacedBy}) {
    if (state.busy) return '保存中のため、編集を元に戻せませんでした';
    final cur = state.draft;
    final untouched = cur == null || identical(cur, replacedBy) || (!cur.isNew && !state.dirty);
    if (!untouched) return '今の編集中の変更を残すため、元に戻しませんでした';
    state = state.copyWith(
      draft: s.draft,
      original: s.original,
      originalStatus: s.originalStatus,
      fromUnapproved: s.fromUnapproved,
      clearOriginal: s.original == null,
    );
    unawaited(_loadCustomDetails(s.draft.actions));
    return null;
  }

  /// 保存の計画を立てる（create / update）。デーモンは何も書かない。
  Future<MacroPlanResult> planSave() async {
    final repo = _repo, d = state.draft;
    if (repo == null || d == null) throw const IpcError(IpcError.internal, 'デーモンに繋がっていません');
    final def = d.toDef();
    final params = d.isNew ? MacroPlanParams.create(def) : MacroPlanParams.update(def, d.baseRevision ?? '');
    return repo.plan(params);
  }

  /// 削除の計画を立てる。
  Future<MacroPlanResult> planDelete() async {
    final repo = _repo, d = state.draft;
    if (repo == null || d == null || d.isNew) throw const IpcError(IpcError.internal, '保存済みのマクロではありません');
    return repo.plan(MacroPlanParams.delete(d.id, d.baseRevision ?? ''));
  }

  /// 承認された計画を実行する。
  Future<MacroOutcome> applyPlan(MacroPlanResult plan) async {
    final repo = _repo;
    if (repo == null) return const MacroOutcome(ok: false, message: 'デーモンに繋がっていません');
    state = state.copyWith(busy: true);
    try {
      final r = await repo.apply(plan.planId);
      await _refreshMacros();
      if (r.op == MacroOp.delete) {
        state = state.copyWith(busy: false, clearDraft: true);
        return MacroOutcome(ok: true, message: 'マクロ ${r.id} を削除しました');
      }
      state = state.copyWith(busy: false);
      await openMacro(r.id);
      return MacroOutcome(ok: true, message: 'マクロ ${r.id} を保存しました');
    } on IpcError catch (e) {
      state = state.copyWith(busy: false);
      if (e.code == IpcError.conflict) await refresh();
      return MacroOutcome(ok: false, message: explainMacroError(e));
    }
  }

  /// 保存済みのマクロを今すぐ1回実行する。
  Future<MacroOutcome> test(String id) async {
    final repo = _repo;
    if (repo == null) return const MacroOutcome(ok: false, message: 'デーモンに繋がっていません');
    state = state.copyWith(testing: {...state.testing, id});
    try {
      final r = await repo.test(id);
      return MacroOutcome(ok: true, message: 'マクロ ${r.id} を実行しました（${r.durationMs} ms）');
    } on IpcError catch (e) {
      return MacroOutcome(ok: false, message: 'マクロ $id が失敗しました: ${explainMacroError(e)}');
    } finally {
      state = state.copyWith(testing: {...state.testing}..remove(id));
    }
  }

  // --- インポート・エクスポート（.atpack。ipc.md §4.28〜§4.30） ----------

  /// 保存済みのマクロ（[kind] が `macro`）・ユーザー定義アクション（`action`）を `.atpack` に書き出す。
  /// 保存先を選ばなかったら `null`。デーモンが作るのは保存済みのファイルの内容で、編集中の変更は入らない。
  Future<MacroOutcome?> exportBundle(String kind, String id, {bool hasUnsavedChanges = false}) async {
    final repo = _repo;
    if (repo == null) return const MacroOutcome(ok: false, message: 'デーモンに繋がっていません');
    try {
      final pack = await repo.exportBundle(kind, id);
      final text = '${const JsonEncoder.withIndent('  ').convert(pack)}\n';
      final name = await ref.read(bundleFilesProvider).savePack(suggestedName: '$id.atpack', text: text);
      if (name == null) return null;
      final actions = (pack['actions'] as List?)?.length ?? 0;
      // 先頭は指定のマクロ自身
      final callees = ((pack['macros'] as List?)?.length ?? 1) - 1;
      final included = [
        '呼び出すアクション $actions 個',
        if (callees > 0) '呼び出すマクロ $callees 個',
      ].join('・');
      final what = kind == BundleKind.macro ? 'マクロ $id（$includedを同梱）' : 'アクション $id';
      return MacroOutcome(
        ok: true,
        message: '$what を $name に書き出しました。$exportNotice'
            '${hasUnsavedChanges ? '（保存済みの内容を書き出しました。編集中の変更は含まれません）' : ''}',
      );
    } on IpcError catch (e) {
      return MacroOutcome(ok: false, message: '書き出せません: ${explainMacroError(e)}');
    } on BundleFileException catch (e) {
      return MacroOutcome(ok: false, message: e.message);
    }
  }

  /// `.atpack` を選んで、デーモンに検証してもらう（何も書かない）。キャンセルなら `null`。
  /// 読めない・取り込めない中身なら [BundleFileException]（画面に出す文）。
  Future<PackPreview?> pickPack() async {
    final repo = _repo;
    if (repo == null) throw const BundleFileException('デーモンに繋がっていません');
    final picked = await ref.read(bundleFilesProvider).pickPack();
    if (picked == null) return null;
    final Object? json;
    try {
      json = jsonDecode(picked.text);
    } on FormatException {
      throw const BundleFileException('JSON として読めません。.atpack ではないファイルかもしれません');
    }
    if (json is! Map) throw const BundleFileException('.atpack ではありません（JSON のオブジェクトではありません）');
    final pack = json.cast<String, Object?>();
    try {
      return PackPreview(fileName: picked.name, pack: pack, info: await repo.inspectBundle(pack));
    } on IpcError catch (e) {
      throw BundleFileException(
        e.code == IpcError.invalidParams ? 'このファイルは取り込めません: ${e.message}' : explainMacroError(e),
      );
    }
  }

  /// 確認済みの `.atpack` を取り込む（すべて未承認で追加される）。[resolutions] は ID が重なる項目の選び方。
  Future<MacroOutcome> importPack(PackPreview preview, List<ImportResolution> resolutions) async {
    final repo = _repo;
    if (repo == null) return const MacroOutcome(ok: false, message: 'デーモンに繋がっていません');
    state = state.copyWith(busy: true);
    try {
      final r = await repo.importBundle(preview.pack, resolutions);
      await refresh();
      return MacroOutcome(ok: true, message: _describeImport(r));
    } on IpcError catch (e) {
      return MacroOutcome(
        ok: false,
        message: e.code == IpcError.invalidParams ? '取り込めません: ${e.message}' : explainMacroError(e),
      );
    } finally {
      state = state.copyWith(busy: false);
    }
  }

  String _describeImport(BundleImportResult r) {
    bool took(ImportedItem i) => i.outcome != ImportOutcome.skipped;
    final macros = r.macros.where(took).length, actions = r.actions.where(took).length;
    final skipped = r.macros.length + r.actions.length - macros - actions;
    final renamed = [
      for (final i in [...r.macros, ...r.actions])
        if (i.outcome == ImportOutcome.renamed) '${i.id} → ${i.newId}',
    ];
    if (macros + actions == 0) return '取り込んだものはありません（$skipped 件をスキップ）';
    return [
      'マクロ $macros 件・アクション $actions 件を取り込みました。すべて未承認です。承認するまで実行されません',
      if (renamed.isNotEmpty) '別の ID で追加: ${renamed.join('、')}',
      if (skipped > 0) '$skipped 件をスキップ',
    ].join('。');
  }

  // --- ユーザー定義アクション -------------------------------------------

  /// アクションを選んで詳細を読む。
  Future<MacroOutcome?> selectAction(String? id) async {
    if (id == null) {
      state = state.copyWith(clearSelectedAction: true);
      return null;
    }
    state = state.copyWith(selectedActionId: id);
    return _loadActionDetail(id);
  }

  Future<MacroOutcome?> _loadActionDetail(String id) async {
    final repo = _repo;
    if (repo == null) return null;
    try {
      final d = await repo.getAction(id);
      state = state.copyWith(actionDetails: {...state.actionDetails, id: d});
      return null;
    } on IpcError catch (e) {
      return MacroOutcome(ok: false, message: explainMacroError(e));
    }
  }

  /// custom アクションのフォームに要る詳細（引数定義）を読む。
  Future<void> ensureActionDetail(String id) async {
    if (id.isEmpty || state.actionDetails.containsKey(id)) return;
    await _loadActionDetail(id);
  }

  Future<void> _loadCustomDetails(List<MacroAction> actions) async {
    for (final a in actions) {
      if (a.type == MacroAction.custom) await ensureActionDetail(a.str('action') ?? '');
    }
  }

  /// アクションの一覧と、選んでいるアクションの中身を読み直す（タブを開いたとき。フォルダで編集した内容を出す）。
  Future<void> reloadActions() async {
    await _refreshActions();
    final sel = state.selectedActionId;
    if (sel != null) await _loadActionDetail(sel);
  }

  /// ユーザー定義アクションのひな形を作り（未承認）、そのアクションを選んだ状態にする（ipc.md §4.31）。
  Future<MacroOutcome> createAction({required String id, required String name, String? description}) async {
    final repo = _repo;
    if (repo == null) return const MacroOutcome(ok: false, message: 'デーモンに繋がっていません');
    state = state.copyWith(busy: true);
    try {
      final r = await repo.createAction(ActionCreateParams(id: id, name: name, description: description));
      await _refreshActions();
      state = state.copyWith(busy: false, selectedActionId: r.id);
      await _loadActionDetail(r.id);
      return MacroOutcome(
        ok: true,
        message: 'アクション ${r.id} のひな形を作りました。フォルダを開いて編集し、承認してください',
        folder: r.dir,
      );
    } on IpcError catch (e) {
      state = state.copyWith(busy: false);
      if (e.code == IpcError.conflict) await _refreshActions();
      return MacroOutcome(ok: false, message: '作成できません: ${explainMacroError(e)}');
    }
  }

  /// OS のファイルマネージャーで [dir] を開く。開けなければ理由をトーストに出す文で返す。
  Future<MacroOutcome?> openFolder(String? dir) async {
    if (dir == null) return const MacroOutcome(ok: false, message: 'フォルダの場所が分かりません。デーモンを更新してください');
    try {
      await ref.read(folderOpenerProvider).open(dir);
      return null;
    } on FolderOpenException catch (e) {
      return MacroOutcome(ok: false, message: e.message);
    }
  }

  Future<ActionPlanResult> planAction(String op, String id) async {
    final repo = _repo;
    if (repo == null) throw const IpcError(IpcError.internal, 'デーモンに繋がっていません');
    return repo.planAction(ActionPlanParams(op: op, id: id));
  }

  Future<MacroOutcome> applyActionPlan(ActionPlanResult plan) async {
    final repo = _repo;
    if (repo == null) return const MacroOutcome(ok: false, message: 'デーモンに繋がっていません');
    state = state.copyWith(busy: true);
    try {
      final r = await repo.applyAction(plan.planId);
      state = state.copyWith(busy: false);
      await _refreshActions();
      if (r.op == ActionOp.remove) {
        state = state.copyWith(clearSelectedAction: true);
        return MacroOutcome(ok: true, message: 'アクション ${r.id} を削除しました');
      }
      await _loadActionDetail(r.id);
      return MacroOutcome(ok: true, message: 'アクション ${r.id} を承認しました');
    } on IpcError catch (e) {
      state = state.copyWith(busy: false);
      if (e.code == IpcError.conflict) {
        await _refreshActions();
        await _loadActionDetail(plan.id);
      }
      return MacroOutcome(ok: false, message: explainMacroError(e));
    }
  }
}

final macrosControllerProvider = NotifierProvider<MacrosController, MacrosState>(MacrosController.new);
