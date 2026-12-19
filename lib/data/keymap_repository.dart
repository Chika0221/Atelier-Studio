import '../core/ipc/messages.dart';
import 'daemon_connection.dart';

/// キーマップの読み書きと適用済みの履歴（ipc.md §4.5〜§4.7・§4.17〜§4.21）。画面からは直接 IPC を叩かず、ここを通す。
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

  /// 複数キーをまとめて書く（［適用］）。デーモンが全件を書く前に読んで `expected` と照合し、
  /// 順に書いて読み直す。途中で失敗したらそこで止まり、[IpcError.data] に書けた分が入る。
  ///
  /// `historyGoto` は、この下書きが適用済みの履歴のどの位置を開いたものか（§4.7・§4.21）。
  Future<ApplyResult> apply(List<ApplyChange> changes, {int? historyGoto}) async {
    final r = await api.request(
      IpcMethods.keymapApply,
      ApplyParams(changes: changes, historyGoto: historyGoto).toJson(),
    );
    return ApplyResult.fromJson((r as Map).cast());
  }

  // --- 適用済みの履歴（ipc.md §4.17〜§4.21） ---

  /// 今繋がっているキーボードの履歴の一覧と現在地。
  Future<HistoryListResult> historyList() async {
    final r = await api.request(IpcMethods.historyList);
    return HistoryListResult.fromJson((r as Map).cast());
  }

  /// 履歴1件（before / after を含む）。
  Future<HistoryEntry> historyGet(int id) async {
    final r = await api.request(IpcMethods.historyGet, {'id': id});
    return HistoryGetResult.fromJson((r as Map).cast()).entry;
  }

  /// デーモンの現在地から1つ戻す / 進める、または `id` の位置へ。**デーモンは書き込まず**、開くべき状態を返す。
  Future<HistoryMoveResult> historyMove(String method, [int? id]) async {
    final r = await api.request(method, {'id': ?id});
    return HistoryMoveResult.fromJson((r as Map).cast());
  }
}
