import 'attachment_cache.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'api_client.dart';
import 'conversation.dart';
import 'models.dart';
import 'signing.dart';

/// 一个已配对桌面的会话封装：把协议 RPC 映射成业务方法（任务、审批、项目）。
class DesktopSession {
  DesktopSession(this.profile, {this.clientFactory, AttachmentCache? cache})
    : _files = cache ?? AttachmentCache(profile);
  final AttachmentCache _files;
  final RemoteApiClient Function(BridgeEndpoint)? clientFactory;

  DesktopProfile profile;

  DeviceIdentity get identity =>
      DeviceIdentity(publicKeyB64: profile.publicKeyB64);

  RemoteApiClient _client(BridgeEndpoint ep) =>
      clientFactory?.call(ep) ??
      RemoteApiClient(endpointId: ep.endpointId, ticket: ep.ticket);
  RemoteApiClient? _api;
  bool _disposed = false;
  Future<RemoteApiClient>? _opening;

  /// 桌面在 `hello` 里声明的能力与上限；未连接前为 null。
  RemoteHelloInfo? _hello;
  RemoteHelloInfo? get hello => _hello;
  bool get supportsAttachments => _hello?.supportsAttachments ?? false;
  bool get supportsTurnChanges => _hello?.supportsTurnChanges ?? false;
  RemoteAttachmentLimits? get attachmentLimits => _hello?.attachments;

  void dispose() {
    _disposed = true;
    _recentFiles.clear();
    _api?.close();
  }

  Future<RemoteApiClient> _open() async {
    final endpoint = profile.selectedEndpoint;
    if (endpoint == null || !endpoint.isIroh || endpoint.ticket.isEmpty) {
      throw const RemoteTransportException('本机档案缺少连接信息，请重新扫码配对。');
    }
    final client = _client(endpoint);
    try {
      if (_disposed) throw const RemoteTransportException('连接已关闭');
      final result = await client.rpc(
        identity: identity,
        deviceId: profile.id,
        method: 'hello',
        timeout: const Duration(seconds: 12),
      );
      final info = RemoteHelloInfo.fromJson(asJsonMap(result));
      if (info.protocolVersion != 1) {
        throw const RemoteTransportException('无法确认电脑身份');
      }
      _hello = info;
      if (_disposed) throw const RemoteTransportException('连接已关闭');
      return _api = client;
    } catch (_) {
      client.close();
      rethrow;
    }
  }

  Future<dynamic> _rpc(
    String method, [
    Object? params,
    String? requestId,
    Duration timeout = const Duration(seconds: 12),
  ]) async {
    if (_disposed) throw const RemoteTransportException('连接已关闭');
    final client =
        _api ??
        await (_opening ??= _open().whenComplete(() => _opening = null));
    if (_disposed) throw const RemoteTransportException('连接已关闭');
    return client.rpc(
      identity: identity,
      deviceId: profile.id,
      method: method,
      params: params,
      requestId: requestId,
      timeout: timeout,
    );
  }

  Future<dynamic> _optionalList(String method, Object? params) async {
    try {
      return await _rpc(method, params);
    } on RemoteApiException catch (e) {
      if (e.code == 'REMOTE_PERMISSION_DENIED') return const [];
      rethrow;
    }
  }

  Future<ConversationList> conversations() async {
    try {
      return ConversationList.parse(asJsonMap(await _rpc('sessions/list')));
    } on RemoteApiException catch (e) {
      if (e.code == 'REMOTE_METHOD_UNKNOWN') return const ConversationList();
      rethrow;
    }
  }

  Future<ConversationDetail> conversation(String id) async =>
      ConversationDetail(
        asJsonMap(await _rpc('sessions/get', {'sessionId': id})),
      );

  Future<ConversationDetail> watchConversation(
    ConversationDetail previous,
  ) async {
    final last = previous.turns.lastOrNull;
    final data = asJsonMap(
      await _rpc(
        'sessions/get',
        {
          'sessionId': previous.session.id,
          'cursor': previous.cursor,
          if (last != null && last.status == 'running' && last.id.isNotEmpty)
            'liveRunId': last.id,
        },
        null,
        // 长轮询在运行中会话最多挂起约 6 秒，外层超时要覆盖原生重试与重建连接。
        const Duration(seconds: 25),
      ),
    );
    if (data['unchanged'] == true) return previous;
    return ConversationDetail(data, previous: previous);
  }

