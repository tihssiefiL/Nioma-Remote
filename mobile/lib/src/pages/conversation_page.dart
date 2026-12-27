import '../conversation_cache.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import '../api_client.dart';
import '../attachment_picker.dart';
import '../attachments.dart';
import '../drafts.dart';
import '../format.dart';
import '../link_opener.dart';
import '../models.dart';
import '../signing.dart';
import '../widgets/attachment_chips.dart';
import '../widgets/interaction_cards.dart';
import '../conversation.dart';
import '../desktop_session.dart';
import '../widgets/error_banner.dart';
import '../widgets/chat_composer.dart';
import '../widgets/model_picker.dart';
import '../widgets/tools_switch.dart';
import '../widgets/session_tasks_panel.dart';
import '../widgets/auto_mode_switch.dart';
import 'turn_changes_page.dart';
import 'attachment_page.dart';

class ConversationPage extends StatefulWidget {
  const ConversationPage({
    super.key,
    required this.session,
    required this.id,
    this.cache,
    this.offline = false,
    this.general = false,
    this.initialTurnId,
  });
  final bool offline;
  final ConversationCache? cache;
  final DesktopSession session;
  final String id;

  /// 会话是否属于通用会话（Chat）；详情回来前的草稿键与入口隐藏用，
  /// 详情加载后以宿主返回的 scope 为准。
  final bool general;

  /// 从搜索结果打开时定位到的轮次 id：到达后滚动并高亮该轮。
  final String? initialTurnId;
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
  String? _highlightTurnId;
  final GlobalKey _highlightKey = GlobalKey();
  bool _scrolledToHighlight = false;
  int _highlightAttempts = 0;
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

  /// 详情加载前用入口传入的范围，加载后以宿主返回的 scope 为准。
  bool get _isGeneral => detail?.session.isGeneral ?? widget.general;

  String get _draftKey => DraftKeys.conversation(
    widget.session.profile.id,
    _isGeneral ? 'general' : 'project',
    widget.id,
  );

  /// 旧版按「设备 + 会话」存的草稿：项目会话保持可读，通用会话不去猜。
  String? _readDraft() {
    final draft = DraftStore.instance.read(_draftKey);
    if (draft != null) return draft;
    if (_isGeneral) return null;
    return DraftStore.instance.read(
      DraftKeys.legacyConversation(widget.session.profile.id, widget.id),
    );
  }

  @override
  void initState() {
    super.initState();
    _highlightTurnId = widget.initialTurnId;
    WidgetsBinding.instance.addObserver(this);
    _uploader = AttachmentUploader(widget.session, onUpdate: _onUploadUpdate);
    final draft = _readDraft();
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
    if (state == AppLifecycleState.paused) {
      if (detail?.session.running == true) _save(detail!, force: true);
      unawaited(DraftStore.instance.flush());
    }
    if (state == AppLifecycleState.resumed) {
      resume();
    } else {
      active = false;
      generation++;
      timer?.cancel();
    }
  }

