import 'dart:convert';

Map<String, dynamic> asJsonMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

int _asInt(Object? value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.round();
  return fallback;
}

int? _asOptionalInt(Object? value) => value is num ? value.round() : null;

String _asString(Object? value, [String fallback = '']) =>
    value is String ? value : fallback;

List<String> _asStringList(Object? value) =>
    value is List ? value.whereType<String>().toList(growable: false) : const <String>[];

/* ------------------------------ 配对与连接 ------------------------------ */

class BridgeEndpoint {
  final String kind;
  final String url;
  final String certFingerprint;

  const BridgeEndpoint({
    required this.kind,
    required this.url,
    required this.certFingerprint,
  });

  String get kindLabel {
    switch (kind) {
      case 'tailscale':
        return 'Tailscale';
      case 'lan':
        return '局域网';
      case 'relay':
        return '中继';
      default:
        return kind;
    }
  }

  static BridgeEndpoint? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    final url = raw['url'];
    final fingerprint = raw['certFingerprint'];
    if (kind is! String || !const ['lan', 'tailscale', 'relay'].contains(kind)) {
      return null;
    }
    if (url is! String || !url.startsWith('https://')) return null;
    if (fingerprint is! String || fingerprint.trim().isEmpty) return null;
    return BridgeEndpoint(
      kind: kind,
      url: url.trim(),
      certFingerprint: fingerprint.trim(),
    );
  }

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'url': url,
        'certFingerprint': certFingerprint,
      };
}

/// 桌面生成的一次性配对二维码载荷（不含任何长期凭据）。
class PairingQr {
  final String raw;
  final int v;
  final String sessionId;
  final String code;
  final String desktopFingerprint;
  final String nonce;
  final int expiresAt;
  final List<BridgeEndpoint> endpoints;

  const PairingQr({
    required this.raw,
    required this.v,
    required this.sessionId,
    required this.code,
    required this.desktopFingerprint,
    required this.nonce,
    required this.expiresAt,
    required this.endpoints,
  });

  bool get expired => DateTime.now().millisecondsSinceEpoch >= expiresAt;

  static PairingQr? parse(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    if (decoded['v'] != 1) return null;
    final sessionId = _asString(decoded['sessionId']);
    final code = _asString(decoded['code']);
    final desktopFingerprint = _asString(decoded['desktopFingerprint']);
    final nonce = _asString(decoded['nonce']);
    final expiresAt = _asOptionalInt(decoded['expiresAt']);
    if (sessionId.isEmpty ||
        code.isEmpty ||
        desktopFingerprint.isEmpty ||
        nonce.isEmpty ||
        expiresAt == null) {
      return null;
    }
    final endpoints = <BridgeEndpoint>[];
    final rawEndpoints = decoded['endpoints'];
    if (rawEndpoints is List) {
      for (final item in rawEndpoints) {
        final endpoint = BridgeEndpoint.tryParse(item);
        if (endpoint != null) endpoints.add(endpoint);
      }
    }
    return PairingQr(
      raw: trimmed,
      v: 1,
      sessionId: sessionId,
      code: code,
      desktopFingerprint: desktopFingerprint,
      nonce: nonce,
      expiresAt: expiresAt,
      endpoints: endpoints,
    );
  }
}

class DeviceInfo {
  final String id;
  final String name;
  final List<String> projectIds;
  final List<String> permissions;

  const DeviceInfo({
    required this.id,
    required this.name,
    required this.projectIds,
    required this.permissions,
  });

  factory DeviceInfo.fromJson(Map<String, dynamic> json) => DeviceInfo(
        id: _asString(json['id']),
        name: _asString(json['name'], '未命名设备'),
        projectIds: _asStringList(json['projectIds']),
        permissions: _asStringList(json['permissions']),
      );
}

class PairStatus {
  final String status;
  final DeviceInfo? device;
  final String? clientCertPem;

  const PairStatus({required this.status, this.device, this.clientCertPem});

  bool get isApproved => status == 'approved';
  bool get isPending => status == 'pending';

  factory PairStatus.fromResult(Map<String, dynamic> result) {
    final deviceRaw = result['device'];
    final cert = result['clientCertPem'];
    return PairStatus(
      status: _asString(result['status'], 'expired'),
      device: deviceRaw is Map ? DeviceInfo.fromJson(asJsonMap(deviceRaw)) : null,
      clientCertPem: cert is String && cert.trim().isNotEmpty ? cert : null,
    );
  }
}

