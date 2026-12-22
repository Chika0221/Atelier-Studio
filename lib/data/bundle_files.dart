import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// 選んだ `.atpack` の読み込み結果。
class PickedPack {
  const PickedPack({required this.name, required this.text});

  /// ファイル名（確認画面に出す）。
  final String name;
  final String text;
}

/// ファイルを読み書きできなかった（画面に出す文を持つ）。
class BundleFileException implements Exception {
  const BundleFileException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// `.atpack` を選ぶ・保存する口。ファイルの読み書きは GUI 側がして、デーモンには中身（JSON）だけを渡す
/// （デーモンに任意のパスを読み書きさせないため。ipc.md §4.28〜§4.30）。テストでは偽物に差し替える。
abstract interface class BundleFiles {
  /// ファイル選択ダイアログで `.atpack` を選んで読む。キャンセルなら `null`。
  Future<PickedPack?> pickPack();

  /// 保存先を選んで [text] を書く。書いたファイル名を返す。キャンセルなら `null`。
  Future<String?> savePack({required String suggestedName, required String text});
}

/// `.atpack` の大きさの上限（ipc.md §4.28 の 32 MiB に、整形の字下げの分の余裕を足した値）。
const int maxPackFileBytes = 40 * 1024 * 1024;

const XTypeGroup _packType = XTypeGroup(label: 'Atelier パック', extensions: ['atpack']);

/// `file_selector`（OS 標準のファイル選択ダイアログ）で選ぶ本物。
class FileSelectorBundleFiles implements BundleFiles {
  const FileSelectorBundleFiles();

  @override
  Future<PickedPack?> pickPack() async {
    final file = await openFile(acceptedTypeGroups: const [_packType]);
    if (file == null) return null;
    try {
      if (await file.length() > maxPackFileBytes) {
        throw const BundleFileException('ファイルが大きすぎます（40 MiB まで）');
      }
      return PickedPack(name: file.name, text: utf8.decode(await file.readAsBytes()));
    } on FormatException {
      throw const BundleFileException('テキスト（JSON）として読めません。.atpack ではないファイルかもしれません');
    } on FileSystemException catch (e) {
      throw BundleFileException('ファイルを読めません: ${e.message}');
    }
  }

  @override
  Future<String?> savePack({required String suggestedName, required String text}) async {
    final loc = await getSaveLocation(suggestedName: suggestedName, acceptedTypeGroups: const [_packType]);
    if (loc == null) return null;
    try {
      await File(loc.path).writeAsString(text);
    } on FileSystemException catch (e) {
      throw BundleFileException('ファイルに書けません: ${e.message}');
    }
    return loc.path.split(Platform.pathSeparator).last;
  }
}

final bundleFilesProvider = Provider<BundleFiles>((ref) => const FileSelectorBundleFiles());
