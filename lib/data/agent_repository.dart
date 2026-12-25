import '../core/ipc/messages.dart';
import 'daemon_connection.dart';

/// AI（CLI・エージェント）連携の承認キューと監査ログ（ipc.md §4.23〜§4.27）。
///
/// 承認・却下は GUI だけができる（CLI からは `permission_denied`）。
class AgentRepository {
  const AgentRepository(this.api);
  final DaemonApi api;

  Future<Map<String, Object?>> _call(String method, [Map<String, Object?> params = const {}]) async =>
      ((await api.request(method, params)) as Map).cast<String, Object?>();

  /// 承認待ちの一覧（GUI を開いたときの取りこぼしを埋める）。
  Future<List<Pending>> pending() async => ApprovalListResult.fromJson(await _call(IpcMethods.approvalList)).pending;

  Future<ApprovalResolved> approve(String id) async =>
      ApprovalResolved.fromJson(await _call(IpcMethods.approvalApprove, {'id': id}));

  /// マクロの承認。`digest` は画面に表示した内容のもの（§4.37）。
  Future<ApprovalResolved> approveMacro(String id, String digest) async =>
      ApprovalResolved.fromJson(await _call(IpcMethods.approvalApproveMacro, {'id': id, 'digest': digest}));

  Future<ApprovalResolved> reject(String id) async =>
      ApprovalResolved.fromJson(await _call(IpcMethods.approvalReject, {'id': id}));

  /// 今の試し打ち（接続したときの取りこぼしを埋める）。
  Future<TrialStatus?> trial() async => TrialGetResult.fromJson(await _call(IpcMethods.trialGet)).trial;

  /// 試し打ちを維持する（GUI とトレイだけができる）。
  Future<void> keepTrial() => _call(IpcMethods.trialKeep);

  /// 試し打ちを今すぐ戻す。
  Future<void> revertTrial() => _call(IpcMethods.trialRevert);

  /// 監査ログ（**古い順**で返る）。
  Future<List<AuditEntry>> audit({int? limit}) async =>
      AuditListResult.fromJson(await _call(IpcMethods.auditList, {'limit': ?limit})).entries;
}
