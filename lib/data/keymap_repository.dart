import '../core/ipc/messages.dart';
import 'daemon_connection.dart';

/// キーマップの読み書き（ipc.md §4.5・§4.6）。画面からは直接 IPC を叩かず、ここを通す。
class KeymapRepository {
  const KeymapRepository(this.api);
  final DaemonApi api;

  /// 配列定義と全レイヤーを、キーボードから読み直して取る。
  Future<KeymapData> fetch() async {
    final r = await api.request(IpcMethods.keymapGet);
    return KeymapData.fromJson((r as Map).cast());
  }

  /// キー1個を書く。デーモンが書く前に読み（`expected` と照合）、書いた後に読み直す。
  Future<SetKeyResult> setKey(SetKeyParams params) async {
    final r = await api.request(IpcMethods.keymapSetKey, params.toJson());
    return SetKeyResult.fromJson((r as Map).cast());
  }
}
