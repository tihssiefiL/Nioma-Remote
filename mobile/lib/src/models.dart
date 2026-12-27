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

List<String> _asStringList(Object? value) => value is List
    ? value.whereType<String>().toList(growable: false)
    : const <String>[];

/* ------------------------------ 配对与连接 ------------------------------ */

class BridgeEndpoint {
  final String kind;
  final String endpointId;
  final String ticket;

  const BridgeEndpoint({
    required this.kind,
    required this.endpointId,
    required this.ticket,
  });

  bool get isIroh => kind == 'iroh' && endpointId.isNotEmpty;

  String get kindLabel => 'Iroh';

  String get shortId =>
      endpointId.length > 10 ? endpointId.substring(0, 10) : endpointId;

  static BridgeEndpoint? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    final endpointId = raw['endpointId'];
    final ticket = raw['ticket'];
    if (kind != 'iroh') return null;
    if (endpointId is! String || endpointId.trim().isEmpty) return null;
    if (ticket is! String || ticket.trim().isEmpty) return null;
    return BridgeEndpoint(
      kind: 'iroh',
      endpointId: endpointId.trim().toLowerCase(),
      ticket: ticket.trim(),
    );
  }

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'endpointId': endpointId,
    'ticket': ticket,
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

  const DeviceInfo({required this.id, required this.name});

  factory DeviceInfo.fromJson(Map<String, dynamic> json) => DeviceInfo(
    id: _asString(json['id']),
    name: _asString(json['name'], '未命名设备'),
  );
}

/// 电脑与当前配对手机在电脑端保存的显示名称。
class RemoteProfileNames {
  final String desktopName;
  final String deviceName;

  const RemoteProfileNames({
    required this.desktopName,
    required this.deviceName,
  });

  factory RemoteProfileNames.fromJson(Map<String, dynamic> json) =>
      RemoteProfileNames(
        desktopName: _asString(json['desktopName']),
        deviceName: _asString(json['deviceName']),
      );
}

class PairStatus {
  final String status;
  final DeviceInfo? device;

  const PairStatus({required this.status, this.device});

  bool get isApproved => status == 'approved';
  bool get isPending => status == 'pending';

  factory PairStatus.fromResult(Map<String, dynamic> result) {
    final deviceRaw = result['device'];
    return PairStatus(
      status: _asString(result['status'], 'expired'),
      device: deviceRaw is Map
          ? DeviceInfo.fromJson(asJsonMap(deviceRaw))
          : null,
    );
  }
}

/* ------------------------------ 项目与任务 ------------------------------ */

class RemoteProjectSummary {
  final String id;
  final String name;

  const RemoteProjectSummary({required this.id, required this.name});