  Future<String> sendConversation(
    String projectId,
    String content, {
    String? sessionId,
    List<String> attachmentIds = const <String>[],
    String? draftId,
    String? requestId,
  }) async {
    final response = asJsonMap(
      await _rpc('sessions/send', {
        'projectId': projectId,
        'content': content,
        if (sessionId != null) 'sessionId': sessionId,
        if (attachmentIds.isNotEmpty) 'attachmentIds': attachmentIds,
        if (draftId != null) 'draftId': draftId,
      }, requestId),
    );
    final id = response['sessionId'] as String;
    // 新会话的草稿附件落盘后会换 ID，按发送结果的会话、轮次与附件顺序关联。
    final run = response['runId'];
    if (run is String && run.isNotEmpty) {
      for (final (index, key) in attachmentIds.indexed) {
        final bytes = _recentFiles.remove(('upload', key, 0));
        if (bytes != null) {
          _recentFiles[(id, run, index)] = bytes;
          await _files.save(id, run, index, bytes);
        }
      }
    }
    return id;
  }

  final _recentFiles = <(String, String, int), Uint8List>{};

  void rememberUpload(String id, Uint8List bytes) {
    if (_disposed) return;
    _recentFiles[('upload', id, 0)] = bytes;
    var size = _recentFiles.values.fold<int>(0, (n, b) => n + b.length);
    while (size > 32 * 1024 * 1024 || _recentFiles.length > 24) {
      size -= _recentFiles.remove(_recentFiles.keys.first)!.length;
    }
  }

  Future<Uint8List> readAttachment(
    String sessionId,
    String turnId,
    int index,
    RemoteAttachmentInfo item, {
    required bool Function() cancelled,
    required void Function(double) progress,
  }) async {
    if (item.size <= 0 || item.size > 20 * 1024 * 1024) {
      throw const FormatException('文件大小无效');
    }
    final local =
        _recentFiles[(sessionId, turnId, index)] ??
        await _files.read(sessionId, turnId, index, item.size);
    if (local != null && local.length == item.size) return local;
    final bytes = Uint8List(item.size);
    var offset = 0;
    while (offset < item.size) {
      if (cancelled()) throw const RemoteTransportException('已取消');
      // 桌面升级后底层连接可能已恢复，但首次 hello 的能力列表仍是旧的。
      final Map<String, dynamic> result;
      try {
        result = asJsonMap(
          await _rpc('attachments/read', {
            'sessionId': sessionId,
            'turnId': turnId,
            'attachmentId': item.id,
            'offset': offset,
          }),
        );
      } on RemoteApiException catch (e) {
        if (e.code != 'REMOTE_METHOD_UNKNOWN') rethrow;
        throw const RemoteApiException(
          'REMOTE_METHOD_UNKNOWN',
          '当前连接的电脑不支持读取历史附件，请更新并重启电脑端 Nioma 后重试',
        );
      }
      final chunk = base64Decode(result['data'] as String);
      if (result['offset'] != offset ||
          result['size'] != item.size ||
          chunk.isEmpty ||
          offset + chunk.length > item.size) {
        throw const FormatException('附件内容不完整，请重试');
      }
      bytes.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
      progress(offset / item.size);
    }
    await _files.save(sessionId, turnId, index, bytes);
    return bytes;
  }

  /* ------------------------------ 附件上传 ------------------------------ */

  /// 开始一次分块上传：返回 uploadId、块大小与过期时间。
  Future<AttachmentBeginResult> beginAttachment({
    required String projectId,
    required String name,
    required int size,
    String? mimeType,
    String? sessionId,
    String? draftId,
  }) async {
    final result = await _rpc('attachments/begin', {
      'name': name,
      'size': size,
      'projectId': projectId,
      if (mimeType != null && mimeType.isNotEmpty) 'mimeType': mimeType,
      if (sessionId != null) 'sessionId': sessionId,
      if (draftId != null) 'draftId': draftId,
    });
    return AttachmentBeginResult.fromJson(asJsonMap(result));
  }

  /// 上传一个分块（base64），返回桌面期望的下一个序号。
  Future<int> uploadAttachmentChunk({
    required String uploadId,
    required int index,
    required String dataBase64,
  }) async {
    final result = asJsonMap(
      await _rpc(
        'attachments/chunk',
        {'uploadId': uploadId, 'index': index, 'data': dataBase64},
        null,
        const Duration(seconds: 25),
      ),
    );
    final next = result['nextIndex'];
    return next is int ? next : index + 1;
  }

