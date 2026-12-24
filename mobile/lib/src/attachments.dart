import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'api_client.dart';
import 'desktop_session.dart';
import 'models.dart';

/// 附件来源：拍照、相册或系统文件选择器。
enum AttachmentSourceKind { camera, gallery, file }

enum AttachmentState { uploading, uploaded, failed }

/// 输入框里的待发送附件：本地字节 + 上传状态（进度、失败原因、桌面附件 id）。
class ComposerAttachment {
  final String localId;
  final String name;
  final String mimeType;
  final int size;
  final bool isImage;
  final Uint8List? bytes;
  final String? localPath;
  final AttachmentState state;
  final double progress;
  final String? uploadId;
  final String? remoteId;
  final String? error;

  const ComposerAttachment({
    required this.localId,
    required this.name,
    required this.mimeType,
    required this.size,
    this.isImage = false,
    this.bytes,
    this.localPath,
    this.state = AttachmentState.uploading,
    this.progress = 0,
    this.uploadId,
    this.remoteId,
    this.error,
  });

  bool get isUploaded => state == AttachmentState.uploaded && remoteId != null;
  bool get isFailed => state == AttachmentState.failed;
  bool get isUploading => state == AttachmentState.uploading;

  String get sizeLabel => formatBytes(size);

  ComposerAttachment copyWith({
    AttachmentState? state,
    double? progress,
    String? uploadId,
    String? remoteId,
    String? error,
    bool clearError = false,
  }) => ComposerAttachment(
    localId: localId,
    name: name,
    mimeType: mimeType,
    size: size,
    isImage: isImage,
    bytes: bytes,
    localPath: localPath,
    state: state ?? this.state,
    progress: progress ?? this.progress,
    uploadId: uploadId ?? this.uploadId,
    remoteId: remoteId ?? this.remoteId,
    error: clearError ? null : (error ?? this.error),
  );
}

/// 本地选中的附件（来自相机 / 相册 / 文件选择器）。
class PickedAttachment {
  final String name;
  final String mimeType;
  final Uint8List? bytes;
  final String? path;
  final int size;
  final bool isImage;

  const PickedAttachment({
    required this.name,
    required this.mimeType,
    this.bytes,
    this.path,
    required this.size,
    this.isImage = false,
  });
}

/// 读取附件字节：优先内存数据，其次本地文件。
Uint8List? readAttachmentBytes(ComposerAttachment item) {
  if (item.bytes != null) return item.bytes;
  final path = item.localPath;
  if (path != null && path.isNotEmpty) {
    final file = File(path);
    if (file.existsSync()) return file.readAsBytesSync();
  }
  return null;
}

/// 桌面附件上限的本地预检：返回错误提示；通过时返回 null。
String? validateAttachmentLocally(
  PickedAttachment picked,
  RemoteAttachmentLimits limits,
) {
  if (picked.size <= 0) return '${picked.name}：内容为空';
  final max = picked.isImage ? limits.maxImageBytes : limits.maxFileBytes;
  if (picked.size > max) {
    return '${picked.name}：超过 ${formatBytes(max)} 上限';
  }
  return null;
}

/// 分块上传器：逐块发送、可取消、失败保留字节供重试。
class AttachmentUploader {
  AttachmentUploader(this.session, {this.onUpdate});

  final DesktopSession session;
  final void Function(ComposerAttachment item)? onUpdate;
  final Set<String> _canceled = <String>{};

  /// 上传一个附件：begin → chunk* → finish（带 sha256）。
  ///
  /// 返回带 remoteId 的已上传项；失败时返回 failed 状态（保留 bytes 供重试）。
  Future<ComposerAttachment> upload(
    ComposerAttachment item, {
    required String projectId,
    String? sessionId,
    String? draftId,
  }) async {
    _canceled.remove(item.localId);
    try {
      final bytes = readAttachmentBytes(item);
      if (bytes == null) {
        return _failed(item, '无法读取附件内容');
      }
      if (!session.supportsAttachments) {
        return _failed(item, '电脑端不支持发送附件，请升级电脑端');
      }
      final limits = session.attachmentLimits ?? const RemoteAttachmentLimits();
      final max = item.isImage ? limits.maxImageBytes : limits.maxFileBytes;
      if (bytes.length > max) {
        return _failed(item, '超过 ${formatBytes(max)} 上限');
      }
      final begin = await session.beginAttachment(
        projectId: projectId,
        name: item.name,
        mimeType: item.mimeType,
        size: bytes.length,
        sessionId: sessionId,
        draftId: sessionId == null ? draftId : null,
      );
      var current = _emit(
        item.copyWith(
          uploadId: begin.uploadId,
          state: AttachmentState.uploading,
          progress: 0,
          clearError: true,
        ),
      );
      final chunkSize = begin.chunkSize > 0
          ? begin.chunkSize
          : limits.chunkSize;
      var index = 0;
      for (var offset = 0; offset < bytes.length; offset += chunkSize) {
        if (_canceled.contains(item.localId)) {
          await _abortQuietly(begin.uploadId);
          return _failed(current, '已取消上传');
        }
        final end = offset + chunkSize < bytes.length
            ? offset + chunkSize
            : bytes.length;
        final slice = bytes.sublist(offset, end);
        final next = await session.uploadAttachmentChunk(
          uploadId: begin.uploadId,
          index: index,
          dataBase64: base64Encode(slice),
        );
        index = next;
        current = _emit(
          current.copyWith(
            progress: end / bytes.length,
            state: AttachmentState.uploading,
          ),
        );
      }
      if (_canceled.contains(item.localId)) {
        await _abortQuietly(begin.uploadId);
        return _failed(current, '已取消上传');
      }
      final digest = sha256.convert(bytes).toString();
      final info = await session.finishAttachment(
        uploadId: begin.uploadId,
        sha256: digest,
      );
      session.rememberUpload(info.id, bytes);
      return _emit(
        current.copyWith(
          state: AttachmentState.uploaded,
          progress: 1,
          remoteId: info.id,
          clearError: true,
        ),
      );
    } on RemoteApiException catch (e) {
      return _failed(item, e.message);
    } on RemoteTransportException catch (e) {
      return _failed(item, e.message);
    } catch (e) {
      return _failed(item, '$e');
    }
  }

  /// 取消上传：标记后由上传循环中止并清理桌面临时文件。
  Future<void> cancel(ComposerAttachment item) async {
    _canceled.add(item.localId);
    final uploadId = item.uploadId;
    if (uploadId != null) await _abortQuietly(uploadId);
  }

  ComposerAttachment _failed(ComposerAttachment item, String message) {
    final current = item.copyWith(
      state: AttachmentState.failed,
      error: message,
    );
    return _emit(current);
  }

  ComposerAttachment _emit(ComposerAttachment item) {
    onUpdate?.call(item);
    return item;
  }

  Future<void> _abortQuietly(String uploadId) async {
    try {
      await session.abortAttachment(uploadId);
    } catch (_) {
      // 取消失败不影响本地状态：桌面会按过期清理。
    }
  }
}
