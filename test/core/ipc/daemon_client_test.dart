// 偽のデーモン（ServerSocket）を立てて、hello・要求と応答の突き合わせ・イベント・切断を確かめる。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:atelier_studio/core/ipc/connection_file.dart';
import 'package:atelier_studio/core/ipc/daemon_client.dart';
import 'package:atelier_studio/core/ipc/messages.dart';
import 'package:flutter_test/flutter_test.dart';

const _token = 'abc';

Future<(ServerSocket, Future<Socket>)> _fakeDaemon(
  FutureOr<void> Function(Map<String, Object?> req, void Function(Object) send) onRequest,
) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final first = Completer<Socket>();
  server.listen((s) {
    if (!first.isCompleted) first.complete(s);
    void send(Object msg) => s.write('${jsonEncode(msg)}\n');
    s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen((line) async {
      final req = (jsonDecode(line) as Map).cast<String, Object?>();
      if (req['method'] == 'hello') {
        final p = (req['params'] as Map);
        if (p['token'] != _token) {
          send({
            'id': req['id'],
            'error': {'code': 'unauthorized', 'message': 'token mismatch'},
          });
          await s.close();
          return;
        }
        send({
          'id': req['id'],
          'result': {'protocol_version': 1, 'daemon_version': '0.1.0'},
        });
        return;
      }
      await onRequest(req, send);
    });
  });
  return (server, first.future);
}

ConnectionInfo _info(ServerSocket s, {String token = _token}) =>
    ConnectionInfo(protocolVersion: 1, port: s.port, token: token, pid: 1);

void main() {
  test('hello して、応答を id で突き合わせる（順序が入れ替わっても）', () async {
    final pending = <Map<String, Object?>>[];
    late void Function(Object) sendLater;
    final (server, _) = await _fakeDaemon((req, send) {
      pending.add(req);
      sendLater = send;
      if (pending.length == 2) {
        // 2 本目を先に返す
        for (final r in pending.reversed) {
          sendLater({
            'id': r['id'],
            'result': {'method': r['method']},
          });
        }
      }
    });
    final c = await DaemonClient.connect(_info(server));
    expect(c.daemonVersion, '0.1.0');
    final a = c.request(IpcMethods.keyboardGet);
    final b = c.request(IpcMethods.keymapGet);
    expect(((await a) as Map)['method'], 'keyboard.get');
    expect(((await b) as Map)['method'], 'keymap.get');
    await c.close();
    await server.close();
  });

  test('エラー応答は IpcError、イベントは events に流れる', () async {
    final (server, sock) = await _fakeDaemon((req, send) {
      send({
        'id': req['id'],
        'error': {'code': 'conflict', 'message': 'x'},
      });
    });
    final c = await DaemonClient.connect(_info(server));
    final events = <IpcEvent>[];
    c.events.listen(events.add);
    (await sock).write(
      '${jsonEncode({
        'event': 'keymap.changed',
        'data': {'layer': 0, 'row': 1, 'col': 2, 'keycode': 4},
      })}\n',
    );
    await expectLater(
      c.request(IpcMethods.keymapSetKey, const {}),
      throwsA(isA<IpcError>().having((e) => e.code, 'code', 'conflict')),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(events.single, isA<KeymapChangedEvent>());
    await c.close();
    await server.close();
  });

  test('トークンが違えば unauthorized', () async {
    final (server, _) = await _fakeDaemon((_, _) {});
    await expectLater(
      DaemonClient.connect(_info(server, token: 'bad')),
      throwsA(isA<IpcError>().having((e) => e.code, 'code', IpcError.unauthorized)),
    );
    await server.close();
  });

  test('切断されると待っている要求は失敗し、done が完了する', () async {
    final (server, sock) = await _fakeDaemon((_, _) {});
    final c = await DaemonClient.connect(_info(server));
    final f = c.request(IpcMethods.keymapGet);
    (await sock).destroy();
    await expectLater(f, throwsA(isA<IpcError>()));
    await c.done;
    expect(c.isClosed, isTrue);
    await server.close();
  });

  test('設定ディレクトリの決め方', () {
    expect(atelierConfigDir({'ATELIER_CONFIG_DIR': '/x'}), '/x');
    expect(atelierConfigDir({'XDG_CONFIG_HOME': '/c', 'HOME': '/h'}), '/c/atelier');
    expect(atelierConfigDir({'HOME': '/h'}), '/h/.config/atelier');
  });
}
