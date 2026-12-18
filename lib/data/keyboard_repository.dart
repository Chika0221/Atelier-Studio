import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../core/ipc/messages.dart';
import 'daemon_connection.dart';

/// デーモンが見つけたキーボードの状態（ipc.md §4.4・§5.3）。
///
/// デーモンに繋がっていない間は `null`。
class KeyboardStatusNotifier extends Notifier<KeyboardStatus?> {
  StreamSubscription<IpcEvent>? _sub;

  @override
  KeyboardStatus? build() {
    final api = ref.watch(daemonConnectionProvider.select((s) => s.api));
    ref.onDispose(() => _sub?.cancel());
    if (api == null) return null;

    _sub = api.events.listen((e) {
      if (e is KeyboardChanged) state = e.status;
    });
    unawaited(_fetch(api));
    return null;
  }

  Future<void> _fetch(DaemonApi api) async {
    try {
      final r = await api.request(IpcMethods.keyboardGet);
      state = KeyboardStatus.fromJson((r as Map).cast());
    } catch (_) {
      // 切断は daemonConnectionProvider が扱う
    }
  }
}

final keyboardStatusProvider = NotifierProvider<KeyboardStatusNotifier, KeyboardStatus?>(
  KeyboardStatusNotifier.new,
);

/// 診断結果（ipc.md §4.2・§5.2）。
class DiagnosticsNotifier extends Notifier<Diagnostics?> {
  StreamSubscription<IpcEvent>? _sub;

  @override
  Diagnostics? build() {
    final api = ref.watch(daemonConnectionProvider.select((s) => s.api));
    ref.onDispose(() => _sub?.cancel());
    if (api == null) return null;
    _sub = api.events.listen((e) {
      if (e is DiagnosticsChanged) state = e.diagnostics;
    });
    unawaited(refresh());
    return null;
  }

  Future<void> refresh() async {
    final api = ref.read(daemonConnectionProvider).api;
    if (api == null) return;
    try {
      final r = await api.request(IpcMethods.diagnosticsGet);
      state = Diagnostics.fromJson((r as Map).cast());
    } catch (_) {}
  }
}

final diagnosticsProvider = NotifierProvider<DiagnosticsNotifier, Diagnostics?>(DiagnosticsNotifier.new);
