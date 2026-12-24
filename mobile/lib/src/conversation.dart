import 'models.dart';

class Conversation {
  final String id, projectId, title;
  final String? workerTaskId, lastRunId, pendingInteractionId;

  /// `lastRunId` 对应轮次的真实终态（run-status 能力）；旧版电脑为 null。
  final String? lastRunStatus;
  final bool running;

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
      running = json['running'] == true,
      starred = json['starred'] == true,
      updatedAt = json['updatedAt'] is num
          ? (json['updatedAt'] as num).toInt()
          : 0,
      archived = json['archived'] is bool ? json['archived'] as bool : null;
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
  ConversationStep(Map<String, dynamic> data)
    : name = data['name'] as String,
      status = data['status'] as String,
      durationMs = data['durationMs'] as int?;
}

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
  ConversationDetail(Map<String, dynamic> data, {ConversationDetail? previous})
    : session = Conversation(asJsonMap(data['session'])),
      cursor = data['cursor'] as String?,
      interactions = [
        for (final entry in data['interactions'] as List? ?? const [])
          RemoteInteractionEntry.fromJson(asJsonMap(entry)),
      ],
      turns = _turns(data, previous);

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
