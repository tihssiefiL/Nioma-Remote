import 'models.dart';

class Conversation {
  final String id, projectId, title;
  final String? workerTaskId, lastRunId, pendingInteractionId;

  /// 会话范围：`general`（Chat 标签）或 `project`。旧版电脑不返回该字段，按项目处理。
  final String scope;

  /// 通用会话的工具开关（`auto` / `off`）；项目会话为 null。
  final String? tools;

  /// 工具开关当前是否禁止切换（运行中 / 有待处理交互）。
  final bool toolsLocked;

  /// 工具开关被锁定的原因（`running` / `pending` / `queued`）。
  final String? toolsLockedReason;

  /// 完全自动模式是否开启（仅项目会话；能力 `auto-mode`）。
  final bool autoMode;

  /// 当前活跃轮次 id：`sessions/stop` 必须带上它做精确匹配，空闲时为 null。
  final String? activeRunId;

  /// `lastRunId` 对应轮次的真实终态（run-status 能力）；旧版电脑为 null。
  final String? lastRunStatus;
  final bool running;

  /// 会话当前绑定的渠道与模型（model-select 能力）；旧版电脑不返回。
  final String? channelId;
  final String? modelId;

  /// 星标标记：纯标记，不影响顺序与归档。
  final bool starred;

  /// 最后一次活动时间；缺省归档按它算 30 天自动归档。
  final int updatedAt;

  /// 归档三态（与桌面存储同口径）：true 手动归档，false 手动取消归档，
  /// 缺省走 30 天自动规则。判定统一走 session_archive.dart 的
  /// [isConversationArchived]。
  final bool? archived;
  Conversation(Map<String, dynamic> json)
    : id = json['id'] as String,
      projectId = json['projectId'] as String,
      title = json['title'] as String,
      workerTaskId = json['workerTaskId'] as String?,
      pendingInteractionId = json['pendingInteractionId'] as String?,
      lastRunId = json['lastRunId'] as String?,
      lastRunStatus = json['lastRunStatus'] is String
          ? json['lastRunStatus'] as String
          : null,
      scope = json['scope'] == 'general' ? 'general' : 'project',
      tools = json['tools'] == 'off'
          ? 'off'
          : (json['tools'] == 'auto' ? 'auto' : null),
      toolsLocked = json['toolsLocked'] == true,
      toolsLockedReason = json['toolsLockedReason'] is String
          ? json['toolsLockedReason'] as String
          : null,
      autoMode = json['autoMode'] == true,
      activeRunId =
          json['activeRunId'] is String &&
              (json['activeRunId'] as String).isNotEmpty
          ? json['activeRunId'] as String
          : null,
      running = json['running'] == true,
      channelId =
          json['channelId'] is String &&
              (json['channelId'] as String).isNotEmpty
          ? json['channelId'] as String
          : null,
      modelId =
          json['modelId'] is String && (json['modelId'] as String).isNotEmpty
          ? json['modelId'] as String
          : null,
      starred = json['starred'] == true,
      updatedAt = json['updatedAt'] is num
          ? (json['updatedAt'] as num).toInt()
          : 0,
      archived = json['archived'] is bool ? json['archived'] as bool : null;

  /// 是否为通用会话（Chat）：无项目、可切换工具开关。
  bool get isGeneral => scope == 'general';

  /// 工具是否开启（通用会话 `auto`）；旧纯对话与关闭后为 false。
  bool get toolsEnabled => tools == 'auto';
}

class ConversationList {
  final List<Conversation> items;
  const ConversationList({this.items = const []});
  factory ConversationList.parse(Map<String, dynamic> data) => ConversationList(
    items: [
      for (final item in data['items'] as List? ?? const [])
        Conversation(asJsonMap(item)),
    ],
  );
}

class ConversationStep {
  final String name, status;
  final int? durationMs;

  /// 工具参数的安全摘要（命令 / 路径 / 模式等）；旧版电脑不返回。
  final String? inputSummary;

  /// 工具输出摘要（已截断）；旧版电脑或尚无输出时缺省。
  final String? output;
  ConversationStep(Map<String, dynamic> data)
    : name = data['name'] as String,
      status = data['status'] as String,
      durationMs = data['durationMs'] as int?,
      inputSummary = _nonEmptyString(data['inputSummary']),
      output = _nonEmptyString(data['output']);

