import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'connection_file.dart';
import 'messages.dart';

/// デーモンへの接続1本（TCP + JSON Lines、ipc.md §1〜§3）。
///
/// - 要求には接続ごとに 1 から増える `id` を振り、応答は `id` で突き合わせる（順序は問わない）
/// - イベントは [events] に流す
/// - 切断されたら [done] が完了し、待っている要求はすべて失敗する
class DaemonClient {
  DaemonClient._(this._socket, this.daemonVersion) {
    _sub = _socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine, onDone: _onDone, onError: (_) => _onDone(), cancelOnError: true);
    // 書き込み側のエラー（相手が切った後の write など）は受信側の切断として扱うので、ここでは握りつぶす。
    // 拾わないと未処理の例外になる。
    _socket.done.then((_) {}, onError: (_) => _onDone());
  }

  final Socket _socket;
  late final StreamSubscription<String> _sub;
  final _events = StreamController<IpcEvent>.broadcast();
  final _pending = <int, Completer<Object>>{};
  final _done = Completer<void>();
  int _nextId = 1;

  /// `hello` で受け取ったデーモンのバージョン。
  String daemonVersion;

  Stream<IpcEvent> get events => _events.stream;
  Future<void> get done => _done.future;
  bool get isClosed => _done.isCompleted;

  /// 接続して `hello` まで済ませる。
  ///
  /// 失敗したら [IpcError]（`unauthorized` / `version_mismatch`）か [SocketException] を投げる。
  static Future<DaemonClient> connect(
    ConnectionInfo info, {
    String host = '127.0.0.1',
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final socket = await Socket.connect(host, info.port, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    final client = DaemonClient._(socket, '');
    try {
      final result = await client.request(
        IpcMethods.hello,
        HelloParams(token: info.token, protocolVersion: ipcProtocolVersion, client: 'atelier_studio').toJson(),
        timeout,
      );
      client.daemonVersion = HelloResult.fromJson((result as Map).cast()).daemonVersion;
      return client;
    } catch (_) {
      await client.close();
      rethrow;
    }
  }

  /// 要求を送って result を返す。エラー応答なら [IpcError] を投げる。
  Future<Object> request(
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 15),
  ]) {
    if (isClosed) return Future.error(const IpcError('disconnected', 'デーモンとの接続が切れています'));
    final id = _nextId++;
    final completer = Completer<Object>();
    _pending[id] = completer;
    _socket.write('${jsonEncode(IpcRequest(id: id, method: method, params: params).toJson())}\n');
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw IpcError('timeout', '$method の応答がありません');
      },
    );
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    final Map<String, Object?> json;
    try {
      json = (jsonDecode(line) as Map).cast();
    } catch (_) {
      return; // 壊れた行は捨てる
    }
    switch (classifyMessage(json)) {
      case IpcMessageKind.response:
        final resp = IpcResponse.fromJson(json);
        final c = _pending.remove(resp.id);
        if (c == null) return;
        if (resp.error != null) {
          c.completeError(resp.error!);
        } else {
          c.complete(resp.result!);
        }
      case IpcMessageKind.event:
        _events.add(IpcEvent.fromJson(json));
      case IpcMessageKind.request:
      case IpcMessageKind.unknown:
        break;
    }
  }

  void _onDone() {
    if (_done.isCompleted) return;
    for (final c in _pending.values) {
      c.completeError(const IpcError('disconnected', 'デーモンとの接続が切れました'));
    }
    _pending.clear();
    _done.complete();
    _events.close();
  }

  Future<void> close() async {
    await _sub.cancel();
    _socket.destroy();
    _onDone();
  }
}
