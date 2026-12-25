import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../core/ipc/messages.dart';
import '../../data/agent_repository.dart';
import '../../data/daemon_connection.dart';
import '../../data/keyboard_repository.dart';
import '../../data/keymap_repository.dart';
import '../keymap/keymap_history.dart';

/// 承認待ち1件と、GUI が受け取った時刻（残り時間の表示に使う）。
class PendingItem {
  const PendingItem(this.pending, this.receivedAt);
  final Pending pending;
  final DateTime receivedAt;

  /// 期限までの残り秒（0 未満にはしない）。
  int remainingSecs(DateTime now) {
    final left = pending.expiresInSecs - now.difference(receivedAt).inSeconds;
    return left < 0 ? 0 : left;
  }
}

/// 「AI が n 件変更」バナーの中身（最後に AI が書いた1回ぶん）。
class AgentBanner {
  const AgentBanner({required this.entryId, required this.count, required this.source, this.changes = const []});

  /// 書いた結果の履歴の項目。［元に戻す］はこの項目の1つ前の位置を開く。
  final int entryId;
  final int count;
  final String source;

  /// 変わったキー（配列図に印を付ける）。履歴の項目を読めるまでは空。
  final List<KeyDiff> changes;

  AgentBanner withChanges(List<KeyDiff> c) => AgentBanner(entryId: entryId, count: count, source: source, changes: c);
}

class AgentState {
  const AgentState({
    this.pending = const [],
    this.banner,
    this.recent = false,
    this.notice,
    this.cliWrite,
    this.cliRecent = false,
  });

  final List<PendingItem> pending;
  final AgentBanner? banner;

  /// AI の変更の直後（アプリ全体を AGENT 状態にしておく間）。
  final bool recent;

  /// 画面に一度だけ出す知らせ。
  final ({int seq, String message})? notice;

  /// 人間が CLI で書いた直後の知らせ（一度だけ SnackBar に出す。AI 扱いにはしない）。
  final ({int seq, int entryId, int count})? cliWrite;

  /// CLI で直近に書かれたか（競合ダイアログの文言用。AGENT 状態にはしない）。
  final bool cliRecent;

  /// アプリ全体を AGENT 状態にするか。承認待ちがあるか、AI が書いた直後。
  bool get active => pending.isNotEmpty || recent;

  /// 配列図で AI が触ったとして印を付けるキー（レイヤー, 行, 列）。
  Set<(int, int, int)> get touched => {for (final c in banner?.changes ?? const <KeyDiff>[]) (c.layer, c.row, c.col)};

  AgentState copyWith({
    List<PendingItem>? pending,
    AgentBanner? banner,
    bool clearBanner = false,
    bool? recent,
    ({int seq, String message})? notice,
    ({int seq, int entryId, int count})? cliWrite,
    bool? cliRecent,
  }) => AgentState(
    pending: pending ?? this.pending,
    banner: clearBanner ? null : (banner ?? this.banner),
    recent: recent ?? this.recent,
    notice: notice ?? this.notice,
    cliWrite: cliWrite ?? this.cliWrite,
    cliRecent: cliRecent ?? this.cliRecent,
  );
}

/// AI が書いた直後として、アプリ全体を AGENT 状態にしておく長さ。
const agentRecentDuration = Duration(seconds: 8);

/// AI（エージェント）連携の状態。承認待ちの一覧・件数・変更バナー。
///
/// イベントは `approval.created` / `approval.resolved`（承認キュー）と、`history.changed` の `source`
/// （`agent` なら AI が書いた。`cli` は人間の CLI 操作なので AI 扱いにせず、控えめな通知だけ出す）を受ける。
class AgentController extends Notifier<AgentState> {
  StreamSubscription<IpcEvent>? _sub;
  Timer? _recentTimer;
  Timer? _cliTimer;
  DaemonApi? _api;
  var _noticeSeq = 0;

  @override
  AgentState build() {
    ref.onDispose(() {
      _sub?.cancel();
      _recentTimer?.cancel();
      _cliTimer?.cancel();
    });
    final api = ref.watch(daemonConnectionProvider.select((s) => s.api));
    _api = api;
    if (api == null) return const AgentState();
    _sub = api.events.listen(_onEvent);
    unawaited(_fetch(api));
    return const AgentState();
  }

  Future<void> _fetch(DaemonApi api) async {
    try {
      final list = await AgentRepository(api).pending();
      if (_api != api) return;
      final now = DateTime.now();
      final known = {for (final p in state.pending) p.pending.id};
      state = state.copyWith(
        pending: [
          ...state.pending,
          for (final p in list)
            if (!known.contains(p.id)) PendingItem(p, now),
        ],
      );
    } catch (_) {
      // 古いデーモン（unknown_method）・切断。承認待ちは無いものとして扱う
    }
  }

