import 'dart:async';
import 'dart:math' as math;

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_icons.dart';
import '../../app/motion.dart';
import '../../core/ipc/messages.dart';
import '../../data/agent_repository.dart';
import '../../data/daemon_connection.dart';

/// 今の試し打ち（ipc.md §4.38）。無ければ `null`。
///
/// 正はデーモンで、ここはイベントを受けて写すだけ。残り秒数は 1 秒ごとに自分で数える
/// （試し打ち中だけタイマーを動かす）。GUI から試し打ちは始めない。
class TrialController extends Notifier<TrialStatus?> {
  StreamSubscription<IpcEvent>? _sub;
  Timer? _tick;
  DaemonApi? _api;
  var _remaining = 0;

  /// イベントを受けた回数（接続直後の問い合わせの答えが、後から届いたイベントを上書きしないように）。
  var _events = 0;

  @override
  TrialStatus? build() {
    ref.onDispose(() {
      _sub?.cancel();
      _tick?.cancel();
    });
    final api = ref.watch(daemonConnectionProvider.select((s) => s.api));
    _api = api;
    _tick?.cancel();
    if (api == null) return null;
    _sub?.cancel();
    _sub = api.events.listen(_onEvent);
    unawaited(_fetch(api));
    return null;
  }

  Future<void> _fetch(DaemonApi api) async {
    final seen = _events;
    try {
      final status = await AgentRepository(api).trial();
      if (_api == api && _events == seen) _set(status);
    } catch (_) {
      // 古いデーモン（unknown_method）・切断。試し打ちは無いものとして扱う
    }
  }

  void _onEvent(IpcEvent e) {
    switch (e) {
      case TrialStartedEvent(:final status):
        _events++;
        _set(status);
      case TrialKeptEvent() || TrialRevertedEvent():
        _events++;
        _set(null);
      default:
        break;
    }
  }

  void _set(TrialStatus? status) {
    _tick?.cancel();
    _remaining = status?.remainingSecs ?? 0;
    state = status;
    if (_remaining > 0) _tick = Timer.periodic(const Duration(seconds: 1), (_) => _countDown());
  }

  void _countDown() {
    final s = state;
    if (s == null) return;
    _remaining--;
    if (_remaining <= 0) _tick?.cancel();
    state = TrialStatus(
      keyboardUid: s.keyboardUid,
      seconds: s.seconds,
      remainingSecs: math.max(0, _remaining),
      changedCount: s.changedCount,
    );
  }

  /// ［維持］。失敗したら出す文を返す。
  Future<String?> keep() => _call((repo) => repo.keepTrial());

  /// ［今すぐ戻す］。失敗したら出す文を返す。
  Future<String?> revert() => _call((repo) => repo.revertTrial());

  Future<String?> _call(Future<void> Function(AgentRepository) f) async {
    final api = _api;
    if (api == null) return null;
    try {
      await f(AgentRepository(api));
      return null;
    } on IpcError catch (e) {
      // もう終わっていた（期限切れ・トレイで操作した）。今の状態を読み直す
      if (e.code == IpcError.notFound) unawaited(_fetch(api));
      return e.message;
    } catch (e) {
      return '$e';
    }
  }
}

final trialControllerProvider = NotifierProvider<TrialController, TrialStatus?>(TrialController.new);

/// 試し打ち中の残り秒数と［維持］［今すぐ戻す］を出す帯。どの画面でも見える位置に置く。
class TrialBar extends ConsumerStatefulWidget {
  const TrialBar({super.key});

  @override
  ConsumerState<TrialBar> createState() => _TrialBarState();
}

class _TrialBarState extends ConsumerState<TrialBar> {
  /// 出している内容（閉じる動きの間も残す）。
  TrialStatus? _shown;

  Future<void> _run(Future<String?> Function() action) async {
    final messenger = ScaffoldMessenger.of(context);
    final error = await action();
    if (error != null) messenger.showSnackBar(SnackBar(content: Text(error)));
  }

  @override
  Widget build(BuildContext context) {
    final trial = ref.watch(trialControllerProvider);
    if (trial != null) _shown = trial;
    final active = trial != null;
    final ctrl = ref.read(trialControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSecondaryContainer);
    final button = TextButton.styleFrom(foregroundColor: scheme.onSecondaryContainer);
    return SpringValue(
      target: active ? 1.0 : 0.0,
      motion: SpringMotion.defaultSpatial,
      builder: (context, t) {
        final shown = _shown;
        if (shown == null || (!active && t <= 0.01)) return const SizedBox.shrink();
        final waiting = shown.remainingSecs == 0;
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: math.max(0, t),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 16, 8),
              child: Material(
                color: scheme.secondaryContainer,
                shape: const StadiumBorder(),
                child: Padding(
                  padding: const EdgeInsets.only(left: 16, right: 4),
                  child: Row(
                    children: [
                      Icon(AppIcons.timer, size: 18, color: scheme.onSecondaryContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          waiting
                              ? '試し打ちの期限が切れました。キーボードを繋ぐと元に戻します'
                              : '試し打ち中: 残り ${shown.remainingSecs} 秒で ${shown.changedCount} キーを元に戻します',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style,
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('trial-revert'),
                        onPressed: active ? () => _run(ctrl.revert) : null,
                        style: button,
                        child: const Text('今すぐ戻す'),
                      ),
                      if (!waiting)
                        FilledButton.tonal(
                          key: const ValueKey('trial-keep'),
                          onPressed: active ? () => _run(ctrl.keep) : null,
                          child: const Text('維持'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