  factory RemoteProjectSummary.fromJson(Map<String, dynamic> json) =>
      RemoteProjectSummary(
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

  factory WorkerTaskInput.fromJson(Map<String, dynamic> json) =>
      WorkerTaskInput(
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

  const VerificationCheck({
    required this.name,
    required this.status,
    this.detail,
  });

  factory VerificationCheck.fromJson(Map<String, dynamic> json) =>
      VerificationCheck(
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
    final usage = json['usage'] is Map
        ? asJsonMap(json['usage'])
        : const <String, dynamic>{};
    final checks = <VerificationCheck>[];
    final rawChecks = json['verification'];
    if (rawChecks is List) {
      for (final item in rawChecks) {
        if (item is Map) {
          checks.add(VerificationCheck.fromJson(asJsonMap(item)));
        }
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

  factory WorkerAwaitingApproval.fromJson(Map<String, dynamic> json) =>
      WorkerAwaitingApproval(
        tool: json['tool'] is String ? json['tool'] as String : null,
        ruleTitle: json['ruleTitle'] is String
            ? json['ruleTitle'] as String
            : null,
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
      awaitingApproval: awaitingRaw is Map
          ? WorkerAwaitingApproval.fromJson(asJsonMap(awaitingRaw))
          : null,
      result: resultRaw is Map
          ? WorkerTaskResult.fromJson(asJsonMap(resultRaw))
          : null,
      messages: messages,
    );
  }
}

/* ------------------------------ 待处理交互 ------------------------------ */

const remoteApprovalRiskLabels = <String, String>{
  'normal': '普通风险',
  'high': '高危',
  'out_of_scope': '越界写入',
  'denied': '策略禁止',
};

class AskUserOption {
  final String label;
  final String? description;

  const AskUserOption({required this.label, this.description});

  factory AskUserOption.fromJson(Map<String, dynamic> json) => AskUserOption(
    label: _asString(json['label']),
    description: json['description'] is String
        ? json['description'] as String
        : null,
  );
}

class AskUserQuestion {
  final String id;
  final String header;
  final String question;
  final List<AskUserOption> options;
  final bool multiple;
  final bool allowCustom;

  const AskUserQuestion({
    required this.id,
    required this.header,
    required this.question,
    required this.options,
    required this.multiple,
    required this.allowCustom,
  });

  factory AskUserQuestion.fromJson(Map<String, dynamic> json) {
    final options = <AskUserOption>[];
    final rawOptions = json['options'];
    if (rawOptions is List) {
      for (final item in rawOptions) {
        if (item is Map) options.add(AskUserOption.fromJson(asJsonMap(item)));
      }
    }
    return AskUserQuestion(
      id: _asString(json['id']),
      header: _asString(json['header']),
      question: _asString(json['question']),
      options: options,
      multiple: json['multiple'] == true,
      // 与桌面端一致，协议省略该字段表示允许自定义回答。
      allowCustom: json['allowCustom'] != false,
    );
  }
}

/// 待处理交互（审批 / 提问 / 方案）：三类共用同一模型，按 [kind] 区分。
class RemoteInteractionEntry {
  final String id;
  final String kind;
  final String sessionId;
  final String runId;
  final String projectId;
  final int expiresAt;
  final String? taskId;
  final String? taskTitle;

  // approval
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
  final String? toolName;
  final List<String> preview;

  // ask_user
  final List<AskUserQuestion> questions;

  // plan
  final String goal;
  final List<String> steps;
  final List<String> scope;
  final List<String> verification;
  final List<String> risks;

  /// host_confirm：需要电脑端确认的事项（目录授权 / 系统安装审批，不含路径与命令参数）。
  final String title;

  const RemoteInteractionEntry({
    required this.id,
    required this.kind,
    required this.sessionId,
    required this.runId,
    required this.projectId,
    required this.expiresAt,
    this.taskId,
    this.taskTitle,
    this.ruleId = '',
    this.ruleTitle = '',
    this.command,
    this.cwd,
    this.targetPath,
    this.risk = 'normal',
    this.canApprove = false,
    this.canReject = false,
    this.requiresLongPress = false,
    this.note = '',
    this.toolName,
    this.preview = const <String>[],
    this.questions = const <AskUserQuestion>[],
    this.goal = '',
    this.steps = const <String>[],
    this.scope = const <String>[],
    this.verification = const <String>[],
    this.risks = const <String>[],
    this.title = '',
  });

  bool get isApproval => kind == 'approval';
  bool get isAskUser => kind == 'ask_user';
  bool get isPlan => kind == 'plan';

  /// 仅电脑可处理：手机只显示「请在电脑端确认」与停止，不复用普通审批按钮。
  bool get isHostConfirm => kind == 'host_confirm';
  String get riskLabel => remoteApprovalRiskLabels[risk] ?? risk;
  bool get isDenied => isApproval && risk == 'denied';
  bool get expired => DateTime.now().millisecondsSinceEpoch >= expiresAt;

  factory RemoteInteractionEntry.fromJson(Map<String, dynamic> json) {
    final kind = _asString(json['kind'], 'approval');
    final questions = <AskUserQuestion>[];
    final rawQuestions = json['questions'];
    if (rawQuestions is List) {
      for (final item in rawQuestions) {
        if (item is Map) {
          questions.add(AskUserQuestion.fromJson(asJsonMap(item)));
        }
      }
    }
    return RemoteInteractionEntry(
      id: _asString(json['id']),
      kind: kind,
      sessionId: _asString(json['sessionId']),
      runId: _asString(json['runId']),
      projectId: _asString(json['projectId']),
      expiresAt: _asInt(json['expiresAt']),
      taskId: json['taskId'] is String && (json['taskId'] as String).isNotEmpty
          ? json['taskId'] as String
          : null,
      taskTitle:
          json['taskTitle'] is String &&
              (json['taskTitle'] as String).isNotEmpty
          ? json['taskTitle'] as String
          : null,
      ruleId: _asString(json['ruleId']),
      ruleTitle: _asString(
        json['ruleTitle'],
        kind == 'ask_user'
            ? '待回答问题'
            : kind == 'plan'
            ? '执行方案'
            : '待审批操作',
      ),
      command: json['command'] is String ? json['command'] as String : null,
      cwd: json['cwd'] is String ? json['cwd'] as String : null,
      targetPath: json['targetPath'] is String
          ? json['targetPath'] as String
          : null,
      risk: _asString(json['risk'], 'normal'),
      canApprove: json['canApprove'] == true,
      canReject: json['canReject'] == true,
      requiresLongPress: json['requiresLongPress'] == true,
      note: _asString(json['note']),
      toolName: json['toolName'] is String ? json['toolName'] as String : null,
      preview: _asStringList(json['preview']),
      questions: questions,
      goal: _asString(json['goal']),
      steps: _asStringList(json['steps']),
      scope: _asStringList(json['scope']),
      verification: _asStringList(json['verification']),
      risks: _asStringList(json['risks']),
      title: _asString(json['title']),
    );
  }
}

class RemoteInteractionRespondResult {
  final String interactionId;
  final String kind;
  final String? decision;
  final bool accepted;
  final String? reason;
  final String? taskId;
  final String? taskStatus;

  const RemoteInteractionRespondResult({
    required this.interactionId,
    required this.kind,
    this.decision,
    required this.accepted,
    this.reason,
    this.taskId,
    this.taskStatus,
  });

  factory RemoteInteractionRespondResult.fromJson(Map<String, dynamic> json) =>
      RemoteInteractionRespondResult(
        interactionId: _asString(json['interactionId']),
        kind: _asString(json['kind']),
        decision: json['decision'] is String
            ? json['decision'] as String
            : null,
        accepted: json['accepted'] == true,
        reason: json['reason'] is String ? json['reason'] as String : null,
        taskId: json['taskId'] is String ? json['taskId'] as String : null,
        taskStatus: json['taskStatus'] is String
            ? json['taskStatus'] as String
            : null,
      );
}

/* ------------------------------ 会话任务步骤 ------------------------------ */

/// 当前会话的步骤计划项（`sessions/get.tasks`，能力 `session-tasks`）。
class RemoteSessionTaskItem {
  final String id;
  final String text;
  final String status;
  final int order;
  final String? blockReason;

  const RemoteSessionTaskItem({
    required this.id,
    required this.text,
    required this.status,
    required this.order,
    this.blockReason,
  });

  factory RemoteSessionTaskItem.fromJson(Map<String, dynamic> json) =>
      RemoteSessionTaskItem(
        id: _asString(json['id']),
        text: _asString(json['text']),
        status: _asString(json['status'], 'pending'),
        order: _asInt(json['order']),
        blockReason: json['blockReason'] is String &&
                (json['blockReason'] as String).isNotEmpty
            ? json['blockReason'] as String
            : null,
      );

  bool get isCompleted => status == 'completed';
  bool get isInProgress => status == 'in_progress';
  bool get isBlocked => status == 'blocked';
}

/* ------------------------------ 实时进度 ------------------------------ */

class RemoteTaskProgressStep {
  final String name;
  final String status;

  const RemoteTaskProgressStep({required this.name, required this.status});

  factory RemoteTaskProgressStep.fromJson(Map<String, dynamic> json) =>
      RemoteTaskProgressStep(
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
        if (item is Map) {
          stepList.add(RemoteTaskProgressStep.fromJson(asJsonMap(item)));
        }
      }
    }
    return RemoteTaskProgress(
      taskId: _asString(json['taskId']),
      status: _asString(json['status']),
      phase: _asString(json['phase'], 'idle'),
      text: _asString(json['text']),
      thinking:
          json['thinking'] is String && (json['thinking'] as String).isNotEmpty
          ? json['thinking'] as String
          : null,
      activeTool:
          json['activeTool'] is String &&
              (json['activeTool'] as String).isNotEmpty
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
        return activeTool == null || activeTool!.isEmpty
            ? '正在调用工具…'
            : '正在调用工具：$activeTool';
      case 'waiting_approval':
        return '等待桌面审批…';
      default:
        return '执行中…';
    }
  }
}

/* ------------------------------ 本机设备档案 ----------------------------- */

/// 已配对桌面的本机档案（存于手机安全存储；设备私钥只留在原生 iroh 身份里）。
class DesktopProfile {
  final String id; // 桌面登记的设备 ID（rd-...）
  final String label; // 首页展示名
  final String desktopFingerprint;
  final String deviceName;
  final String publicKeyB64; // 本机设备公钥（iroh EndpointId 原始 32 字节 base64）
  final List<BridgeEndpoint> endpoints;
  final String selectedEndpointId;
  final List<RemoteProjectSummary> projects;
  final int pairedAt;

  const DesktopProfile({
    required this.id,
    required this.label,
    required this.desktopFingerprint,
    required this.deviceName,
    required this.publicKeyB64,
    required this.endpoints,
    required this.selectedEndpointId,
    required this.projects,
    required this.pairedAt,
  });

  BridgeEndpoint? get selectedEndpoint {
    for (final endpoint in endpoints) {
      if (endpoint.endpointId == selectedEndpointId) return endpoint;
    }
    return endpoints.isEmpty ? null : endpoints.first;
  }

  String get shortFingerprint => desktopFingerprint.length > 10
      ? desktopFingerprint.substring(0, 10)
      : desktopFingerprint;

  String projectName(String projectId) {
    for (final project in projects) {
      if (project.id == projectId) return project.name;
    }
    return projectId;
  }

  DesktopProfile copyWith({
    String? label,
    String? deviceName,
    String? selectedEndpointId,
    List<BridgeEndpoint>? endpoints,
    List<RemoteProjectSummary>? projects,
  }) => DesktopProfile(
    id: id,
    label: label ?? this.label,
    desktopFingerprint: desktopFingerprint,
    deviceName: deviceName ?? this.deviceName,
    publicKeyB64: publicKeyB64,
    endpoints: endpoints ?? this.endpoints,
    selectedEndpointId: selectedEndpointId ?? this.selectedEndpointId,
    projects: projects ?? this.projects,
    pairedAt: pairedAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'desktopFingerprint': desktopFingerprint,
    'deviceName': deviceName,
    'publicKeyB64': publicKeyB64,
    'endpoints': endpoints
        .map((endpoint) => endpoint.toJson())
        .toList(growable: false),
    'selectedEndpointId': selectedEndpointId,
    'projects': projects
        .map((project) => project.toJson())
        .toList(growable: false),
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
        if (item is Map) {
          projectList.add(RemoteProjectSummary.fromJson(asJsonMap(item)));
        }
      }
    }
    final id = _asString(raw['id']);
    final publicKey = _asString(raw['publicKeyB64']);
    if (id.isEmpty || publicKey.isEmpty || endpointList.isEmpty) {
      return null;
    }
    final selected = _asString(
      raw['selectedEndpointId'],
      endpointList.first.endpointId,
    );
    return DesktopProfile(
      id: id,
      label: _asString(
        raw['label'],
        '桌面 ${id.length > 6 ? id.substring(0, 6) : id}',
      ),
      desktopFingerprint: _asString(raw['desktopFingerprint']),
      deviceName: _asString(raw['deviceName'], '手机'),
      publicKeyB64: publicKey,
      endpoints: endpointList,
      selectedEndpointId: selected,
      projects: projectList,
      pairedAt: _asInt(raw['pairedAt']),
    );
  }
}

