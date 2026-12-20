import 'api_client.dart';
import 'models.dart';
import 'signing.dart';

/// 一个已配对桌面的会话封装：把协议 RPC 映射成业务方法（任务、审批、项目）。
class DesktopSession {
  DesktopSession(this.profile);

  final DesktopProfile profile;

  DeviceIdentity get identity =>
      DeviceIdentity(seedB64: profile.identitySeedB64, publicKeyB64: profile.publicKeyB64);

  late final RemoteApiClient _api = RemoteApiClient(
    baseUrl: profile.baseUrl,
    certFingerprint: profile.certFingerprint,
    clientCertPem: profile.clientCertPem,
    clientKeyPem: profile.tlsPrivateKeyPem,
  );

  RemoteApiClient get api => _api;

  /// 释放复用的连接（切换线路 / 关闭页面时调用）。
  void dispose() {
    _api.close();
  }

  Future<dynamic> _rpc(String method, [Object? params, String? requestId]) => api.rpc(
        identity: identity,
        deviceId: profile.id,
        method: method,
        params: params,
        requestId: requestId,
      );

  Future<int> helloVersion() async {
    final result = await _rpc('hello');
    if (result is Map && result['protocolVersion'] is int) {
      return result['protocolVersion'] as int;
    }
    return 0;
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
    final result = await _rpc('tasks/list', params.isEmpty ? null : params);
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
      if (acceptanceCriteria.isNotEmpty) 'acceptanceCriteria': acceptanceCriteria,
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

  Future<List<RemoteApprovalEntry>> listApprovals({String? taskId, String? projectId}) async {
    final params = <String, dynamic>{
      if (taskId != null && taskId.isNotEmpty) 'taskId': taskId,
      if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
    };
    final result = await _rpc('approvals/list', params.isEmpty ? null : params);
    return (result as List? ?? const [])
        .whereType<Map>()
        .map((item) => RemoteApprovalEntry.fromJson(asJsonMap(item)))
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
    final result = await _rpc('tasks/message', {'taskId': taskId, 'content': content});
    return WorkerTask.fromJson(asJsonMap(result));
  }

  Future<RemoteApprovalDecideResult> decideApproval({
    required String interactionId,
    required String decision,
  }) async {
    final result = await _rpc('approvals/decide', {
      'interactionId': interactionId,
      'decision': decision,
    });
    return RemoteApprovalDecideResult.fromJson(asJsonMap(result));
  }
}