  bool get hasDetails => inputSummary != null || output != null;
}

String? _nonEmptyString(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

class ConversationTurn {
  final String id, input, text, status, thinking, phase;

  /// 本轮开始时间（epoch ms）；旧版电脑不返回，缺省时不标时间。
  final int? startedAt;
  final List<ConversationStep> steps;
  final List<String> decisions;
  final List<RemoteAttachmentInfo> attachments;
  final List<TurnChangeSummary> changes;
  ConversationTurn(
    Map<String, dynamic> data, {
    String? originalInput,
    List<RemoteAttachmentInfo>? originalAttachments,
    int? originalStartedAt,
  }) : id = data['id'] as String? ?? '',
       input = originalInput ?? data['input'] as String,
       text = data['text'] as String,
       status = data['status'] as String,
       thinking = data['thinking'] as String? ?? '',
       phase = data['phase'] as String? ?? '',
       startedAt = data['startedAt'] as int? ?? originalStartedAt,
       steps = [
         for (final step in data['steps'] as List? ?? const [])
           ConversationStep(asJsonMap(step)),
       ],
       decisions = [
         for (final item in data['decisions'] as List? ?? const [])
           '${item["title"]} · ${item["approved"] == true ? "已批准" : "已拒绝"}',
       ],
       attachments =
           originalAttachments ??
           [
             for (final item in data['attachments'] as List? ?? const [])
               if (item is Map) RemoteAttachmentInfo.fromJson(asJsonMap(item)),
           ],
       changes = [
         for (final item in data['changes'] as List? ?? const [])
           if (item is Map) TurnChangeSummary.fromJson(asJsonMap(item)),
       ];

  int get addedLines => changes.fold(0, (sum, item) => sum + (item.added ?? 0));
  int get removedLines =>
      changes.fold(0, (sum, item) => sum + (item.removed ?? 0));
}

class ConversationDetail {
  final Conversation session;
  final List<ConversationTurn> turns;
  final String? cursor;
  final List<RemoteInteractionEntry> interactions;

  /// 电脑端该会话的排队快照（queue-append 能力）：排队项与是否暂停。
  final List<RemoteQueueItem> queue;
  final bool queuePaused;

  /// 当前会话的步骤计划（session-tasks 能力）；旧版电脑为空。
  final List<RemoteSessionTaskItem> tasks;
  ConversationDetail(Map<String, dynamic> data, {ConversationDetail? previous})
    : session = Conversation(asJsonMap(data['session'])),
      cursor = data['cursor'] as String?,
      interactions = [
        for (final entry in data['interactions'] as List? ?? const [])
          RemoteInteractionEntry.fromJson(asJsonMap(entry)),
      ],
      queue = _queue(data['queue']),
      queuePaused =
          data['queue'] is Map && asJsonMap(data['queue'])['paused'] == true,
      tasks = _tasks(data['tasks']),
      turns = _turns(data, previous);

  static List<RemoteSessionTaskItem> _tasks(Object? raw) {
    if (raw is! List) return const <RemoteSessionTaskItem>[];
    return [
      for (final item in raw)
        if (item is Map) RemoteSessionTaskItem.fromJson(asJsonMap(item)),
    ];
  }

  static List<RemoteQueueItem> _queue(Object? raw) {
    if (raw is! Map) return const <RemoteQueueItem>[];
    final items = asJsonMap(raw)['items'];
    if (items is! List) return const <RemoteQueueItem>[];
    return [
      for (final item in items)
        if (item is Map) RemoteQueueItem.fromJson(asJsonMap(item)),
    ];
  }

  static List<ConversationTurn> _turns(
    Map<String, dynamic> data,
    ConversationDetail? previous,
  ) {
    if (data['update'] == null) {
      return [
        for (final t in data['turns'] as List) ConversationTurn(asJsonMap(t)),
      ];
    }
    final update = asJsonMap(data['update']);
    final last = previous?.turns.lastOrNull;
    if (previous == null ||
        last == null ||
        last.id != update['id'] ||
        previous.session.id != asJsonMap(data['session'])['id']) {
      throw const FormatException('对话已变化，正在重新同步');
    }
    return [
      ...previous.turns.take(previous.turns.length - 1),
      ConversationTurn(
        update,
        originalInput: last.input,
        originalAttachments: last.attachments,
        originalStartedAt: last.startedAt,
      ),
    ];
  }
}
