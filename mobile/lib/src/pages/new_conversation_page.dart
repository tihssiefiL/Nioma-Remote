import 'dart:async';

import 'package:flutter/material.dart';

import '../attachment_picker.dart';
import '../attachments.dart';
import '../desktop_session.dart';
import '../drafts.dart';
import '../models.dart';
import '../signing.dart';
import '../widgets/chat_composer.dart';
import '../widgets/error_banner.dart';
import '../widgets/model_picker.dart';
import '../widgets/tools_switch.dart';

/// 新建对话：`scope = 'project'` 为项目 Agent（选项目），
/// `scope = 'general'` 为 Chat（不选项目、可先选工具状态，首轮即生效）。
class NewConversationPage extends StatefulWidget {
  const NewConversationPage({
    super.key,
    required this.session,
    required this.profile,
    required this.onCreated,
    required this.loading,
    this.scope = 'project',
  });
  final DesktopSession session;
  final DesktopProfile profile;
  final bool loading;
  final String scope;
  final Future<void> Function(String) onCreated;
  @override
  State<NewConversationPage> createState() => _NewConversationPageState();
}

class _NewConversationPageState extends State<NewConversationPage> {
  final _input = TextEditingController();
  final _focusNode = FocusNode();
  String? _projectId;
  bool _sending = false;
  String? _error;

  /// Chat 新建时的工具开关：默认开启（auto）。
  String _tools = 'auto';

  /// 新建时选择的模型（可留空用电脑默认）；只随首条消息提交，不改电脑全局默认。
  String? _channelId;
  String? _modelId;
  String? _modelLabel;
  String? _draftKey;
  bool _loadingDraft = false;

  final List<ComposerAttachment> _attachments = <ComposerAttachment>[];
  late final AttachmentUploader _uploader;
  int _localSeq = 0;
  String? _draftId;
  String? _pendingRequestId;
  String? _pendingSignature;

  bool get _isGeneral => widget.scope == 'general';

  @override
  void initState() {
    super.initState();
    _uploader = AttachmentUploader(widget.session, onUpdate: _onUploadUpdate);
    _syncProject();
    _input.addListener(_saveDraft);
  }

  /// 当前范围对应的草稿键：设备 + 范围 + 新建目标（Agent 带 projectId，Chat 独立）。
  String? _keyFor(String? projectId) {
    if (_isGeneral) return DraftKeys.newGeneral(widget.profile.id);
    if (projectId == null || projectId.isEmpty) return null;
    return DraftKeys.newProject(widget.profile.id, projectId);
  }

  /// 读回草稿：旧版按设备存的草稿只在「这台电脑只有一个项目」时作为 Agent 新建的兜底，
  /// 无项目（Chat/没有项目）时不去猜旧草稿的目标。
  String? _readDraft(String key) {
    final current = DraftStore.instance.read(key);
    if (current != null) return current;
    if (_isGeneral) return null;
    final projects = widget.profile.projects;
    if (projects.length != 1) return null;
    return DraftStore.instance.read(DraftKeys.legacyNew(widget.profile.id));
  }

  void _loadDraft(String? key) {
    if (key == _draftKey) return;
    _draftKey = key;
    if (key == null) return;
    _loadingDraft = true;
    final draft = _readDraft(key);
    _input.value = TextEditingValue(
      text: draft ?? '',
      selection: TextSelection.collapsed(offset: (draft ?? '').length),
    );
    _loadingDraft = false;
  }

