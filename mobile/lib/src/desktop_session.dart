import 'api_client.dart';
import 'conversation.dart';
import 'models.dart';
import 'signing.dart';

/// 一个已配对桌面的会话封装：把协议 RPC 映射成业务方法（任务、审批、项目）。
class DesktopSession {
  DesktopSession(this.profile, {this.clientFactory});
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
  void dispose() {
    _disposed = true;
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
        timeout: const Duration(seconds: 6),
      );
      if (asJsonMap(result)['protocolVersion'] != 1) {
        throw const RemoteTransportException('无法确认电脑身份');
      }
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
      await _rpc('sessions/get', {
        'sessionId': previous.session.id,
        'cursor': previous.cursor,
        if (last != null && last.status == 'running' && last.id.isNotEmpty)
          'liveRunId': last.id,
      }),
    );
    if (data['unchanged'] == true) return previous;
    return ConversationDetail(data, previous: previous);
  }

  Future<String> sendConversation(
    String projectId,
    String content, {
    String? sessionId,
  }) async {
    final response = asJsonMap(
      await _rpc('sessions/send', {
        'projectId': projectId,
        'content': content,
        if (sessionId != null) 'sessionId': sessionId,
      }),
    );
    return response['sessionId'] as String;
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
