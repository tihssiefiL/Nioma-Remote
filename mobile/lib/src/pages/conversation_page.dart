import '../conversation_cache.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import '../api_client.dart';
import '../attachment_picker.dart';
import '../attachments.dart';
import '../drafts.dart';
import '../format.dart';
import '../models.dart';
import '../signing.dart';
import '../widgets/attachment_chips.dart';
import '../widgets/interaction_cards.dart';
import '../conversation.dart';
import '../desktop_session.dart';
import '../widgets/error_banner.dart';
import '../widgets/chat_composer.dart';
import 'turn_changes_page.dart';
import 'attachment_page.dart';

class ConversationPage extends StatefulWidget {
  const ConversationPage({
    super.key,
    required this.session,
    required this.id,
    this.cache,
    this.offline = false,
  });
  final bool offline;
  final ConversationCache? cache;
  final DesktopSession session;
  final String id;
  @override
  State<ConversationPage> createState() => _ConversationPageState();
}

class _ConversationPageState extends State<ConversationPage>
    with WidgetsBindingObserver {
  final input = TextEditingController();
  final focusNode = FocusNode();
  final scroll = ScrollController();
  Timer? timer;
  ConversationDetail? detail;
  bool _cached = false;
  bool _checkedCache = false;
  DateTime? _savedAt;
  Future<void> _restore() async {
    final value = await widget.cache?.read(widget.id);
    if (!mounted || !active || detail != null) return;
    setState(() {
      _checkedCache = true;
      detail = value;
      _cached = value != null;
    });
  }

  void _save(ConversationDetail data, {bool force = false}) {
    if (widget.cache == null || _cached || data.session.id != widget.id) return;
    final now = DateTime.now();
    if (!force &&
        data.session.running &&
        _savedAt != null &&
        now.difference(_savedAt!) < const Duration(seconds: 4)) {
      return;
    }
    _savedAt = now;
    unawaited(widget.cache!.save(data));
  }

  String? error;
  bool sending = false;
  bool active = true;
  int generation = 0;
  final Map<String, ({String signature, Widget widget})> _turnCache = {};

  final List<ComposerAttachment> _attachments = <ComposerAttachment>[];
  late final AttachmentUploader _uploader;
  int _localSeq = 0;
  String? _pendingRequestId;
  String? _pendingSignature;

  String get _draftKey => 'conv:${widget.session.profile.id}:${widget.id}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _uploader = AttachmentUploader(widget.session, onUpdate: _onUploadUpdate);
    final draft = DraftStore.instance.read(_draftKey);
    if (draft != null && draft.isNotEmpty) input.text = draft;
    input.addListener(_saveDraft);
    unawaited(_restore());
    resume();
  }

  void _saveDraft() {
    DraftStore.instance.write(_draftKey, input.text);
  }

  void _onUploadUpdate(ComposerAttachment item) {
    if (!mounted) return;
    setState(() => _replaceAttachment(item));
  }

  void _replaceAttachment(ComposerAttachment item) {
    final index = _attachments.indexWhere(
      (entry) => entry.localId == item.localId,
    );
    if (index >= 0) _attachments[index] = item;
  }

  bool get _hasUploading => _attachments.any((item) => item.isUploading);
  bool get _hasFailed => _attachments.any((item) => item.isFailed);

  String? get _blockedReason {
    if (_hasFailed) return '有附件上传失败，移除或重试后再发送';
    return null;
  }

  Future<void> _pickAttachments(AttachmentSourceKind source) async {
    final current = detail;
    if (current == null) return;
    if (!widget.session.supportsAttachments) return;
    final limits =
        widget.session.attachmentLimits ?? const RemoteAttachmentLimits();
    final picked = await AttachmentPicker.pick(source);
    if (picked.isEmpty || !mounted) return;
    for (final file in picked) {
      if (_attachments.length >= limits.maxPerTurn) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('每轮最多 ${limits.maxPerTurn} 个附件')),
        );
        break;
      }
      final problem = validateAttachmentLocally(file, limits);
      if (problem != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(problem)));
        continue;
      }
      final item = ComposerAttachment(
        localId: 'local-${_localSeq++}',
        name: file.name,
        mimeType: file.mimeType,
        size: file.size,
        isImage: file.isImage,
        bytes: file.bytes,
        localPath: file.path,
      );
      setState(() => _attachments.add(item));
      unawaited(
        _uploader.upload(
          item,
          projectId: current.session.projectId,
          sessionId: widget.id,
        ),
      );
    }
  }

  Future<void> _retryAttachment(ComposerAttachment item) async {
    final current = detail;
    if (current == null) return;
    final retrying = item.copyWith(
      state: AttachmentState.uploading,
      progress: 0,
      clearError: true,
    );
    setState(() => _replaceAttachment(retrying));
    await _uploader.upload(
      retrying,
      projectId: current.session.projectId,
      sessionId: widget.id,
    );
  }

  void _removeAttachment(ComposerAttachment item) {
    if (item.isUploading) unawaited(_uploader.cancel(item));
    setState(() {
      _attachments.removeWhere((entry) => entry.localId == item.localId);
    });
  }

  void _applyReference(String reference) {
    final existing = input.text.trimRight();
    final next = existing.isEmpty ? '$reference\n' : '$existing\n$reference\n';
    input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    DraftStore.instance.write(_draftKey, next);
    focusNode.requestFocus();
  }

  Future<void> _openTurnChanges(ConversationTurn turn) async {
    final reference = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => TurnChangesPage(
          session: widget.session,
          sessionId: widget.id,
          turnId: turn.id,
        ),
      ),
    );
    if (reference != null && mounted) _applyReference(reference);
  }

  void resume() {
    active = true;
    refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && detail?.session.running == true) {
      _save(detail!, force: true);
    }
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
    if (detail?.session.running == true) _save(detail!, force: true);
    input.removeListener(_saveDraft);
    input.dispose();
    focusNode.dispose();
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
          _cached = false;
          detail = data;
          error = null;
        });
      }
      if (!identical(data, previous)) _save(data);
    } on RemoteApiException catch (e) {
      if (!mounted || token != generation) return;
      if ([
        'REMOTE_SESSION_UNAVAILABLE',
        'REMOTE_PROJECT_NOT_ALLOWED',
        'REMOTE_DEVICE_UNKNOWN',
      ].contains(e.code)) {
        active = false;
        unawaited(
          widget.cache?.remove(
            e.code == 'REMOTE_DEVICE_UNKNOWN' ? null : widget.id,
          ),
        );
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
        // 空闲时也带游标，避免重复下载和解析全部历史。旧版或断线后取完整快照。
        final canWatch = detail?.cursor != null && error == null;
        final follow = canWatch && detail!.session.running;
        timer = Timer(
          follow
              ? const Duration(milliseconds: 80)
              : const Duration(seconds: 2),
          () => refresh(watch: canWatch),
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
    if (_cached || sending || text.isEmpty || detail == null) return;
    if (_hasUploading || _hasFailed) return;
    setState(() => sending = true);
    final attachmentIds = [
      for (final item in _attachments)
        if (item.isUploaded) item.remoteId!,
    ];
    final signature = '$text|${attachmentIds.join(',')}';
    if (_pendingRequestId == null || _pendingSignature != signature) {
      // 发送超时重试沿用同一请求标识：桌面据此返回原结果，不重复触发模型。
      _pendingRequestId = newRequestId();
      _pendingSignature = signature;
    }
    try {
      await widget.session.sendConversation(
        detail!.session.projectId,
        text,
        sessionId: widget.id,
        attachmentIds: attachmentIds,
        requestId: _pendingRequestId,
      );
      _pendingRequestId = null;
      _pendingSignature = null;
      if (!mounted) return;
      input.clear();
      DraftStore.instance.clear(_draftKey);
      setState(() => _attachments.clear());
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

  String _turnSignature(
    BuildContext context,
    ConversationTurn turn,
    List<RemoteInteractionEntry> interactions,
  ) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final buffer = StringBuffer()
      ..write(turn.id)
      ..write('|')
      ..write(turn.status)
      ..write('|')
      ..write(turn.phase)
      ..write('|')
      ..write(turn.input.length)
      ..write(':')
      ..write(turn.input.hashCode)
      ..write('|')
      ..write(turn.text.length)
      ..write(':')
      ..write(turn.text.hashCode)
      ..write('|')
      ..write(turn.startedAt ?? '')
      ..write('|')
      ..write(turn.thinking.length)
      ..write(':')
      ..write(turn.thinking.hashCode)
      ..write('|')
      ..write(theme.brightness.index)
      ..write('|')
      ..write(theme.colorScheme.primary.toARGB32())
      ..write('|')
      ..write(theme.colorScheme.surface.toARGB32())
      ..write('|')
      ..write(theme.colorScheme.surfaceContainerHighest.toARGB32())
      ..write('|')
      ..write(size.width.toStringAsFixed(1))
      ..write('|')
      ..write(MediaQuery.textScalerOf(context).scale(16));
    for (final step in turn.steps) {
      buffer
        ..write('|s:')
        ..write(step.name)
        ..write(':')
        ..write(step.status)
        ..write(':')
        ..write(step.durationMs);
    }
    for (final decision in turn.decisions) {
      buffer
        ..write('|d:')
        ..write(decision);
    }
    for (final attachment in turn.attachments) {
      buffer
        ..write('|a:')
        ..write(attachment.id)
        ..write(':')
        ..write(attachment.name)
        ..write(':')
        ..write(attachment.mimeType);
    }
    for (final change in turn.changes) {
      buffer
        ..write('|c:')
        ..write(change.path)
        ..write(':')
        ..write(change.added)
        ..write(':')
        ..write(change.removed);
    }
    for (final entry in interactions) {
      buffer
        ..write('|i:')
        ..write(entry.id)
        ..write(':')
        ..write(entry.kind)
        ..write(':')
        ..write(entry.expiresAt)
        ..write(':')
        ..write(entry.risk)
        ..write(':')
        ..write(entry.canApprove)
        ..write(':')
        ..write(entry.canReject)
        ..write(':')
        ..write(entry.requiresLongPress)
        ..write(':')
        ..write(entry.ruleTitle)
        ..write(':')
        ..write(entry.goal)
        ..write(':')
        ..write(entry.questions.length)
        ..write(':')
        ..write(entry.steps.length)
        ..write(':')
        ..write(entry.scope.length)
        ..write(':')
        ..write(entry.verification.length)
        ..write(':')
        ..write(entry.risks.length);
    }
    return buffer.toString();
  }

  Widget _buildTurnItem(BuildContext context, ConversationDetail data, int i) {
    final forwardIndex = data.turns.length - 1 - i;
    final turn = data.turns[forwardIndex];
    final interactions = i == 0 && error == null
        ? data.interactions
        : const <RemoteInteractionEntry>[];
    final key = turn.id.isNotEmpty ? turn.id : 'index-$forwardIndex';
    final signature = _turnSignature(context, turn, interactions);
    final cached = _turnCache[key];
    if (cached != null && cached.signature == signature) {
      return cached.widget;
    }
    final widget = _buildTurnWidget(context, turn, interactions);
    // 只保留最近构建的轮次，避免滚动时一直持有历史组件和回调。
    if (cached == null && _turnCache.length >= 48) {
      _turnCache.remove(_turnCache.keys.first);
    }
    _turnCache[key] = (signature: signature, widget: widget);
    return widget;
  }

  Widget _buildTurnWidget(
    BuildContext context,
    ConversationTurn turn,
    List<RemoteInteractionEntry> interactions,
  ) {
    final theme = Theme.of(context);
    final markdownStyle = MarkdownStyleSheet.fromTheme(
      theme,
    ).copyWith(p: theme.textTheme.bodyLarge?.copyWith(height: 1.55));
    final sentAt = turn.startedAt;
    final timeStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * .8,
                ),
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 16,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  color: theme.colorScheme.surfaceContainerHighest,
                ),
                child: SelectableText(turn.input),
              ),
              // 用户消息的发送时间：跟桌面端同一种写法（年-月-日 时:分）。
              if (sentAt != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(formatMessageTime(sentAt), style: timeStyle),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (turn.attachments.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: HistoryAttachments(
              items: turn.attachments,
              onOpen: (index) {
                Navigator.of(this.context).push(
                  MaterialPageRoute(
                    builder: (_) => AttachmentPage(
                      item: turn.attachments[index],
                      session: widget.session,
                      sessionId: widget.id,
                      turnId: turn.id,
                      index: index,
                    ),
                  ),
                );
              },
            ),
          ),
        _TurnActivity(key: ValueKey(turn.id), turn: turn),
        if (turn.text.isNotEmpty) ...[
          // 整条回复共享选择区域，避免每段都创建 EditableText。
          SelectionArea(
            child: MarkdownBody(data: turn.text, styleSheet: markdownStyle),
          ),
          if (sentAt != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(formatMessageTime(sentAt), style: timeStyle),
            ),
        ],
        if (turn.changes.isNotEmpty)
          _TurnChangesRow(turn: turn, onOpen: () => _openTurnChanges(turn)),
        for (final entry in interactions)
          InteractionCard(
            key: ValueKey(entry.id),
            entry: entry,
            showTask: false,
            onRespond: (decision, {answers, feedback}) => respond(
              entry,
              decision: decision.isEmpty ? null : decision,
              answers: answers,
              feedback: feedback,
            ),
          ),
        if (turn.status != 'done' && turn.status != 'running')
          Text(switch (turn.status) {
            'cached' => '回复未同步完',
            'failed' => '回复失败',
            'stopped' => '已停止',
            _ => '已中断',
          }, style: theme.textTheme.labelMedium),
        const SizedBox(height: 20),
      ],
    );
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
            if (_cached || (data != null && error != null))
              const InfoBanner(
                message: '当前显示缓存记录，重新连接后会自动更新。',
                icon: Icons.history,
              ),
            Expanded(
              child: data == null
                  ? Center(
                      child: _checkedCache && (error != null || widget.offline)
                          ? const Text('本机暂无缓存，连接后会自动加载。')
                          : const CircularProgressIndicator(),
                    )
                  : ListView.builder(
                      reverse: true,
                      controller: scroll,
                      padding: const EdgeInsets.all(16),
                      addAutomaticKeepAlives: false,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: data.turns.length,
                      itemBuilder: (context, i) =>
                          _buildTurnItem(context, data, i),
                    ),
            ),
            if (data != null && !_cached)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                child: Column(
                  children: [
                    if (data.session.pendingInteractionId != null &&
                        data.interactions.isEmpty)
                      Text('电脑端有确认项，请稍后刷新', style: theme.textTheme.labelSmall),
                    ChatComposer(
                      controller: input,
                      focusNode: focusNode,
                      busy: sending || _hasUploading,
                      onSend: data.session.running ? null : send,
                      attachmentsEnabled: widget.session.supportsAttachments,
                      attachments: _attachments,
                      onAttach: _pickAttachments,
                      onRemoveAttachment: _removeAttachment,
                      onRetryAttachment: _retryAttachment,
                      blockedReason: _blockedReason,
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

/// 每轮回复下的改动摘要：文件数、增删行数与「查看改动」入口。
class _TurnChangesRow extends StatelessWidget {
  const _TurnChangesRow({required this.turn, required this.onOpen});
  final ConversationTurn turn;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final added = turn.addedLines;
    final removed = turn.removedLines;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(
            Icons.difference_outlined,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '改动 ${turn.changes.length} 个文件'
              '${added > 0 || removed > 0 ? '  +$added -$removed' : ''}',
              style: theme.textTheme.labelMedium,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(onPressed: onOpen, child: const Text('查看改动')),
        ],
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