  void _saveDraft() {
    if (_loadingDraft) return;
    final key = _draftKey;
    if (key == null) return;
    DraftStore.instance.write(key, _input.text);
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

  @override
  void didUpdateWidget(NewConversationPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncProject();
  }

  void _syncProject() {
    if (_isGeneral) {
      // Chat 不选项目、不回退到第一个项目，只绑定通用草稿键。
      _loadDraft(DraftKeys.newGeneral(widget.profile.id));
      return;
    }
    final projects = widget.profile.projects;
    if (projects.any((p) => p.id == _projectId)) {
      _loadDraft(_keyFor(_projectId));
      return;
    }
    // 项目列表变化时，不能把已有草稿自动转发给另一个项目。
    final next = projects.length == 1 && _input.text.isEmpty
        ? projects.first.id
        : null;
    if (next != _projectId) {
      _projectId = next;
      // 切换项目不得带走上传引用：清理未发送附件与草稿标识。
      _discardAttachments();
      _draftId = null;
      _pendingRequestId = null;
      _pendingSignature = null;
      _loadDraft(_keyFor(_projectId));
    } else {
      _loadDraft(_keyFor(_projectId));
    }
  }

  void _discardAttachments() {
    for (final item in _attachments) {
      if (item.isUploading) unawaited(_uploader.cancel(item));
    }
    _attachments.clear();
  }

  bool get _hasUploading => _attachments.any((item) => item.isUploading);
  bool get _hasFailed => _attachments.any((item) => item.isFailed);

  String? get _blockedReason =>
      _hasFailed ? '有附件上传失败，移除或重试后再发送' : null;

  String _ensureDraftId() {
    return _draftId ??=
        'd${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
  }

  Future<void> _pickAttachments(AttachmentSourceKind source) async {
    // 首版通用会话隐藏上传入口；不借用当前项目的上传链路。
    if (_isGeneral) return;
    final project = _projectId;
    if (project == null) return;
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
        _uploader.upload(item, projectId: project, draftId: _ensureDraftId()),
      );
    }
  }

  Future<void> _retryAttachment(ComposerAttachment item) async {
    final project = _projectId;
    if (project == null || _isGeneral) return;
    final retrying = item.copyWith(
      state: AttachmentState.uploading,
      progress: 0,
      clearError: true,
    );
    setState(() => _replaceAttachment(retrying));
    await _uploader.upload(
      retrying,
      projectId: project,
      draftId: _ensureDraftId(),
    );
  }

  void _removeAttachment(ComposerAttachment item) {
    if (item.isUploading) unawaited(_uploader.cancel(item));
    setState(() {
      _attachments.removeWhere((entry) => entry.localId == item.localId);
    });
  }

  @override
  void dispose() {
    // 离页前提交待写内容；发送成功后清空的是已提交版本。
    _input.removeListener(_saveDraft);
    unawaited(DraftStore.instance.flush());
    _input.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// 新建时可选模型：与已有会话共用同一个选择器（同名模型按渠道区分）。
  Future<void> _pickModel() async {
    if (_sending) return;
    try {
      final options = await widget.session.listModels();
      if (!mounted) return;
      final picked = await showModelPicker(
        context,
        options: options,
        channelId: _channelId,
        modelId: _modelId,
      );
      if (picked == null || !mounted) return;
      setState(() {
        _channelId = picked.channelId;
        _modelId = picked.modelId;
        _modelLabel = picked.displayLabel;
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('读取电脑模型列表失败，请稍后重试')),
        );
      }
    }
  }

  Future<void> _send() async {
    final project = _projectId;
    final content = _input.text.trim();
    if (widget.loading ||
        _sending ||
        (!_isGeneral && project == null) ||
        content.isEmpty) {
      return;
    }
    if (_hasUploading || _hasFailed) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    final attachmentIds = [
      for (final item in _attachments)
        if (item.isUploaded) item.remoteId!,
    ];
    final signature =
        '${_isGeneral ? 'general' : project}|$content|${attachmentIds.join(',')}';
    if (_pendingRequestId == null || _pendingSignature != signature) {
      // 发送超时重试沿用同一请求标识：桌面据此返回原结果，不重复建会话或触发模型。
      _pendingRequestId = newRequestId();
      _pendingSignature = signature;
    }
    try {
      final id = await widget.session.sendConversation(
        _isGeneral ? null : project,
        content,
        scope: _isGeneral ? 'general' : null,
        // 首轮即生效；已有会话不接受 tools。
        tools: _isGeneral ? _tools : null,
        channelId: _channelId,
        modelId: _modelId,
        attachmentIds: attachmentIds,
        draftId: attachmentIds.isEmpty ? null : _ensureDraftId(),
        requestId: _pendingRequestId,
      );
      _pendingRequestId = null;
      _pendingSignature = null;
      _draftId = null;
      if (!mounted) return;
      // 只清除本次提交的版本：期间继续输入的新内容与草稿保留。
      if (_input.text.trim() == content) {
        _input.clear();
        final key = _draftKey;
        if (key != null) {
          DraftStore.instance.clear(key);
          DraftStore.instance.clear(DraftKeys.legacyNew(widget.profile.id));
        }
      }
      unawaited(DraftStore.instance.flush());
      setState(() => _attachments.clear());
      FocusScope.of(context).unfocus();
      widget.onCreated(id);
    } catch (error) {
      // 提交失败保留原文与草稿，重试不新建重复会话（签名相同 → 同一 requestId）。
      if (mounted) setState(() => _error = '未确认发送，请先查看历史对话。$error');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final projects = widget.profile.projects;
    final hint = widget.loading
        ? '正在连接电脑…'
        : _isGeneral
        ? widget.profile.label
        : projects.isEmpty
        ? '电脑上还没有项目，请先在 Nioma 中创建项目。'
        : widget.profile.label;
    final canSend = !widget.loading &&
        (_isGeneral
            ? widget.session.supportsGeneralSessions
            : _projectId != null);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    Text(
                      _isGeneral ? '想聊点什么？' : '想在新项目里做什么？',
                      style: theme.textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      hint,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (_error != null) ErrorBanner(message: _error!),
                  ],
                ),
              ),
            ),
          ),
          if (!_isGeneral && projects.isNotEmpty)
            Row(
              children: [
                const Icon(Icons.folder_outlined, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: projects.length == 1 && _projectId != null
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            projects.first.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        )
                      : DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: _projectId,
                            isExpanded: true,
                            hint: const Text('选择项目'),
                            items: [
                              for (final p in projects)
                                DropdownMenuItem(
                                  value: p.id,
                                  child: Text(
                                    p.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: _sending
                                ? null
                                : (id) {
                                    if (id == _projectId) return;
                                    setState(() {
                                      _projectId = id;
                                      _discardAttachments();
                                      _draftId = null;
                                      _pendingRequestId = null;
                                      _pendingSignature = null;
                                      _loadDraft(_keyFor(id));
                                    });
                                  },
                          ),
                        ),
                ),
              ],
            ),
          // 模型选择（Agent 与 Chat 共用）：新建时随首条消息提交。
          if (widget.session.supportsModelSelect)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton.icon(
                      onPressed: _sending ? null : _pickModel,
                      icon: const Icon(Icons.memory, size: 18),
                      label: Text(
                        _modelLabel == null ? '模型：电脑默认' : '模型：$_modelLabel',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          // Chat 新建：未发送前可选工具状态，首轮即生效。
          if (_isGeneral && widget.session.supportsSetTools)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  ToolsSwitch(
                    value: _tools == 'auto',
                    compact: true,
                    onChanged: _sending
                        ? null
                        : (enabled) =>
                              setState(() => _tools = enabled ? 'auto' : 'off'),
                    lockedReason: _sending ? '发送中' : null,
                  ),
                ],
              ),
            ),
          ChatComposer(
            controller: _input,
            focusNode: _focusNode,
            busy: _sending || _hasUploading,
            onSend: canSend ? _send : null,
            // 首版通用会话隐藏上传入口（需借用当前项目上传，单独排期）。
            attachmentsEnabled: !_isGeneral && widget.session.supportsAttachments,
            attachments: _attachments,
            onAttach: _pickAttachments,
            onRemoveAttachment: _removeAttachment,
            onRetryAttachment: _retryAttachment,
            blockedReason: _blockedReason,
          ),
        ],
      ),
    );
  }
}