String encodeProfiles(List<DesktopProfile> profiles) => jsonEncode(
  profiles.map((profile) => profile.toJson()).toList(growable: false),
);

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

/* --------------------------- 远程能力、附件与改动 --------------------------- */

/// 桌面在 `hello` 里声明的附件上限（与桌面附件服务一致）。
class RemoteAttachmentLimits {
  final int maxPerTurn;
  final int maxImageBytes;
  final int maxFileBytes;
  final int chunkSize;
  final int uploadTtlMs;
  final int maxPendingUploads;
  final int maxPendingBytes;

  const RemoteAttachmentLimits({
    this.maxPerTurn = 8,
    this.maxImageBytes = 10 * 1024 * 1024,
    this.maxFileBytes = 20 * 1024 * 1024,
    this.chunkSize = 128 * 1024,
    this.uploadTtlMs = 10 * 60 * 1000,
    this.maxPendingUploads = 8,
    this.maxPendingBytes = 64 * 1024 * 1024,
  });

  static RemoteAttachmentLimits? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final map = asJsonMap(raw);
    final chunkSize = _asOptionalInt(map['chunkSize']);
    if (chunkSize == null || chunkSize <= 0) return null;
    return RemoteAttachmentLimits(
      maxPerTurn: _asInt(map['maxPerTurn'], 8),
      maxImageBytes: _asInt(map['maxImageBytes'], 10 * 1024 * 1024),
      maxFileBytes: _asInt(map['maxFileBytes'], 20 * 1024 * 1024),
      chunkSize: chunkSize,
      uploadTtlMs: _asInt(map['uploadTtlMs'], 10 * 60 * 1000),
      maxPendingUploads: _asInt(map['maxPendingUploads'], 8),
      maxPendingBytes: _asInt(map['maxPendingBytes'], 64 * 1024 * 1024),
    );
  }
}