  /// 从搜索命中打开：把目标轮次滚到可见位置（reverse 列表按索引估算后再 ensureVisible）。
  void _scheduleHighlightScroll() {
    final id = _highlightTurnId;
    final data = detail;
    if (id == null || data == null || _scrolledToHighlight) return;
    if (_highlightAttempts >= 12) return;
    final forwardIndex = data.turns.indexWhere((turn) => turn.id == id);
    if (forwardIndex < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _scrolledToHighlight) return;
      final target = _highlightKey.currentContext;
      if (target != null) {
        _scrolledToHighlight = true;
        unawaited(
          Scrollable.ensureVisible(
            target,
            alignment: 0.2,
            duration: const Duration(milliseconds: 200),
          ),
        );
        return;
      }
      // 目标轮次尚未构建：reverse 列表里按倒序索引估算一次跳转，下一帧再确认。
      _highlightAttempts++;
      final itemIndex = data.turns.length - 1 - forwardIndex;
      if (scroll.hasClients) {
        final position = scroll.position;
        final estimate = (itemIndex * 120.0).clamp(
          0.0,
          position.maxScrollExtent,
        );
        scroll.jumpTo(estimate);
      }
      _scheduleHighlightScroll();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    if (detail?.session.running == true) _save(detail!, force: true);
    input.removeListener(_saveDraft);
    // 离页前提交待写草稿（发送成功只清本次已提交的版本）。
    unawaited(DraftStore.instance.flush());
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
        _scheduleHighlightScroll();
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

  bool _switchingTools = false;
  bool _switchingAutoMode = false;
  bool _switchingModel = false;
  bool _enqueueing = false;
  String? _pendingEnqueueId;
  String? _pendingEnqueueSignature;

  /// 禁止切换工具开关的原因（运行中、有排队轮次、等待交互、切换请求未结束、离线）。
  String? _toolsLockedReason(ConversationDetail data) {
    if (widget.offline || error != null) return '离线';
    if (_switchingTools) return '正在切换';
    final session = data.session;
    final reason = session.toolsLockedReason;
    if (session.running || reason == 'running') return '回复进行中';
    if (reason == 'queued' || data.queue.isNotEmpty) return '有排队轮次';
    if (reason == 'pending' ||
        session.pendingInteractionId != null ||
        data.interactions.isNotEmpty) {
      return '等待交互处理';
    }
    if (session.toolsLocked) return '暂不可切换';
    if (sending) return '正在发送';
    return null;
  }

  /// 禁止切换全自动开关的原因（离线、切换中、正在发送）。
  ///
  /// 全自动在运行中也可以切换（正是要免审批时才需要），所以不像工具开关那样按
  /// 运行中/等待交互锁定。
  String? _autoModeLockedReason(ConversationDetail data) {
    if (widget.offline || error != null) return '离线';
    if (_switchingAutoMode) return '正在切换';
    if (sending) return '正在发送';
    return null;
  }

  /// 切换完全自动模式：开启前二次确认（说明只取消问人、不扩大授权边界），
  /// 成功后按宿主状态刷新；失败按错误码提示并重读一次宿主状态。
  Future<void> _setAutoMode(bool enabled) async {
    final current = detail;
    if (current == null || _switchingAutoMode) return;
    if (current.session.autoMode == enabled) return;
    final locked = _autoModeLockedReason(current);
    if (locked != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('暂不能切换全自动：$locked')));
      return;
    }
    if (enabled) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('开启全自动模式'),
          content: const Text(
            '本会话不再弹出审批、方案确认与提问，全部自动通过。\n'
            '文件与目录授权边界不变：未授权的路径仍然写不进去。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('开启全自动'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _switchingAutoMode = true);
    try {
      await widget.session.setConversationAutoMode(
        widget.id,
        enabled,
        expectedAutoMode: current.session.autoMode,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(enabled ? '已开启全自动模式' : '已关闭全自动模式')),
        );
      }
    } catch (e) {
      if (mounted) {
        final message = e is RemoteApiException
            ? switch (e.code) {
                'REMOTE_STATE_CHANGED' => '会话状态已变化，已重新读取电脑端状态',
                'CAPABILITY_UNAVAILABLE' => '当前会话不支持全自动模式',
                'REMOTE_METHOD_UNKNOWN' => '电脑端版本不支持全自动模式，请更新电脑端',
                'REMOTE_SESSION_UNAVAILABLE' => '会话已删除或不可访问',
                _ => '切换失败：${e.message}',
              }
            : '切换失败：$e';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _switchingAutoMode = false);
      // 无论成功失败都重新读取宿主状态：不能把未知结果显示成成功。
      await refresh();
    }
  }

  /// 运行中、等待交互、切换未结束或离线时禁止切换模型。
  String? _modelLockedReason(ConversationDetail data) {
    if (widget.offline || error != null) return '离线';
    if (_switchingModel) return '正在切换';
    final session = data.session;
    if (session.running || session.toolsLockedReason == 'running') {
      return '回复进行中';
    }
    if (session.toolsLockedReason == 'pending' ||
        session.pendingInteractionId != null ||
        data.interactions.isNotEmpty) {
      return '等待交互处理';
    }
    if (session.toolsLockedReason == 'queued' || data.queue.isNotEmpty) {
      return '有排队轮次';
    }
    if (sending) return '正在发送';
    return null;
  }

  Future<void> _setModel() async {
    final current = detail;
    if (current == null || _switchingModel) return;
    final locked = _modelLockedReason(current);
    if (locked != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('暂不能切换模型：$locked')));
      return;
    }
    setState(() => _switchingModel = true);
    try {
      final options = await widget.session.listModels();
      if (!mounted) return;
      final picked = await showModelPicker(
        context,
        options: options,
        channelId: current.session.channelId,
        modelId: current.session.modelId,
      );
      if (picked == null || !mounted) return;
      if (picked.channelId == current.session.channelId &&
          picked.modelId == current.session.modelId) {
        return;
      }
      final updated = await widget.session.setConversationModel(
        widget.id,
        picked.channelId,
        picked.modelId,
        expectedChannelId: current.session.channelId,
        expectedModelId: current.session.modelId,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已切换模型：${picked.displayLabel}')));
      if (updated.id.isNotEmpty) {
        // 以宿主返回的摘要为准刷新界面。
        unawaited(refresh());
      }
    } catch (e) {
      if (mounted) {
        final message = e is RemoteApiException
            ? switch (e.code) {
                'REMOTE_STATE_CHANGED' => '模型或会话状态已变化，已刷新电脑端状态',
                'SESSION_BUSY' => '当前轮次结束或处理完弹窗后再切换模型',
                'REMOTE_METHOD_UNKNOWN' => '电脑端版本不支持切换模型，请更新电脑端',
                _ => '切换模型失败：${e.message}',
              }
            : '切换模型失败：$e';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _switchingModel = false);
      // 无论成功失败都重新读取宿主状态，不把未知结果显示成成功。
      await refresh();
    }
  }

  /// 发送 / 入队成功后只清除**本次提交的版本**：请求期间用户继续输入的新内容与草稿保留。
  ///
  /// 比较的是 trim 后的文本：输入仍等于提交版本才清空输入框与草稿；已变化则不动
  /// （草稿由输入监听实时写入，保留用户新增的内容）。
  void _clearSubmittedDraft(String submitted, {bool legacy = false}) {
    if (input.text.trim() == submitted) {
      input.clear();
      DraftStore.instance.clear(_draftKey);
      if (legacy && !_isGeneral) {
        DraftStore.instance.clear(
          DraftKeys.legacyConversation(widget.session.profile.id, widget.id),
        );
      }
    }
    unawaited(DraftStore.instance.flush());
  }

  /// 运行中追加一条排队消息：绑定当前轮次，由电脑端唯一队列调度。
  /// 入队失败（如轮次已结束）保留草稿，不转成即时发送。
  Future<void> _enqueue() async {
    final current = detail;
    final text = input.text.trim();
    if (current == null || _enqueueing) return;
    if (text.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('先输入要排队的文字')));
      return;
    }
    if (!current.session.running) return;
    final runId = current.session.activeRunId;
    if (runId == null || runId.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('当前轮次已结束，请直接发送或刷新')));
      return;
    }
    if (_pendingEnqueueId == null ||
        _pendingEnqueueSignature != '$runId|$text') {
      _pendingEnqueueId = newRequestId();
      _pendingEnqueueSignature = '$runId|$text';
    }
    setState(() => _enqueueing = true);
    try {
      final result = await widget.session.enqueueConversation(
        widget.id,
        runId,
        text,
        requestId: _pendingEnqueueId!,
      );
      _pendingEnqueueId = null;
      _pendingEnqueueSignature = null;
      if (!mounted) return;
      // 按宿主的真实结果提示：queued / sending 才算排队中；已发出（sent）与已被移除
      // （removed）都不是排队成功，不自动重新入队，也不误报已发送。
      switch (result.status) {
        case 'removed':
          // 电脑端已从队列移除：保留草稿由用户决定是否重发；不自动重入队。
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('这条消息已被电脑端移除，未发送；草稿已保留')),
          );
        case 'sent':
          // 重试命中了先前已发出的同一条：不再排队，按已发出提示并清提交版本。
          _clearSubmittedDraft(text);
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('这条消息已发出，不再排队')));
        default:
          _clearSubmittedDraft(text);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                result.status == 'sending' ? '电脑端正在发送这条排队消息' : '已加入电脑端排队，按顺序发送',
              ),
            ),
          );
      }
    } catch (e) {
      if (mounted) {
        final message = e is RemoteApiException
            ? switch (e.code) {
                'REMOTE_RUN_STALE' => '本轮已结束，未加入排队；草稿已保留，可直接发送',
                'REMOTE_METHOD_UNKNOWN' => '电脑端版本不支持运行中追加，请等本轮结束',
                _ => '加入排队失败：${e.message}（草稿已保留）',
              }
            : '加入排队失败：$e（草稿已保留）';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _enqueueing = false);
      await refresh();
    }
  }

  Future<void> _setTools(bool enabled) async {
    final current = detail;
    if (current == null || _switchingTools) return;
    final target = enabled ? 'auto' : 'off';
    if ((current.session.tools == 'auto') == enabled) return;
    if (_toolsLockedReason(current) != null) return;
    if (!enabled) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('关闭工具？'),
          content: const Text('关闭后本会话的临时目录授权与执行许可会撤销，重新开启不会恢复旧授权。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('关闭工具'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _switchingTools = true);
    try {
      await widget.session.setConversationTools(
        widget.id,
        target,
        expectedTools: current.session.tools ?? 'off',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(target == 'auto' ? '已开启工具' : '已关闭工具')),
        );
      }
    } catch (e) {
      if (mounted) {
        final message = e is RemoteApiException
            ? switch (e.code) {
                'REMOTE_STATE_CHANGED' => '会话状态已变化，已重新读取电脑端状态',
                'SESSION_BUSY' => '会话正忙，等当前轮次结束再切换',
                'CAPABILITY_UNAVAILABLE' => '当前会话不支持切换工具',
                'REMOTE_METHOD_UNKNOWN' => '电脑端版本不支持切换工具，请更新电脑端',
                'REMOTE_SESSION_UNAVAILABLE' => '会话已删除或不可访问',
                _ => '切换失败：${e.message}',
              }
            : '切换失败：$e';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _switchingTools = false);
      // 无论成功失败都重新读取宿主状态：不能把未知结果显示成成功。
      await refresh();
    }
  }

  /// 停止当前轮次：必须带 sessionId 与 runId 精确匹配，旧轮次不会误停新回复。
  Future<void> _stop() async {
    final current = detail;
    if (current == null) return;
    final runId = current.session.activeRunId;
    if (runId == null || runId.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('当前没有可停止的回复')));
      await refresh();
      return;
    }
    try {
      await widget.session.stopConversation(widget.id, runId);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已请求停止当前回复')));
    } catch (e) {
      if (!mounted) return;
      final message = e is RemoteApiException
          ? switch (e.code) {
              'REMOTE_RUN_STALE' => '该轮次已结束，未影响新的回复',
              'REMOTE_METHOD_UNKNOWN' => '电脑端版本不支持停止，请更新电脑端',
              'REMOTE_SESSION_UNAVAILABLE' => '会话已删除或不可访问',
              _ => '停止失败：${e.message}',
            }
          : '停止失败：$e';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      await refresh();
    }
  }

  Future<void> _toggleSessionTask(RemoteSessionTaskItem task) async {
    final current = detail;
    if (current == null || current.session.running) return;
    final next = task.isCompleted ? 'pending' : 'completed';
    try {
      await widget.session.setSessionTaskStatus(
        widget.id,
        task.id,
        next,
        expectedStatus: task.status,
      );
    } on RemoteApiException catch (e) {
      if (!mounted) return;
      final message = switch (e.code) {
        'REMOTE_STATE_CHANGED' => '步骤状态已变化，已刷新',
        'CAPABILITY_UNAVAILABLE' => '当前会话不支持切换步骤',
        'REMOTE_METHOD_UNKNOWN' => '电脑端版本不支持切换步骤，请更新电脑端',
        _ => '切换步骤失败：${e.message}',
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('切换步骤失败：$e')));
    } finally {
      if (mounted) await refresh();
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
        // 通用会话没有项目：传 null 表示不带 projectId，配合下方 scope 声明范围。
        _isGeneral ? null : detail!.session.projectId,
        text,
        sessionId: widget.id,
        // 续聊沿用宿主返回的范围：通用会话必须显式声明 general，
        // 否则电脑端会按项目会话校验 projectId 并返回参数错误。
        scope: _isGeneral ? 'general' : null,
        attachmentIds: attachmentIds,
        requestId: _pendingRequestId,
      );
      _pendingRequestId = null;
      _pendingSignature = null;
      if (!mounted) return;
      _clearSubmittedDraft(text, legacy: true);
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
        ..write(step.durationMs)
        ..write(':')
        ..write(step.inputSummary?.length ?? 0)
        ..write(':')
        ..write(step.inputSummary?.hashCode ?? 0)
        ..write(':')
        ..write(step.output?.length ?? 0)
        ..write(':')
        ..write(step.output?.hashCode ?? 0);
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
                      includeGeneral: _isGeneral,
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
            child: MarkdownBody(
              data: turn.text,
              styleSheet: markdownStyle,
              onTapLink: (_, href, _) => openMarkdownLink(context, href),
            ),
          ),
          if (sentAt != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(formatMessageTime(sentAt), style: timeStyle),
            ),
        ],
        // Chat 隐藏项目改动入口（通用会话没有项目）。
        if (turn.changes.isNotEmpty && !_isGeneral)
          _TurnChangesRow(turn: turn, onOpen: () => _openTurnChanges(turn)),
        for (final entry in interactions)
          InteractionCard(
            key: ValueKey(entry.id),
            entry: entry,
            showTask: false,
            onStop: entry.isHostConfirm ? _stop : null,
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
                      itemBuilder: (context, i) {
                        final forwardIndex = data.turns.length - 1 - i;
                        final turnId = data.turns[forwardIndex].id;
                        final child = _buildTurnItem(context, data, i);
                        // 每轮挂稳定 key：新轮插入/轮询刷新时复用同一条目的
                        // 展开状态，不会因为列表位移把折叠状态重置。
                        final keyedChild = KeyedSubtree(
                          key: ValueKey(
                            'turn-${turnId.isNotEmpty ? turnId : 'index-$forwardIndex'}',
                          ),
                          child: child,
                        );
                        if (turnId == _highlightTurnId) {
                          // 只有被定位的那一轮挂全局键：用来滚到可见位置并高亮。
                          return Container(
                            key: ValueKey('turn-highlight-$turnId'),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primaryContainer
                                  .withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            child: KeyedSubtree(
                              key: _highlightKey,
                              child: keyedChild,
                            ),
                          );
                        }
                        return keyedChild;
                      },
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
                    if (data.queue.isNotEmpty)
                      _QueueSummary(
                        items: data.queue,
                        paused: data.queuePaused,
                      ),
                    if (_isGeneral && widget.session.supportsSetTools) ...[
                      Row(
                        children: [
                          ToolsSwitch(
                            value: data.session.toolsEnabled,
                            onChanged: _toolsLockedReason(data) == null
                                ? _setTools
                                : null,
                            lockedReason: _toolsLockedReason(data),
                            compact: true,
                          ),
                          const Spacer(),
                          if (data.session.running &&
                              widget.session.supportsStop)
                            TextButton.icon(
                              onPressed: _stop,
                              icon: const Icon(
                                Icons.stop_circle_outlined,
                                size: 18,
                              ),
                              label: const Text('停止'),
                            ),
                        ],
                      ),
                    ] else if ((!_isGeneral &&
                            widget.session.supportsAutoMode) ||
                        (data.session.running &&
                            !_isGeneral &&
                            widget.session.supportsStop))
                      Row(
                        children: [
                          if (!_isGeneral && widget.session.supportsAutoMode)
                            AutoModeSwitch(
                              value: data.session.autoMode,
                              onChanged: _autoModeLockedReason(data) == null
                                  ? _setAutoMode
                                  : null,
                              lockedReason: _autoModeLockedReason(data),
                              compact: true,
                            ),
                          const Spacer(),
                          if (data.session.running &&
                              !_isGeneral &&
                              widget.session.supportsStop)
                            TextButton.icon(
                              onPressed: _stop,
                              icon: const Icon(
                                Icons.stop_circle_outlined,
                                size: 18,
                              ),
                              label: const Text('停止'),
                            ),
                        ],
                      ),
                    if (data.session.running && widget.session.supportsEnqueue)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '回复进行中：可直接排队，电脑端按顺序发送',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              // 输入内容不触发父级重建：按钮保持可点，空内容在 _enqueue 里提示。
                              onPressed: _enqueueing ? null : _enqueue,
                              icon: const Icon(Icons.queue_play_next, size: 18),
                              label: const Text('排队发送'),
                            ),
                          ],
                        ),
                      ),
                    // 模型切换放在输入框上方，与新建会话页保持一致。
                    if (widget.session.supportsModelSelect)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  onPressed: _setModel,
                                  icon: const Icon(Icons.memory, size: 18),
                                  label: Text(
                                    '模型：${data.session.modelId ?? '电脑默认'}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    SessionTasksPanel(
                      tasks: data.tasks,
                      running: data.session.running,
                      onToggle:
                          widget.session.supportsSessionTasks &&
                              !_cached &&
                              !widget.offline
                          ? _toggleSessionTask
                          : null,
                    ),
                    ChatComposer(
                      controller: input,
                      focusNode: focusNode,
                      busy: sending || _hasUploading,
                      onSend: data.session.running ? null : send,
                      // 首版通用会话隐藏上传入口（不借用当前项目上传链路）。
                      attachmentsEnabled:
                          widget.session.supportsAttachments && !_isGeneral,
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

/// 电脑端该会话的排队快照：显示条目、顺序与发送状态（与桌面同一个队列）。
class _QueueSummary extends StatelessWidget {
  const _QueueSummary({required this.items, required this.paused});
  final List<RemoteQueueItem> items;
  final bool paused;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '排队中 · ${items.length}${paused ? '（已暂停）' : ''}',
            style: theme.textTheme.labelMedium,
          ),
          for (final (index, item) in items.indexed)
            Text(
              '${index + 1}. ${item.text}${item.isSending ? ' · 正在发送' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

class _TurnActivity extends StatefulWidget {
  const _TurnActivity({super.key, required this.turn});
  final ConversationTurn turn;
  @override
  State<_TurnActivity> createState() => _TurnActivityState();
}

class _TurnActivityState extends State<_TurnActivity> {
  /// 用户手动切换后固定；未操作时跟随运行状态（运行中展开，结束后收起）。
  bool? _thinkingExpanded;
  bool? _stepsExpanded;
  final Set<int> _expandedSteps = <int>{};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final turn = widget.turn;
    final live = turn.status == 'running';
    final running = turn.steps.where((s) => s.status == 'running').lastOrNull;
    final phase = switch (turn.phase) {
      'thinking' => '正在思考…',
      'tool' => '正在调用 ${running?.name ?? "工具"}',
      'waiting_approval' => '等待审批',
      'writing' => '正在回复…',
      _ => '正在处理…',
    };
    final thinkingOpen = _thinkingExpanded ?? live;
    final stepsOpen = _stepsExpanded ?? live;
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
          _CollapsibleSection(
            leading: const Icon(Icons.psychology_outlined),
            title: '思考过程',
            expanded: thinkingOpen,
            onToggle: () => setState(() => _thinkingExpanded = !thinkingOpen),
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
          _CollapsibleSection(
            leading: const Icon(Icons.terminal_rounded),
            title: '工具调用（${turn.steps.length}）',
            expanded: stepsOpen,
            onToggle: () => setState(() => _stepsExpanded = !stepsOpen),
            children: [
              for (final (index, step) in turn.steps.indexed)
                _StepTile(
                  key: ValueKey('step-$index-${step.name}'),
                  step: step,
                  expanded: _expandedSteps.contains(index),
                  onToggle: step.hasDetails
                      ? () => setState(() {
                          if (!_expandedSteps.remove(index)) {
                            _expandedSteps.add(index);
                          }
                        })
                      : null,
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

/// 自控展开状态的折叠区：轮询刷新不会重建内部 ExpansionTile 状态。
class _CollapsibleSection extends StatelessWidget {
  const _CollapsibleSection({
    required this.leading,
    required this.title,
    required this.expanded,
    required this.onToggle,
    required this.children,
  });
  final Widget leading;
  final String title;
  final bool expanded;
  final VoidCallback onToggle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: expanded,
          child: InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  leading,
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(title, style: theme.textTheme.titleSmall),
                  ),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (expanded) ...children,
      ],
    );
  }
}

class _StepTile extends StatelessWidget {
  const _StepTile({
    super.key,
    required this.step,
    required this.expanded,
    this.onToggle,
  });
  final ConversationStep step;
  final bool expanded;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusText = switch (step.status) {
      'running' => '执行中',
      'ok' => step.durationMs == null ? '已完成' : '已完成 · ${step.durationMs} ms',
      _ => '失败',
    };
    final summary = step.inputSummary;
    final output = step.output;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(switch (step.status) {
            'running' => Icons.timelapse,
            'ok' => Icons.check_circle_outline,
            _ => Icons.error_outline,
          }, color: step.status == 'error' ? theme.colorScheme.error : null),
          title: Text(step.name),
          subtitle: summary == null
              ? null
              : Text(
                  summary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                statusText,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: step.status == 'error'
                      ? theme.colorScheme.error
                      : null,
                ),
              ),
              if (onToggle != null) ...[
                const SizedBox(width: 4),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ],
          ),
          onTap: onToggle,
        ),
        if (expanded && step.hasDetails)
          Container(
            margin: const EdgeInsets.only(left: 32, bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (summary != null)
                  SelectableText(
                    summary,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                if (summary != null && output != null)
                  const SizedBox(height: 6),
                if (output != null)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 200),
                    child: SingleChildScrollView(
                      primary: false,
                      child: SelectableText(
                        output,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          height: 1.45,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
