import 'models.dart';

class Conversation {
  final String id, projectId, title;
  final String? workerTaskId, lastRunId, pendingInteractionId;
  final bool running;
  Conversation(Map<String, dynamic> json)
    : id = json['id'] as String,
      projectId = json['projectId'] as String,
      title = json['title'] as String,
      workerTaskId = json['workerTaskId'] as String?,
      pendingInteractionId = json['pendingInteractionId'] as String?,
      lastRunId = json['lastRunId'] as String?,
      running = json['running'] == true;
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
  final List<ConversationStep> steps;
  final List<String> decisions;
  ConversationTurn(Map<String, dynamic> data, {String? originalInput})
    : id = data['id'] as String? ?? '',
      input = originalInput ?? data['input'] as String,
      text = data['text'] as String,
      status = data['status'] as String,
      thinking = data['thinking'] as String? ?? '',
      phase = data['phase'] as String? ?? '',
      steps = [
        for (final step in data['steps'] as List? ?? const [])
          ConversationStep(asJsonMap(step)),
      ],
      decisions = [
        for (final item in data['decisions'] as List? ?? const [])
          '${item["title"]} · ${item["approved"] == true ? "已批准" : "已拒绝"}',
      ];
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
      ConversationTurn(update, originalInput: last.input),
    ];
  }
}