/* ------------------------------ 项目与任务 ------------------------------ */

class RemoteProjectSummary {
  final String id;
  final String name;

  const RemoteProjectSummary({required this.id, required this.name});

  factory RemoteProjectSummary.fromJson(Map<String, dynamic> json) => RemoteProjectSummary(
        id: _asString(json['id']),
        name: _asString(json['name'], '未命名项目'),
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

const workerTaskStatusLabels = <String, String>{
  'queued': '排队中',
  'running': '执行中',
  'waiting_approval': '等待审批',
  'completed': '已完成',
  'failed': '失败',
  'cancelled': '已取消',
  'timeout': '已超时',
  'interrupted': '已中断',
};

const terminalWorkerStatuses = <String>{
  'completed',
  'failed',
  'cancelled',
  'timeout',
  'interrupted',
};

class WorkerTaskInput {
  final String projectId;
  final String title;
  final String description;
  final List<String> acceptanceCriteria;
  final String? mode;

  const WorkerTaskInput({
    required this.projectId,
    required this.title,
    required this.description,
    required this.acceptanceCriteria,
    this.mode,
  });

  factory WorkerTaskInput.fromJson(Map<String, dynamic> json) => WorkerTaskInput(
        projectId: _asString(json['projectId']),
        title: _asString(json['title']),
        description: _asString(json['description']),
        acceptanceCriteria: _asStringList(json['acceptanceCriteria']),
        mode: json['mode'] is String ? json['mode'] as String : null,
      );
}

class VerificationCheck {
  final String name;
  final String status;
  final String? detail;

  const VerificationCheck({required this.name, required this.status, this.detail});

  factory VerificationCheck.fromJson(Map<String, dynamic> json) => VerificationCheck(
        name: _asString(json['name']),
        status: _asString(json['status'], 'unknown'),
        detail: json['detail'] is String ? json['detail'] as String : null,
      );
}

class WorkerTaskResult {
  final String summary;
  final List<String> changedFiles;
  final List<VerificationCheck> verification;
  final int durationSeconds;
  final int? inputTokens;
  final int? outputTokens;

  const WorkerTaskResult({
    required this.summary,
    required this.changedFiles,
    required this.verification,
    required this.durationSeconds,
    this.inputTokens,
    this.outputTokens,
  });

  factory WorkerTaskResult.fromJson(Map<String, dynamic> json) {
    final usage = json['usage'] is Map ? asJsonMap(json['usage']) : const <String, dynamic>{};
    final checks = <VerificationCheck>[];
    final rawChecks = json['verification'];
    if (rawChecks is List) {
      for (final item in rawChecks) {
        if (item is Map) checks.add(VerificationCheck.fromJson(asJsonMap(item)));
      }
    }
    return WorkerTaskResult(
      summary: _asString(json['summary']),
      changedFiles: _asStringList(json['changedFiles']),
      verification: checks,
      durationSeconds: _asInt(json['durationSeconds']),
      inputTokens: _asOptionalInt(usage['inputTokens']),
      outputTokens: _asOptionalInt(usage['outputTokens']),
    );
  }
}

class WorkerAwaitingApproval {
  final String? tool;
  final String? ruleTitle;
  final int at;

  const WorkerAwaitingApproval({this.tool, this.ruleTitle, required this.at});

  factory WorkerAwaitingApproval.fromJson(Map<String, dynamic> json) => WorkerAwaitingApproval(
        tool: json['tool'] is String ? json['tool'] as String : null,
        ruleTitle: json['ruleTitle'] is String ? json['ruleTitle'] as String : null,
        at: _asInt(json['at']),
      );
}

class WorkerMessage {
  final String id;
  final int at;
  final String content;
  final int attempt;

  const WorkerMessage({
    required this.id,
    required this.at,
    required this.content,
    required this.attempt,
  });

  factory WorkerMessage.fromJson(Map<String, dynamic> json) => WorkerMessage(
        id: _asString(json['id']),
        at: _asInt(json['at']),
        content: _asString(json['content']),
        attempt: _asInt(json['attempt'], 1),
      );
}

class WorkerTask {
  final String id;
  final String projectId;
  final WorkerTaskInput input;
  final String status;
  final int attempt;
  final int createdAt;
  final int? startedAt;
  final int? finishedAt;
  final String? error;
  final WorkerAwaitingApproval? awaitingApproval;
  final WorkerTaskResult? result;
  final List<WorkerMessage> messages;

  const WorkerTask({
    required this.id,
    required this.projectId,
    required this.input,
    required this.status,
    required this.attempt,
    required this.createdAt,
    this.startedAt,
    this.finishedAt,
    this.error,
    this.awaitingApproval,
    this.result,
    this.messages = const <WorkerMessage>[],
  });

  bool get isTerminal => terminalWorkerStatuses.contains(status);
  String get statusLabel => workerTaskStatusLabels[status] ?? status;

  factory WorkerTask.fromJson(Map<String, dynamic> json) {
    final awaitingRaw = json['awaitingApproval'];
    final resultRaw = json['result'];
    final messages = <WorkerMessage>[];
    final rawMessages = json['messages'];
    if (rawMessages is List) {
      for (final item in rawMessages) {
        if (item is Map) messages.add(WorkerMessage.fromJson(asJsonMap(item)));
      }
    }
    return WorkerTask(
      id: _asString(json['id']),
      projectId: _asString(json['projectId']),
      input: WorkerTaskInput.fromJson(asJsonMap(json['input'])),
      status: _asString(json['status'], 'queued'),
      attempt: _asInt(json['attempt'], 1),
      createdAt: _asInt(json['createdAt']),
      startedAt: _asOptionalInt(json['startedAt']),
      finishedAt: _asOptionalInt(json['finishedAt']),
      error: json['error'] is String && (json['error'] as String).isNotEmpty
          ? json['error'] as String
          : null,
      awaitingApproval:
          awaitingRaw is Map ? WorkerAwaitingApproval.fromJson(asJsonMap(awaitingRaw)) : null,
      result: resultRaw is Map ? WorkerTaskResult.fromJson(asJsonMap(resultRaw)) : null,
      messages: messages,
    );
  }
}

/* -------------------------------- 待审批 -------------------------------- */

const remoteApprovalRiskLabels = <String, String>{
  'normal': '普通风险',
  'high': '高危',
  'out_of_scope': '越界写入',
  'denied': '策略禁止',
};

class RemoteApprovalEntry {
  final String id;
  final String ruleId;
  final String ruleTitle;
  final String? command;
  final String? cwd;
  final String? targetPath;
  final String risk;
  final bool canApprove;
  final bool canReject;
  final bool requiresLongPress;
  final String note;
  final String taskId;
  final String taskTitle;
  final String projectId;
  final String? toolName;
  final List<String> preview;
  final int expiresAt;
  final bool otherDeviceTask;

  const RemoteApprovalEntry({
    required this.id,
    required this.ruleId,
    required this.ruleTitle,
    this.command,
    this.cwd,
    this.targetPath,
    required this.risk,
    required this.canApprove,
    required this.canReject,
    required this.requiresLongPress,
    required this.note,
    required this.taskId,
    required this.taskTitle,
    required this.projectId,
    this.toolName,
    required this.preview,
    required this.expiresAt,
    required this.otherDeviceTask,
  });

  String get riskLabel => remoteApprovalRiskLabels[risk] ?? risk;
  bool get isDenied => risk == 'denied';
  bool get expired => DateTime.now().millisecondsSinceEpoch >= expiresAt;

  factory RemoteApprovalEntry.fromJson(Map<String, dynamic> json) => RemoteApprovalEntry(
        id: _asString(json['id']),
        ruleId: _asString(json['ruleId']),
        ruleTitle: _asString(json['ruleTitle'], '待审批操作'),
        command: json['command'] is String ? json['command'] as String : null,
        cwd: json['cwd'] is String ? json['cwd'] as String : null,
        targetPath: json['targetPath'] is String ? json['targetPath'] as String : null,
        risk: _asString(json['risk'], 'high'),
        canApprove: json['canApprove'] == true,
        canReject: json['canReject'] == true,
        requiresLongPress: json['requiresLongPress'] == true,
        note: _asString(json['note']),
        taskId: _asString(json['taskId']),
        taskTitle: _asString(json['taskTitle'], '未命名任务'),
        projectId: _asString(json['projectId']),
        toolName: json['toolName'] is String ? json['toolName'] as String : null,
        preview: _asStringList(json['preview']),
        expiresAt: _asInt(json['expiresAt']),
        otherDeviceTask: json['otherDeviceTask'] == true,
      );
}

class RemoteApprovalDecideResult {
  final String interactionId;
  final String decision;
  final bool accepted;
  final String? reason;
  final String? taskId;
  final String? taskStatus;

  const RemoteApprovalDecideResult({
    required this.interactionId,
    required this.decision,
    required this.accepted,
    this.reason,
    this.taskId,
    this.taskStatus,
  });

  factory RemoteApprovalDecideResult.fromJson(Map<String, dynamic> json) =>
      RemoteApprovalDecideResult(
        interactionId: _asString(json['interactionId']),
        decision: _asString(json['decision']),
        accepted: json['accepted'] == true,
        reason: json['reason'] is String ? json['reason'] as String : null,
        taskId: json['taskId'] is String ? json['taskId'] as String : null,
        taskStatus: json['taskStatus'] is String ? json['taskStatus'] as String : null,
      );
}

/* ------------------------------ 实时进度 ------------------------------ */

class RemoteTaskProgressStep {
  final String name;
  final String status;

  const RemoteTaskProgressStep({required this.name, required this.status});

  factory RemoteTaskProgressStep.fromJson(Map<String, dynamic> json) => RemoteTaskProgressStep(
        name: _asString(json['name']),
        status: _asString(json['status'], 'running'),
      );
}

/// 执行中任务的实时进度（桌面按运行快照生成；排队 / 终态时 RPC 返回 null）。
class RemoteTaskProgress {
  final String taskId;
  final String status;
  final String phase;
  final String text;
  final String? thinking;
  final String? activeTool;
  final List<RemoteTaskProgressStep> steps;
  final int updatedAt;

  const RemoteTaskProgress({
    required this.taskId,
    required this.status,
    required this.phase,
    required this.text,
    this.thinking,
    this.activeTool,
    required this.steps,
    required this.updatedAt,
  });

  factory RemoteTaskProgress.fromJson(Map<String, dynamic> json) {
    final stepList = <RemoteTaskProgressStep>[];
    final rawSteps = json['steps'];
    if (rawSteps is List) {
      for (final item in rawSteps) {
        if (item is Map) stepList.add(RemoteTaskProgressStep.fromJson(asJsonMap(item)));
      }
    }
    return RemoteTaskProgress(
      taskId: _asString(json['taskId']),
      status: _asString(json['status']),
      phase: _asString(json['phase'], 'idle'),
      text: _asString(json['text']),
      thinking: json['thinking'] is String && (json['thinking'] as String).isNotEmpty
          ? json['thinking'] as String
          : null,
      activeTool: json['activeTool'] is String && (json['activeTool'] as String).isNotEmpty
          ? json['activeTool'] as String
          : null,
      steps: stepList,
      updatedAt: _asInt(json['updatedAt']),
    );
  }

  String get phaseLabel {
    switch (phase) {
      case 'thinking':
        return '正在思考…';
      case 'writing':
        return '正在生成回复…';
      case 'tool':
        return activeTool == null || activeTool!.isEmpty ? '正在调用工具…' : '正在调用工具：$activeTool';
      case 'waiting_approval':
        return '等待桌面审批…';
      default:
        return '执行中…';
    }
  }
}

/* ------------------------------ 本机设备档案 ----------------------------- */

const remotePermissionLabels = <String, String>{
  'view': '查看任务',
  'submit': '提交只读任务',
  'cancel': '取消自己提交的任务',
  'approve': '审批普通交互项',
  'approveHighRisk': '批准高危项',
};

/// 已配对桌面的本机档案（存于手机安全存储；桌面私钥只在这里出现）。
class DesktopProfile {
  final String id; // 桌面登记的设备 ID（rd-...）
  final String label; // 首页展示名
  final String desktopFingerprint;
  final String deviceName;
  final String identitySeedB64; // Ed25519 设备私钥种子（32 字节）
  final String publicKeyB64; // Ed25519 设备公钥（32 字节 raw）
  final String tlsPrivateKeyPem; // 客户端 TLS 私钥（ECDSA P-256 PKCS#8）
  final String clientCertPem; // Bridge 签发的设备客户端证书（CN = 设备 ID）
  final List<BridgeEndpoint> endpoints;
  final String selectedEndpointUrl;
  final List<RemoteProjectSummary> projects;
  final List<String> permissions;
  final int pairedAt;

  const DesktopProfile({
    required this.id,
    required this.label,
    required this.desktopFingerprint,
    required this.deviceName,
    required this.identitySeedB64,
    required this.publicKeyB64,
    required this.tlsPrivateKeyPem,
    required this.clientCertPem,
    required this.endpoints,
    required this.selectedEndpointUrl,
    required this.projects,
    required this.permissions,
    required this.pairedAt,
  });

  BridgeEndpoint? get selectedEndpoint {
    for (final endpoint in endpoints) {
      if (endpoint.url == selectedEndpointUrl) return endpoint;
    }
    return endpoints.isEmpty ? null : endpoints.first;
  }

  String get baseUrl => selectedEndpoint?.url ?? '';
  String get certFingerprint => selectedEndpoint?.certFingerprint ?? '';
  String get shortFingerprint =>
      desktopFingerprint.length > 10 ? desktopFingerprint.substring(0, 10) : desktopFingerprint;

  String projectName(String projectId) {
    for (final project in projects) {
      if (project.id == projectId) return project.name;
    }
    return projectId;
  }

  DesktopProfile copyWith({
    String? label,
    String? selectedEndpointUrl,
    List<RemoteProjectSummary>? projects,
    List<String>? permissions,
  }) =>
      DesktopProfile(
        id: id,
        label: label ?? this.label,
        desktopFingerprint: desktopFingerprint,
        deviceName: deviceName,
        identitySeedB64: identitySeedB64,
        publicKeyB64: publicKeyB64,
        tlsPrivateKeyPem: tlsPrivateKeyPem,
        clientCertPem: clientCertPem,
        endpoints: endpoints,
        selectedEndpointUrl: selectedEndpointUrl ?? this.selectedEndpointUrl,
        projects: projects ?? this.projects,
        permissions: permissions ?? this.permissions,
        pairedAt: pairedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'desktopFingerprint': desktopFingerprint,
        'deviceName': deviceName,
        'identitySeedB64': identitySeedB64,
        'publicKeyB64': publicKeyB64,
        'tlsPrivateKeyPem': tlsPrivateKeyPem,
        'clientCertPem': clientCertPem,
        'endpoints': endpoints.map((endpoint) => endpoint.toJson()).toList(growable: false),
        'selectedEndpointUrl': selectedEndpointUrl,
        'projects': projects.map((project) => project.toJson()).toList(growable: false),
        'permissions': permissions,
        'pairedAt': pairedAt,
      };

  static DesktopProfile? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final endpointList = <BridgeEndpoint>[];
    final rawEndpoints = raw['endpoints'];
    if (rawEndpoints is List) {
      for (final item in rawEndpoints) {
        final endpoint = BridgeEndpoint.tryParse(item);
        if (endpoint != null) endpointList.add(endpoint);
      }
    }
    final projectList = <RemoteProjectSummary>[];
    final rawProjects = raw['projects'];
    if (rawProjects is List) {
      for (final item in rawProjects) {
        if (item is Map) projectList.add(RemoteProjectSummary.fromJson(asJsonMap(item)));
      }
    }
    final id = _asString(raw['id']);
    final seed = _asString(raw['identitySeedB64']);
    final publicKey = _asString(raw['publicKeyB64']);
    final tlsKey = _asString(raw['tlsPrivateKeyPem']);
    final cert = _asString(raw['clientCertPem']);
    if (id.isEmpty ||
        seed.isEmpty ||
        publicKey.isEmpty ||
        tlsKey.isEmpty ||
        cert.isEmpty ||
        endpointList.isEmpty) {
      return null;
    }
    final selected = _asString(raw['selectedEndpointUrl'], endpointList.first.url);
    return DesktopProfile(
      id: id,
      label: _asString(raw['label'], '桌面 ${id.length > 6 ? id.substring(0, 6) : id}'),
      desktopFingerprint: _asString(raw['desktopFingerprint']),
      deviceName: _asString(raw['deviceName'], '手机'),
      identitySeedB64: seed,
      publicKeyB64: publicKey,
      tlsPrivateKeyPem: tlsKey,
      clientCertPem: cert,
      endpoints: endpointList,
      selectedEndpointUrl: selected,
      projects: projectList,
      permissions: _asStringList(raw['permissions']),
      pairedAt: _asInt(raw['pairedAt']),
    );
  }
}

String encodeProfiles(List<DesktopProfile> profiles) =>
    jsonEncode(profiles.map((profile) => profile.toJson()).toList(growable: false));

List<DesktopProfile> decodeProfiles(String? raw) {
  if (raw == null || raw.isEmpty) return const <DesktopProfile>[];
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return const <DesktopProfile>[];
  }
  if (decoded is! List) return const <DesktopProfile>[];
  final result = <DesktopProfile>[];
  for (final item in decoded) {
    final profile = DesktopProfile.tryParse(item);
    if (profile != null) result.add(profile);
  }
  return result;
}
