import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'models.dart';

/// 每次配对独立的应用私有缓存。轮次内附件顺序固定，草稿转正式时 ID 会变。
class AttachmentCache {
  AttachmentCache(DesktopProfile profile, {this.root = getTemporaryDirectory})
    : scope = _hash([profile.desktopFingerprint, profile.id, profile.pairedAt]);

  final Future<Directory> Function() root;
  final String scope;
  static String _hash(Object value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();
  Future<Directory> _dir() async =>
      Directory('${(await root()).path}/nioma-files-v1/$scope');
  String _name(String session, String turn, int index) =>
      '${_hash(session)}-${_hash([turn, index])}';

  Future<Uint8List?> read(
    String session,
    String turn,
    int index,
    int size,
  ) async {
    try {
      final file = File(
        '${(await _dir()).path}/${_name(session, turn, index)}',
      );
      if (await file.length() != size) return null;
      final bytes = await file.readAsBytes();
      if (bytes.length == size) return bytes;
    } catch (_) {
      // 系统可能已回收缓存。
    }
    return null;
  }

  Future<void> save(
    String session,
    String turn,
    int index,
    Uint8List bytes,
  ) async {
    try {
      final dir = await (await _dir()).create(recursive: true);
      final path = '${dir.path}/${_name(session, turn, index)}';
      final tmp = File('$path.${DateTime.now().microsecondsSinceEpoch}.tmp');
      await tmp.writeAsBytes(bytes);
      await tmp.rename(path);
      final files = <(File, FileStat)>[];
      await for (final f in dir.list(followLinks: false)) {
        if (f is File) files.add((f, await f.stat()));
      }
      files.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      var total = 0;
      for (final (file, stat) in files) {
        total += stat.size;
        if (total > 128 * 1024 * 1024) await file.delete();
      }
    } catch (_) {
      // 磁盘不足时不影响已完成的发送或预览。
    }
  }

  Future<void> remove(String? session) async {
    try {
      final dir = await _dir();
      if (session == null) {
        await dir.delete(recursive: true);
        return;
      }
      final prefix = '${dir.path}/${_hash(session)}-';
      await for (final f in dir.list(followLinks: false)) {
        if (f is File && f.path.startsWith(prefix)) await f.delete();
      }
    } catch (_) {}
  }
}