  /// 完成上传：桌面校验总长度与摘要后返回附件元信息。
  Future<RemoteAttachmentInfo> finishAttachment({
    required String uploadId,
    String? sha256,
  }) async {
    final result = asJsonMap(
      await _rpc(
        'attachments/finish',
        {
          'uploadId': uploadId,
          if (sha256 != null && sha256.isNotEmpty) 'sha256': sha256,
        },
        null,
        const Duration(seconds: 25),
      ),
    );
    return RemoteAttachmentInfo.fromJson(asJsonMap(result['attachment']));
  }

  Future<bool> abortAttachment(String uploadId) async {
    final result = asJsonMap(
      await _rpc('attachments/abort', {'uploadId': uploadId}),
    );
    return result['aborted'] == true;
  }

  /* ---------------------------- 按轮次改动 ---------------------------- */

  /// 某一轮的改动列表与真实自动验收记录（能力 turn-changes）。
  Future<TurnChanges> turnChanges({
    required String sessionId,
    required String turnId,
    String? cursor,
  }) async {
    final result = await _rpc('changes/list', {
      'sessionId': sessionId,
      'turnId': turnId,
      if (cursor != null) 'cursor': cursor,
    });
    return TurnChanges.fromJson(asJsonMap(result));
  }

  /// 单个改动文件的一段统一 Diff。
  Future<ChangeDiffSegment> changeDiff({
    required String sessionId,
    required String turnId,
    required String changeId,
    String? cursor,
  }) async {
    final result = await _rpc('changes/get', {
      'sessionId': sessionId,
      'turnId': turnId,
      'changeId': changeId,
      if (cursor != null) 'cursor': cursor,
    });
    return ChangeDiffSegment.fromJson(asJsonMap(result));
  }

  Future<int> helloVersion() async {
    final result = await _rpc('hello');
    if (result is Map && result['protocolVersion'] is int) {
      return result['protocolVersion'] as int;
    }
    return 0;
  }

  /// 电脑端保存的电脑名称与当前设备名称；旧版电脑或不可用时返回 null。
  Future<RemoteProfileNames?> getProfileNames() async {
    try {
      final result = await _rpc('profile/get');
      final names = RemoteProfileNames.fromJson(asJsonMap(result));
      if (names.desktopName.isEmpty || names.deviceName.isEmpty) return null;
      return names;
    } catch (_) {
      return null;
    }
  }

  /// 修改电脑名称和/或当前设备名称（保存到电脑端并同步另一端）。
  Future<RemoteProfileNames> updateProfileNames({
    String? desktopName,
    String? deviceName,
  }) async {
    final result = await _rpc('profile/update', {
      if (desktopName != null) 'desktopName': desktopName,
      if (deviceName != null) 'deviceName': deviceName,
    });
    return RemoteProfileNames.fromJson(asJsonMap(result));
  }

  Future<List<RemoteProjectSummary>> listProjects() async {
    final result = await _rpc('projects/list');
    return (result as List? ?? const [])
        .whereType<Map>()
        .map((item) => RemoteProjectSummary.fromJson(asJsonMap(item)))
        .where((project) => project.id.isNotEmpty)
        .toList();
  }

  /// 重命名会话：只改显示名，返回桌面端保存后的标题（桌面会压空白并限长）。
  Future<String> renameConversation(String sessionId, String title) async {
    final result = await _rpc('sessions/rename', {
      'sessionId': sessionId,
      'title': title,
    });
    final saved = asJsonMap(result)['title'];
    return saved is String && saved.isNotEmpty ? saved : title.trim();
  }

  /// 星标 / 取消星标会话：纯标记，不影响顺序与归档。
  Future<void> setConversationStarred(String sessionId, bool starred) async {
    await _rpc('sessions/setStarred', {
      'sessionId': sessionId,
      'starred': starred,
    });
  }

  /// 归档 / 取消归档会话：只改分组标记，不删对话。
  Future<void> setConversationArchived(String sessionId, bool archived) async {
    await _rpc('sessions/setArchived', {
      'sessionId': sessionId,
      'archived': archived,
    });
  }

  /// 删除会话：桌面端把名下子会话一并移除（只删索引，磁盘记录保留）。
  /// 返回真实被移除的会话 id（含级联子会话）。
  Future<List<String>> removeConversation(String sessionId) async {
    final result = await _rpc('sessions/remove', {'sessionId': sessionId});
    final removed = asJsonMap(result)['removed'];
    return [
      if (removed is List)
        for (final item in removed)
          if (item is String) item,
    ];
  }