/// 桌面 `hello` 结果：协议版本、方法列表、显式能力标记与上限。
class RemoteHelloInfo {
  final int protocolVersion;
  final List<String> methods;
  final List<String> capabilities;
  final RemoteAttachmentLimits? attachments;

  const RemoteHelloInfo({
    required this.protocolVersion,
    this.methods = const <String>[],
    this.capabilities = const <String>[],
    this.attachments,
  });

  factory RemoteHelloInfo.fromJson(Map<String, dynamic> json) {
    final limits = asJsonMap(json['limits']);
    return RemoteHelloInfo(
      protocolVersion: _asInt(json['protocolVersion']),
      methods: _asStringList(json['methods']),
      capabilities: _asStringList(json['capabilities']),
      attachments: RemoteAttachmentLimits.tryParse(limits['attachments']),
    );
  }

  bool has(String capability) => capabilities.contains(capability);

  bool get supportsAttachments =>
      has('attachments') &&
      methods.contains('attachments/begin') &&
      attachments != null;

  bool get supportsTurnChanges =>
      has('turn-changes') &&
      methods.contains('changes/list') &&
      methods.contains('changes/get');

  /// 电脑声明支持通用会话（Chat 标签、工具开关、普通会话停止）。
  bool get supportsGeneralSessions => has('general-sessions');

