import '../core/ipc/messages.dart';
import 'daemon_connection.dart';

/// マクロ・ユーザー定義アクションの読み書き（ipc.md §4.8〜§4.16）。画面からは直接 IPC を叩かず、ここを通す。
///
/// 書き込みは必ず plan → 承認 → apply の2段（`plan_id` なしで書く口は無い）。
class MacroRepository {
  const MacroRepository(this.api);
  final DaemonApi api;

  Future<Map<String, Object?>> _call(String method, [Map<String, Object?> params = const {}]) async =>
      ((await api.request(method, params)) as Map).cast<String, Object?>();

  Future<List<MacroSummary>> list() async => MacroListResult.fromJson(await _call(IpcMethods.macroList)).macros;

  Future<MacroGetResult> get(String id) async => MacroGetResult.fromJson(await _call(IpcMethods.macroGet, {'id': id}));

  /// 計画を立てる（デーモンは何も書かない）。返ってきた全文を承認ダイアログに出す。
  Future<MacroPlanResult> plan(MacroPlanParams params) async =>
      MacroPlanResult.fromJson(await _call(IpcMethods.macroPlan, params.toJson()));

  /// 承認された計画を実行する。
  Future<MacroApplyResult> apply(String planId) async =>
      MacroApplyResult.fromJson(await _call(IpcMethods.macroApply, {'plan_id': planId}));

  /// 今すぐ1回実行する。応答は実行が終わってから返る。
  Future<MacroTestResult> test(String id) async =>
      MacroTestResult.fromJson(await _call(IpcMethods.macroTest, {'id': id}));

  Future<List<ActionSummary>> listActions() async =>
      ActionListResult.fromJson(await _call(IpcMethods.actionList)).actions;

  Future<ActionDetail> getAction(String id) async =>
      ActionGetResult.fromJson(await _call(IpcMethods.actionGet, {'id': id})).action;

  Future<ActionPlanResult> planAction(ActionPlanParams params) async =>
      ActionPlanResult.fromJson(await _call(IpcMethods.actionPlan, params.toJson()));

  Future<ActionApplyResult> applyAction(String planId) async =>
      ActionApplyResult.fromJson(await _call(IpcMethods.actionApply, {'plan_id': planId}));

  /// ユーザー定義アクションのひな形を作る（§4.31）。未承認で作られ、承認は plan → apply を通る。
  Future<ActionCreateResult> createAction(ActionCreateParams params) async =>
      ActionCreateResult.fromJson(await _call(IpcMethods.actionCreate, params.toJson()));

  // --- インポート・エクスポート（§4.28〜§4.30） ---

  /// 保存済みのマクロ・アクションから `.atpack` の中身を作る（デーモンは書かない）。
  Future<Map<String, Object?>> exportBundle(String kind, String id) async =>
      BundleExportResult.fromJson(
        await _call(IpcMethods.bundleExport, BundleExportParams(kind: kind, id: id).toJson()),
      ).pack;

  /// `.atpack` を検証して、中身と ID の重なりを返す（何も書かない）。
  Future<BundleInspectResult> inspectBundle(Map<String, Object?> pack) async => BundleInspectResult.fromJson(
    await _call(IpcMethods.bundleInspect, BundleInspectParams(pack: pack).toJson()),
  );

  /// 取り込む。すべて未承認で追加される。
  Future<BundleImportResult> importBundle(Map<String, Object?> pack, List<ImportResolution> resolutions) async =>
      BundleImportResult.fromJson(
        await _call(IpcMethods.bundleImport, BundleImportParams(pack: pack, resolutions: resolutions).toJson()),
      );
}
