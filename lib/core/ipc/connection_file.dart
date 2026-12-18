import 'dart:convert';
import 'dart:io';

/// デーモンの接続ファイル（`daemon.json`、ipc.md §1.1）。
class ConnectionInfo {
  const ConnectionInfo({required this.protocolVersion, required this.port, required this.token, required this.pid});

  final int protocolVersion;
  final int port;
  final String token;
  final int pid;

  factory ConnectionInfo.fromJson(Map<String, Object?> j) => ConnectionInfo(
    protocolVersion: j['protocol_version'] as int,
    port: j['port'] as int,
    token: j['token'] as String,
    pid: j['pid'] as int,
  );
}

/// 接続ファイルが無い・読めない。
class ConnectionFileMissing implements Exception {
  const ConnectionFileMissing(this.path);
  final String path;
  @override
  String toString() => '$path がありません';
}

/// 設定ディレクトリ（デーモンと同じ規則）。
///
/// `ATELIER_CONFIG_DIR` → `APPDATA/atelier`（Windows）→ `XDG_CONFIG_HOME/atelier` → `HOME/.config/atelier`。
/// OS の分岐（`Platform.isWindows`）は書かず、環境変数のあるなしだけで決める
/// （docs/directory-structure.md §1 方針4）。
String atelierConfigDir([Map<String, String>? env]) {
  final e = env ?? Platform.environment;
  String? nonEmpty(String key) => (e[key]?.isNotEmpty ?? false) ? e[key] : null;

  final override = nonEmpty('ATELIER_CONFIG_DIR');
  if (override != null) return override;
  final appData = nonEmpty('APPDATA');
  if (appData != null) return '$appData${Platform.pathSeparator}atelier';
  final xdg = nonEmpty('XDG_CONFIG_HOME');
  if (xdg != null) return '$xdg/atelier';
  final home = nonEmpty('HOME') ?? '.';
  return '$home/.config/atelier';
}

/// `daemon.json` を読む。
Future<ConnectionInfo> readConnectionFile({String? dir}) async {
  final path = '${dir ?? atelierConfigDir()}${Platform.pathSeparator}daemon.json';
  final file = File(path);
  if (!await file.exists()) throw ConnectionFileMissing(path);
  final json = jsonDecode(await file.readAsString()) as Map<String, Object?>;
  return ConnectionInfo.fromJson(json);
}