  /// 远程切换通用会话工具开关（sessions/setTools）。
  bool get supportsSetTools =>
      supportsGeneralSessions && methods.contains('sessions/setTools');

  /// 远程开关项目会话的完全自动模式（sessions/setAutoMode，摘要带 autoMode）。
  bool get supportsAutoMode =>
      has('auto-mode') && methods.contains('sessions/setAutoMode');

  /// 远程停止普通会话当前轮次（sessions/stop）。
  bool get supportsStop =>
      supportsGeneralSessions && methods.contains('sessions/stop');

  /// 手机可查询可用模型并切换会话模型（models/list、sessions/setModel）。
  bool get supportsModelSelect =>
      has('model-select') &&
      methods.contains('models/list') &&
      methods.contains('sessions/setModel');

  /// 运行中可向电脑端唯一队列追加一条消息（sessions/enqueue）。
  bool get supportsEnqueue =>
      has('queue-append') && methods.contains('sessions/enqueue');

  /// 电脑端支持会话搜索（标题与已落盘正文，sessions/search）。
  bool get supportsSearch =>
      has('session-search') && methods.contains('sessions/search');

  /// 电脑端支持会话步骤计划（sessions/get.tasks 与 sessions/setTaskStatus）。
  bool get supportsSessionTasks =>
      has('session-tasks') && methods.contains('sessions/setTaskStatus');
}

/// 电脑端返回的一条搜索命中（标题或正文片段，不含思维链与差异正文）。
class RemoteSearchHit {
  final String sessionId;
  final String title;
  final String scope;
  final String projectId;
  final String? turnId;
  final String snippet;
  final int updatedAt;

  const RemoteSearchHit({
    required this.sessionId,
    required this.title,
    this.scope = 'project',
    this.projectId = '',
    this.turnId,
    this.snippet = '',
    this.updatedAt = 0,
  });

  bool get isGeneral => scope == 'general';

  factory RemoteSearchHit.fromJson(Map<String, dynamic> json) =>
      RemoteSearchHit(
        sessionId: _asString(json['sessionId']),
        title: _asString(json['title'], '未命名对话'),
        scope: _asString(json['scope'], 'project'),
        projectId: _asString(json['projectId']),
        turnId: json['turnId'] is String && (json['turnId'] as String).isNotEmpty
            ? json['turnId'] as String
            : null,
        snippet: _asString(json['snippet']),
        updatedAt: _asInt(json['updatedAt']),
      );
}

