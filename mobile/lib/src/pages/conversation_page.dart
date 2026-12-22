import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import '../api_client.dart';
import '../models.dart';
import '../widgets/interaction_cards.dart';
import '../conversation.dart';
import '../desktop_session.dart';
import '../widgets/error_banner.dart';
import '../widgets/chat_composer.dart';

class ConversationPage extends StatefulWidget {
  const ConversationPage({super.key, required this.session, required this.id});
  final DesktopSession session;
  final String id;
  @override
  State<ConversationPage> createState() => _ConversationPageState();
}

class _ConversationPageState extends State<ConversationPage>
    with WidgetsBindingObserver {
  final input = TextEditingController();
  final scroll = ScrollController();
  Timer? timer;
  ConversationDetail? detail;
  String? error;
  bool sending = false;
  bool active = true;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    resume();
  }

  void resume() {
    active = true;
    refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      resume();
    } else {
      active = false;
      generation++;
      timer?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> refresh({bool watch = false}) async {
    if (!mounted || !active) return;
    timer?.cancel();
    final token = ++generation;
    final previous = detail;
    try {
      final data = watch && previous != null && previous.cursor != null
          ? await widget.session.watchConversation(previous)
          : await widget.session.conversation(widget.id);
      if (!mounted || generation != token) return;
      if (!identical(data, previous) || error != null) {
        setState(() {
          detail = data;
          error = null;
        });
      }
    } on RemoteApiException catch (e) {
      if (!mounted || token != generation) return;
      if ([
        'REMOTE_SESSION_UNAVAILABLE',
        'REMOTE_PROJECT_NOT_ALLOWED',
        'REMOTE_DEVICE_UNKNOWN',
      ].contains(e.code)) {
        active = false;
        setState(() => detail = null);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('对话已删除或不再可用')));
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      } else {
        setState(() => error = e.message);
      }
    } catch (e) {
      if (mounted && generation == token) setState(() => error = e.toString());
    } finally {
      if (mounted && active && token == generation) {
        // 旧版电脑没有游标，仍按原周期刷新。断线后重新获取完整快照。
        final follow = detail?.cursor != null && error == null;
        timer = Timer(
          follow
              ? const Duration(milliseconds: 80)
              : const Duration(seconds: 2),
          () => refresh(watch: follow),
        );
      }
    }
  }

  Future<void> respond(
    RemoteInteractionEntry entry, {
    String? decision,
    List<List<String>>? answers,
    String? feedback,
  }) async {
    try {
      final result = await widget.session.respondInteraction(
        interactionId: entry.id,
        kind: entry.kind,
        sessionId: widget.id,
        decision: decision,
        answers: answers,
        feedback: feedback,
      );
      if (!mounted) return;
      final message = !result.accepted
          ? '交互项已失效或已由另一端处理'
          : entry.isAskUser
          ? '已回答电脑端提问'
          : entry.isPlan
          ? (decision == 'approve' ? '已批准执行方案' : '已反馈调整意见')
          : (decision == 'approve' ? '已批准本次操作' : '已拒绝本次操作');
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      await refresh();
    }
  }

  Future<void> send() async {
    final text = input.text.trim();
    if (sending || text.isEmpty || detail == null) return;
    setState(() => sending = true);
    try {
      await widget.session.sendConversation(
        detail!.session.projectId,
        text,
        sessionId: widget.id,
      );
      if (!mounted) return;
      input.clear();
      if (scroll.hasClients) scroll.jumpTo(0);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('未确认发送，请先查看最新记录。$e')));
      }
    } finally {
      if (mounted) {
        setState(() => sending = false);
        await refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = detail;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          data?.session.title ?? '项目对话',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (error != null) ErrorBanner(message: error!, onRetry: refresh),
            Expanded(
              child: data == null
                  ? Center(
                      child: error == null
                          ? const CircularProgressIndicator()
                          : null,
                    )
                  : ListView.builder(
                      reverse: true,
                      controller: scroll,
                      padding: const EdgeInsets.all(16),
                      itemCount: data.turns.length,
                      itemBuilder: (context, i) {
                        final turn = data.turns[data.turns.length - 1 - i];
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Align(
                              alignment: Alignment.centerRight,
                              child: Container(
                                constraints: BoxConstraints(
                                  maxWidth:
                                      MediaQuery.sizeOf(context).width * .8,
                                ),
                                margin: const EdgeInsets.only(bottom: 18),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                  horizontal: 16,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(20),
                                  color:
                                      theme.colorScheme.surfaceContainerHighest,
                                ),
                                child: SelectableText(turn.input),
                              ),
                            ),
                            _TurnActivity(key: ValueKey(turn.id), turn: turn),
                            if (turn.text.isNotEmpty)
                              MarkdownBody(
                                data: turn.text,
                                selectable: true,
                                styleSheet: MarkdownStyleSheet.fromTheme(theme)
                                    .copyWith(
                                      p: theme.textTheme.bodyLarge?.copyWith(
                                        height: 1.55,
                                      ),
                                    ),
                              ),
                            if (i == 0)
                              for (final entry in data.interactions)
                                InteractionCard(
                                  key: ValueKey(entry.id),
                                  entry: entry,
                                  showTask: false,
                                  onRespond:
                                      (decision, {answers, feedback}) =>
                                          respond(
                                            entry,
                                            decision: decision.isEmpty
                                                ? null
                                                : decision,
                                            answers: answers,
                                            feedback: feedback,
                                          ),
                                ),
                            if (turn.status != 'done' &&
                                turn.status != 'running')
                              Text(switch (turn.status) {
                                'failed' => '回复失败',
                                'stopped' => '已停止',
                                _ => '已中断',
                              }, style: theme.textTheme.labelMedium),
                            const SizedBox(height: 28),
                          ],
                        );
                      },
                    ),
            ),
            if (data != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                child: Column(
                  children: [
                    if (data.session.pendingInteractionId != null &&
                        data.interactions.isEmpty)
                      Text(
                        '电脑端有确认项，请稍后刷新',
                        style: theme.textTheme.labelSmall,
                      ),
                    ChatComposer(
                      controller: input,
                      busy: sending,
                      onSend: data.session.running ? null : send,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TurnActivity extends StatelessWidget {
  const _TurnActivity({super.key, required this.turn});
  final ConversationTurn turn;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final live = turn.status == 'running';
    final thinking = live && turn.phase == 'thinking';
    final running = turn.steps.where((s) => s.status == 'running').lastOrNull;
    final phase = switch (turn.phase) {
      'thinking' => '正在思考…',
      'tool' => '正在调用 ${running?.name ?? "工具"}',
      'waiting_approval' => '等待审批',
      'writing' => '正在回复…',
      _ => '正在处理…',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (live)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              phase,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
        if (turn.thinking.isNotEmpty)
          ExpansionTile(
            key: ValueKey(thinking),
            initiallyExpanded: thinking,
            tilePadding: EdgeInsets.zero,
            title: const Text('思考过程'),
            leading: const Icon(Icons.psychology_outlined),
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 208),
                child: SingleChildScrollView(
                  reverse: true,
                  primary: false,
                  child: SelectableText(
                    turn.thinking,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      height: 1.5,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        if (turn.steps.isNotEmpty)
          ExpansionTile(
            initiallyExpanded: live,
            tilePadding: EdgeInsets.zero,
            leading: const Icon(Icons.terminal_rounded),
            title: Text('工具调用（${turn.steps.length}）'),
            children: [
              for (final step in turn.steps)
                ListTile(
                  dense: true,
                  leading: Icon(
                    switch (step.status) {
                      'running' => Icons.timelapse,
                      'ok' => Icons.check_circle_outline,
                      _ => Icons.error_outline,
                    },
                    color: step.status == 'error'
                        ? theme.colorScheme.error
                        : null,
                  ),
                  title: Text(step.name),
                  trailing: Text(switch (step.status) {
                    'running' => '执行中',
                    'ok' =>
                      step.durationMs == null
                          ? '已完成'
                          : '已完成 · ${step.durationMs} ms',
                    _ => '失败',
                  }),
                ),
            ],
          ),
        for (final decision in turn.decisions)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(decision, style: theme.textTheme.labelMedium),
          ),
        if (turn.steps.isNotEmpty || turn.thinking.isNotEmpty)
          const SizedBox(height: 10),
      ],
    );
  }
}