  void _onEvent(IpcEvent e) {
    switch (e) {
      case ApprovalCreatedEvent(:final pending):
        if (state.pending.any((p) => p.pending.id == pending.id)) return;
        state = state.copyWith(pending: [...state.pending, PendingItem(pending, DateTime.now())]);
      case ApprovalResolvedEvent(:final resolved):
        _remove(resolved.id);
        if (resolved.outcome == ApprovalOutcome.approved) _markRecent();
      case HistoryChangedEvent(:final change):
        if (change.entryId == null) return;
        if (change.keyboardUid != ref.read(keyboardStatusProvider)?.keyboard?.keyboardUid) return;
        if (change.isAgentWrite) {
          _onAgentWrite(change);
        } else if (change.isCliWrite) {
          _onCliWrite(change);
        }
      // 戻し終えたら、もう「AI が n 件変更」は出さない
      case TrialRevertedEvent():
        state = state.copyWith(clearBanner: true);
      default:
        break;
    }
  }

  void _remove(String id) {
    state = state.copyWith(
      pending: [
        for (final p in state.pending)
          if (p.pending.id != id) p,
      ],
    );
  }

  void _markRecent() {
    _recentTimer?.cancel();
    state = state.copyWith(recent: true);
    _recentTimer = Timer(agentRecentDuration, () => state = state.copyWith(recent: false));
  }

  /// 人間の CLI 書き込み。AI 扱い（枠・バナー・印）にはせず、通知用の状態だけ更新する。
  void _onCliWrite(HistoryChanged change) {
    _cliTimer?.cancel();
    state = state.copyWith(
      cliRecent: true,
      cliWrite: (seq: ++_noticeSeq, entryId: change.entryId!, count: change.changedCount ?? 0),
    );
    _cliTimer = Timer(agentRecentDuration, () => state = state.copyWith(cliRecent: false));
  }

  Future<void> _onAgentWrite(HistoryChanged change) async {
    final banner = AgentBanner(entryId: change.entryId!, count: change.changedCount ?? 0, source: change.source!);
    state = state.copyWith(banner: banner);
    _markRecent();
    // 変わったキー全部は履歴の項目から読む（配列図の印用）
    final api = _api;
    if (api == null) return;
    try {
      final entry = await KeymapRepository(api).historyGet(change.entryId!);
      final before = entry.keymapBefore, after = entry.keymapAfter;
      if (before == null || after == null || state.banner?.entryId != banner.entryId) return;
      state = state.copyWith(banner: banner.withChanges(diffStates(before, after)));
    } catch (_) {
      // 印が付かないだけ
    }
  }

  void dismissBanner() => state = state.copyWith(clearBanner: true);

  void _notify(String message) => state = state.copyWith(notice: (seq: ++_noticeSeq, message: message));

  /// 承認する。デーモンが書き込んでから返る。成功なら `true`。
  Future<bool> approve(String id) => _resolve(id, approve: true);

  /// 却下する。
  Future<bool> reject(String id) => _resolve(id, approve: false);

  Future<bool> _resolve(String id, {required bool approve}) async {
    final api = _api;
    if (api == null) return false;
    final repo = AgentRepository(api);
    final macro = state.pending.where((p) => p.pending.id == id).firstOrNull?.pending.macro;
    try {
      final r = !approve
          ? await repo.reject(id)
          : macro != null
          ? await repo.approveMacro(id, macro.digest)
          : await repo.approve(id);
      _remove(id);
      if (approve && r.outcome != ApprovalOutcome.approved) {
        _notify(r.message ?? '承認しましたが、実行できませんでした（${r.outcome}）');
        return false;
      }
      return true;
    } on IpcError catch (e) {
      // 期限切れ・既に処理済み・キーボードが変わった、など。一覧から外して知らせる
      if (e.code == IpcError.notFound || e.code == IpcError.approvalTimeout) _remove(id);
      _notify(switch (e.code) {
        IpcError.notFound => 'この承認待ちは既に処理されたか、期限が切れました',
        IpcError.conflict when macro != null => e.message,
        IpcError.conflict => 'キーボードが承認待ちの間に変わったため、書き込めませんでした',
        IpcError.vialModeActive => 'Vialモード中は書き込めません',
        IpcError.notConnected => 'キーボードが繋がっていません',
        _ => e.message,
      });
      return false;
    } catch (e) {
      _notify('$e');
      return false;
    }
  }
}

final agentControllerProvider = NotifierProvider<AgentController, AgentState>(AgentController.new);

/// 監査ログ（設定画面）。
class AuditLogNotifier extends Notifier<AsyncValue<List<AuditEntry>>> {
  @override
  AsyncValue<List<AuditEntry>> build() {
    final api = ref.watch(daemonConnectionProvider.select((s) => s.api));
    if (api == null) return const AsyncValue.loading();
    scheduleMicrotask(refresh);
    return const AsyncValue.loading();
  }

  Future<void> refresh() async {
    final api = ref.read(daemonConnectionProvider).api;
    if (api == null) return;
    state = const AsyncValue.loading();
    try {
      final list = await AgentRepository(api).audit(limit: 200);
      state = AsyncValue.data(list.reversed.toList()); // 新しい順に出す
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }
}

final auditLogProvider = NotifierProvider<AuditLogNotifier, AsyncValue<List<AuditEntry>>>(AuditLogNotifier.new);