/// 手机可选的模型：只有渠道/模型标识与展示名，不含 Key 或完整配置。
class RemoteModelOption {
  final String channelId;
  final String channelLabel;
  final String provider;
  final String modelId;
  final String label;
  final bool available;

  const RemoteModelOption({
    required this.channelId,
    required this.channelLabel,
    required this.provider,
    required this.modelId,
    required this.label,
    this.available = true,
  });

  String get key => '$channelId::$modelId';

  /// 同名模型用渠道名区分。
  String get displayLabel => '$label · $channelLabel';

  factory RemoteModelOption.fromJson(Map<String, dynamic> json) =>
      RemoteModelOption(
        channelId: _asString(json['channelId']),
        channelLabel: _asString(json['channelLabel'], '未命名渠道'),
        provider: _asString(json['provider']),
        modelId: _asString(json['modelId']),
        label: _asString(json['label'], _asString(json['modelId'])),
        available: json['available'] != false,
      );
}

/// 会话排队中的一条消息（首版只追加文字）。
class RemoteQueueItem {
  final String id;
  final String text;
  final String status; // queued | sending

  const RemoteQueueItem({
    required this.id,
    required this.text,
    this.status = 'queued',
  });

  bool get isSending => status == 'sending';

  factory RemoteQueueItem.fromJson(Map<String, dynamic> json) =>
      RemoteQueueItem(
        id: _asString(json['id']),
        text: _asString(json['text']),
        status: _asString(json['status'], 'queued'),
      );
}

/// 桌面附件元信息（历史消息与上传结果共用）：只有名称、类型与大小，不含正文。
class RemoteAttachmentInfo {
  final String id;
  final String name;
  final String mimeType;
  final int size;
  final String kind;
  final String source;
  final int createdAt;

  const RemoteAttachmentInfo({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.size,
    this.kind = 'file',
    this.source = 'upload',
    this.createdAt = 0,
  });

  factory RemoteAttachmentInfo.fromJson(Map<String, dynamic> json) =>
      RemoteAttachmentInfo(
        id: _asString(json['id']),
        name: _asString(json['name'], '附件'),
        mimeType: _asString(json['mimeType'], 'application/octet-stream'),
        size: _asInt(json['size']),
        kind: _asString(json['kind'], 'file'),
        source: _asString(json['source'], 'upload'),
        createdAt: _asInt(json['createdAt']),
      );

  bool get isImage => kind == 'image';
}

/// 一轮改动的轻量摘要（手机在每轮回复下展示文件数与增删行数）。
class TurnChangeSummary {
  final String path;
  final int? added;
  final int? removed;
  final bool isNew;
  final bool hasDiff;
  final bool diffTruncated;
  final bool reverted;

  const TurnChangeSummary({
    required this.path,
    this.added,
    this.removed,
    this.isNew = false,
    this.hasDiff = false,
    this.diffTruncated = false,
    this.reverted = false,
  });

  factory TurnChangeSummary.fromJson(Map<String, dynamic> json) =>
      TurnChangeSummary(
        path: _asString(json['path']),
        added: _asOptionalInt(json['added']),
        removed: _asOptionalInt(json['removed']),
        isNew: json['isNew'] == true,
        hasDiff: json['hasDiff'] == true,
        diffTruncated: json['diffTruncated'] == true,
        reverted: json['reverted'] == true,
      );
}

/// `changes/list` 返回的单个改动文件。
class RemoteTurnChangeItem {
  final String id;
  final String path;
  final String operation;
  final int? added;
  final int? removed;
  final bool hasDiff;
  final bool diffTruncated;
  final bool reverted;

  const RemoteTurnChangeItem({
    required this.id,
    required this.path,
    this.operation = 'modified',
    this.added,
    this.removed,
    this.hasDiff = false,
    this.diffTruncated = false,
    this.reverted = false,
  });

  factory RemoteTurnChangeItem.fromJson(Map<String, dynamic> json) =>
      RemoteTurnChangeItem(
        id: _asString(json['id']),
        path: _asString(json['path']),
        operation: _asString(json['operation'], 'modified'),
        added: _asOptionalInt(json['added']),
        removed: _asOptionalInt(json['removed']),
        hasDiff: json['hasDiff'] == true,
        diffTruncated: json['diffTruncated'] == true,
        reverted: json['reverted'] == true,
      );

