import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import 'attachments.dart';

/// 系统选择器封装：拍照、相册、文件。返回统一的 [PickedAttachment]。
class AttachmentPicker {
  static final ImagePicker _images = ImagePicker();

  static Future<List<PickedAttachment>> pick(AttachmentSourceKind kind) async {
    switch (kind) {
      case AttachmentSourceKind.camera:
        return _camera();
      case AttachmentSourceKind.gallery:
        return _gallery();
      case AttachmentSourceKind.file:
        return _files();
    }
  }

  static Future<List<PickedAttachment>> _camera() async {
    final shot = await _images.pickImage(
      source: ImageSource.camera,
      maxWidth: 2048,
      maxHeight: 2048,
      imageQuality: 85,
    );
    if (shot == null) return const <PickedAttachment>[];
    final bytes = await shot.readAsBytes();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    return [
      PickedAttachment(
        name: 'photo-$stamp.${_extension(shot.name, 'jpg')}',
        mimeType: _mimeForName(shot.name, fallback: 'image/jpeg'),
        bytes: bytes,
        path: shot.path,
        size: bytes.length,
        isImage: true,
      ),
    ];
  }

  static Future<List<PickedAttachment>> _gallery() async {
    final shots = await _images.pickMultiImage(
      maxWidth: 2048,
      maxHeight: 2048,
      imageQuality: 85,
    );
    final result = <PickedAttachment>[];
    for (final shot in shots) {
      final bytes = await shot.readAsBytes();
      result.add(
        PickedAttachment(
          name: _baseName(shot.name, fallback: 'image-${result.length + 1}.jpg'),
          mimeType: _mimeForName(shot.name, fallback: 'image/jpeg'),
          bytes: bytes,
          path: shot.path,
          size: bytes.length,
          isImage: true,
        ),
      );
    }
    return result;
  }

  static Future<List<PickedAttachment>> _files() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      withData: true,
    );
    if (result == null) return const <PickedAttachment>[];
    final picked = <PickedAttachment>[];
    for (final file in result.files) {
      final bytes = file.bytes;
      if (bytes == null) continue;
      final name = _baseName(file.name, fallback: 'file');
      picked.add(
        PickedAttachment(
          name: name,
          mimeType: _mimeForName(name),
          bytes: bytes,
          path: file.path,
          size: bytes.length,
          isImage: _mimeForName(name).startsWith('image/'),
        ),
      );
    }
    return picked;
  }

  static String _baseName(String value, {required String fallback}) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return fallback;
    final slash = trimmed.lastIndexOf('/');
    return slash >= 0 ? trimmed.substring(slash + 1) : trimmed;
  }

  static String _extension(String name, String fallback) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return fallback;
    return name.substring(dot + 1).toLowerCase();
  }

  static String _mimeForName(String name, {String fallback = ''}) {
    final ext = _extension(name, '');
    switch (ext) {
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      case 'pdf':
        return 'application/pdf';
      case 'txt':
        return 'text/plain';
      case 'md':
        return 'text/markdown';
      case 'json':
        return 'application/json';
      case 'csv':
        return 'text/csv';
      case 'zip':
        return 'application/zip';
      default:
        return fallback;
    }
  }
}
