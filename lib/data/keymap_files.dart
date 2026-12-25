import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// 選んだキーマップのファイル。
class PickedKeymap {
  const PickedKeymap({required this.name, required this.text});

  final String name;
  final String text;
}

/// ファイルを読み書きできなかった（画面に出す文を持つ）。
class KeymapFileException implements Exception {
  const KeymapFileException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// キーマップの YAML を選ぶ・保存する口。テストでは偽物に差し替える。
abstract interface class KeymapFiles {
  /// ファイル選択ダイアログで YAML を選んで読む。キャンセルなら `null`。
  Future<PickedKeymap?> pickKeymap();

  /// 保存先を選んで [text] を書く。書いたファイル名を返す。キャンセルなら `null`。
  Future<String?> saveKeymap({required String suggestedName, required String text});
}

/// 読み込むファイルの上限。32 レイヤー × 200 キーでも 200 KiB に届かない。
const int maxKeymapFileBytes = 1024 * 1024;

const XTypeGroup _yamlType = XTypeGroup(label: 'キーマップ（YAML）', extensions: ['yaml', 'yml']);

/// `file_selector`（OS 標準のファイル選択ダイアログ）で選ぶ本物。
class FileSelectorKeymapFiles implements KeymapFiles {
  const FileSelectorKeymapFiles();

  @override
  Future<PickedKeymap?> pickKeymap() async {
    final file = await openFile(acceptedTypeGroups: const [_yamlType]);
    if (file == null) return null;
    try {
      if (await file.length() > maxKeymapFileBytes) {
        throw const KeymapFileException('ファイルが大きすぎます（1 MiB まで）');
      }
      return PickedKeymap(name: file.name, text: utf8.decode(await file.readAsBytes()));
    } on FormatException {
      throw const KeymapFileException('テキスト（UTF-8）として読めません');
    } on FileSystemException catch (e) {
      throw KeymapFileException('ファイルを読めません: ${e.message}');
    }
  }

  @override
  Future<String?> saveKeymap({required String suggestedName, required String text}) async {
    final loc = await getSaveLocation(suggestedName: suggestedName, acceptedTypeGroups: const [_yamlType]);
    if (loc == null) return null;
    try {
      await File(loc.path).writeAsString(text);
    } on FileSystemException catch (e) {
      throw KeymapFileException('ファイルに書けません: ${e.message}');
    }
    return loc.path.split(Platform.pathSeparator).last;
  }
}

final keymapFilesProvider = Provider<KeymapFiles>((ref) => const FileSelectorKeymapFiles());