  String get operationLabel => switch (operation) {
    'added' => '新增',
    'deleted' => '删除',
    _ => '修改',
  };
}

/// 桌面真实自动验收记录（自动验收命令的工具步骤结果）。
class RemoteVerificationItem {
  final String command;
  final String status;
  final String? detail;

  const RemoteVerificationItem({
    required this.command,
    required this.status,
    this.detail,
  });

  factory RemoteVerificationItem.fromJson(Map<String, dynamic> json) =>
      RemoteVerificationItem(
        command: _asString(json['command'], '自动验收'),
        status: _asString(json['status'], 'running'),
        detail: json['detail'] is String && (json['detail'] as String).isNotEmpty
            ? json['detail'] as String
            : null,
      );

  String get statusLabel => switch (status) {
    'passed' => '通过',
    'failed' => '失败',
    _ => '执行中',
  };
}

/// `changes/list` 结果。
class TurnChanges {
  final String sessionId;
  final String turnId;
  final String status;
  final List<RemoteTurnChangeItem> items;
  final String? nextCursor;
  final bool diffRecorded;
  final List<RemoteVerificationItem> verification;
  final String verificationStatus;

  const TurnChanges({
    required this.sessionId,
    required this.turnId,
    this.status = 'done',
    this.items = const <RemoteTurnChangeItem>[],
    this.nextCursor,
    this.diffRecorded = false,
    this.verification = const <RemoteVerificationItem>[],
    this.verificationStatus = 'not_run',
  });

  factory TurnChanges.fromJson(Map<String, dynamic> json) {
    final items = <RemoteTurnChangeItem>[];
    for (final item in json['items'] as List? ?? const []) {
      if (item is Map) items.add(RemoteTurnChangeItem.fromJson(asJsonMap(item)));
    }
    final checks = <RemoteVerificationItem>[];
    for (final item in json['verification'] as List? ?? const []) {
      if (item is Map) {
        checks.add(RemoteVerificationItem.fromJson(asJsonMap(item)));
      }
    }
    return TurnChanges(
      sessionId: _asString(json['sessionId']),
      turnId: _asString(json['turnId']),
      status: _asString(json['status'], 'done'),
      items: items,
      nextCursor: json['nextCursor'] is String
          ? json['nextCursor'] as String
          : null,
      diffRecorded: json['diffRecorded'] == true,
      verification: checks,
      verificationStatus: _asString(json['verificationStatus'], 'not_run'),
    );
  }
}

/// `changes/get` 返回的一段统一 Diff。
class ChangeDiffSegment {
  final String id;
  final String path;
  final String operation;
  final int? added;
  final int? removed;
  final String diff;
  final String? nextCursor;
  final bool done;
  final String? truncated;

  const ChangeDiffSegment({
    required this.id,
    required this.path,
    this.operation = 'modified',
    this.added,
    this.removed,
    this.diff = '',
    this.nextCursor,
    this.done = true,
    this.truncated,
  });

  factory ChangeDiffSegment.fromJson(Map<String, dynamic> json) =>
      ChangeDiffSegment(
        id: _asString(json['id']),
        path: _asString(json['path']),
        operation: _asString(json['operation'], 'modified'),
        added: _asOptionalInt(json['added']),
        removed: _asOptionalInt(json['removed']),
        diff: _asString(json['diff']),
        nextCursor: json['nextCursor'] is String
            ? json['nextCursor'] as String
            : null,
        done: json['done'] == true,
        truncated: json['truncated'] is String
            ? json['truncated'] as String
            : null,
      );
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// `attachments/begin` 结果：上传 id、分块大小与过期时间。
class AttachmentBeginResult {
  final String uploadId;
  final int chunkSize;
  final int expiresAt;

  const AttachmentBeginResult({
    required this.uploadId,
    required this.chunkSize,
    required this.expiresAt,
  });

  factory AttachmentBeginResult.fromJson(Map<String, dynamic> json) =>
      AttachmentBeginResult(
        uploadId: _asString(json['uploadId']),
        chunkSize: _asInt(json['chunkSize'], 128 * 1024),
        expiresAt: _asInt(json['expiresAt']),
      );
}
