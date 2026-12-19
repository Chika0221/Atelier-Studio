import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../core/ipc/messages.dart';
import '../../data/daemon_connection.dart';
import '../../data/macro_repository.dart';
import 'macro_draft.dart';

/// 操作の結果（画面にスナックバーで出す）。
class MacroOutcome {
  const MacroOutcome({required this.ok, required this.message});
  final bool ok;
  final String message;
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
    selectedActionId: clearSelectedAction ? null : (selectedActionId ?? this.selectedActionId),
    actionDetails: actionDetails ?? this.actionDetails,
    busy: busy ?? this.busy,
    testing: testing ?? this.testing,
    externalResult: externalResult ?? this.externalResult,
    resultSeq: resultSeq ?? this.resultSeq,
  );
}

/// エラーを人が読む文に。
String explainMacroError(IpcError e) => switch (e.code) {
  IpcError.conflict => '${e.message}。一覧を読み直しました',
  IpcError.planExpired => '承認の期限が切れました（10 分）。もう一度保存してください',
  IpcError.unknownMethod => 'デーモンが古いためマクロを扱えません。デーモンを更新してください',
  _ => e.message,
};

/// ④ マクロ画面の状態を持つ。正はデーモンのファイル（`<config>/macros/`）なので、イベントで読み直す。
///
/// 保存・削除・アクションの承認は必ず plan → 承認ダイアログ → apply（画面側が [planSave] などの結果を見せる）。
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
      );
      await _loadCustomDetails(r.macro.actions);
      return null;
    } on IpcError catch (e) {
      return MacroOutcome(ok: false, message: explainMacroError(e));
    }
  }

  void newMacro() =>
      state = state.copyWith(draft: MacroDraft.blank(state.macros.map((m) => m.id)), clearOriginal: true);

  /// 開いているマクロ（保存済みの内容）を複製する。
  void duplicate() {
    final o = state.original;
    if (o == null) return;
    state = state.copyWith(draft: MacroDraft.duplicate(o, state.macros.map((m) => m.id)), clearOriginal: true);
  }

  void closeEditor() => state = state.copyWith(clearDraft: true);

  void updateDraft(MacroDraft draft) => state = state.copyWith(draft: draft);

  /// 編集を捨てて保存済みの内容に戻す。
  void revert() {
    final o = state.original, d = state.draft;
    if (o == null || d == null) return;
    state = state.copyWith(draft: MacroDraft.fromDef(o, d.baseRevision ?? ''));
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
      return MacroOutcome(ok: true, message: 'マクロ ${r.id} を保存しました（承認済み）');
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