  /// 重命名项目：只改显示名，返回更新后的项目摘要。
  Future<RemoteProjectSummary> renameProject(
    String projectId,
    String name,
  ) async {
    final result = await _rpc('projects/rename', {
      'projectId': projectId,
      'name': name,
    });
    return RemoteProjectSummary.fromJson(asJsonMap(result));
  }

  Future<List<WorkerTask>> listTasks({String? projectId, int? limit}) async {
    final params = <String, dynamic>{
      if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
      if (limit != null) 'limit': limit,
    };
    final result = await _optionalList(
      'tasks/list',
      params.isEmpty ? null : params,
    );
    return (result as List? ?? const [])
        .whereType<Map>()
        .map((item) => WorkerTask.fromJson(asJsonMap(item)))
        .where((task) => task.id.isNotEmpty)
        .toList();
  }

  Future<WorkerTask> getTask(String taskId) async {
    final result = await _rpc('tasks/get', {'taskId': taskId});
    return WorkerTask.fromJson(asJsonMap(result));
  }

  /// 只读任务提交：requestId 为幂等键，重试时复用同一 requestId 与同一内容。
  /// 有效期由调用方给出（毫秒时间戳，需在桌面允许的 5 分钟窗口内）。
  Future<WorkerTask> submitTask({
    required String requestId,
    required String projectId,
    required String title,
    required String description,
    List<String> acceptanceCriteria = const <String>[],
    String mode = 'readonly',
    required int expiresAt,
  }) async {
    final params = <String, dynamic>{
      'requestId': requestId,
      'projectId': projectId,
      'title': title,
      'description': description,
      if (acceptanceCriteria.isNotEmpty)
        'acceptanceCriteria': acceptanceCriteria,
      'mode': mode,
      'expiresAt': expiresAt,
    };
    final result = await _rpc('tasks/submit', params, requestId);
    return WorkerTask.fromJson(asJsonMap(result));
  }

  Future<WorkerTask> cancelTask(String taskId) async {
    final result = await _rpc('tasks/cancel', {'taskId': taskId});
    return WorkerTask.fromJson(asJsonMap(result));
  }

  /// 待处理交互（审批 / 提问 / 方案）：电脑上所有项目与对话。
  Future<List<RemoteInteractionEntry>> listInteractions({
    String? taskId,
    String? projectId,
    String? sessionId,
  }) async {
    final params = <String, dynamic>{
      if (taskId != null && taskId.isNotEmpty) 'taskId': taskId,
      if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
      if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
    };
    final result = await _optionalList(
      'interactions/list',
      params.isEmpty ? null : params,
    );
    return (result as List? ?? const [])
        .whereType<Map>()
        .map((item) => RemoteInteractionEntry.fromJson(asJsonMap(item)))
        .where((entry) => entry.id.isNotEmpty)
        .toList();
  }

  /// 进行中任务的实时进度；没有进行中的 run 时返回 null。
  Future<RemoteTaskProgress?> getTaskProgress(String taskId) async {
    final result = await _rpc('tasks/progress', {'taskId': taskId});
    if (result is Map) return RemoteTaskProgress.fromJson(asJsonMap(result));
    return null;
  }

  /// 向任务追加消息（同一会话继续 / 返工）；仅自己提交的任务可用。
  Future<WorkerTask> sendMessage(String taskId, String content) async {
    final result = await _rpc('tasks/message', {
      'taskId': taskId,
      'content': content,
    });
    return WorkerTask.fromJson(asJsonMap(result));
  }

  /// 回应一个待处理交互：审批 approve/deny，方案 approve/reject（可带 feedback），
  /// 提问传 answers（每题一行）。对话里的交互需带 [sessionId] 绑定会话。
  Future<RemoteInteractionRespondResult> respondInteraction({
    required String interactionId,
    required String kind,
    String? sessionId,
    String? decision,
    List<List<String>>? answers,
    String? feedback,
  }) async {
    final result = await _rpc('interactions/respond', {
      'interactionId': interactionId,
      'kind': kind,
      if (sessionId != null) 'sessionId': sessionId,
      if (decision != null) 'decision': decision,
      if (answers != null) 'answers': answers,
      if (feedback != null) 'feedback': feedback,
    });
    return RemoteInteractionRespondResult.fromJson(asJsonMap(result));
  }
}
