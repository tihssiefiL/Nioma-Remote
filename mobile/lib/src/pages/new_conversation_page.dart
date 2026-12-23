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

class NewConversationPage extends StatefulWidget {
  const NewConversationPage({
    super.key,
    required this.session,
    required this.profile,
    required this.onCreated,
    required this.loading,
  });
  final DesktopSession session;
  final DesktopProfile profile;
  final bool loading;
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

  final List<ComposerAttachment> _attachments = <ComposerAttachment>[];
  late final AttachmentUploader _uploader;
  int _localSeq = 0;
  String? _draftId;
  String? _pendingRequestId;
  String? _pendingSignature;

  String get _draftKey => 'new:${widget.profile.id}';

  @override
  void initState() {
    super.initState();
    _uploader = AttachmentUploader(widget.session, onUpdate: _onUploadUpdate);
    final draft = DraftStore.instance.read(_draftKey);
    if (draft != null && draft.isNotEmpty) _input.text = draft;
    _input.addListener(_saveDraft);
    _syncProject();
  }

  void _saveDraft() {
    DraftStore.instance.write(_draftKey, _input.text);
  }

  void _onUploadUpdate(ComposerAttachment item) {
    if (!mounted) return;
    setState(() => _replaceAttachment(item));
  }

  void _replaceAttachment(ComposerAttachment item) {
    final index = _attachments.indexWhere((entry) => entry.localId == item.localId);
    if (index >= 0) _attachments[index] = item;
  }

  @override
  void didUpdateWidget(NewConversationPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncProject();
  }

  void _syncProject() {
    final projects = widget.profile.projects;
    if (projects.any((p) => p.id == _projectId)) return;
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
        _uploader.upload(
          item,
          projectId: project,
          draftId: _ensureDraftId(),
        ),
      );
    }
  }

  Future<void> _retryAttachment(ComposerAttachment item) async {
    final project = _projectId;
    if (project == null) return;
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
    _input.removeListener(_saveDraft);
    _input.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final project = _projectId;
    final content = _input.text.trim();
    if (widget.loading || _sending || project == null || content.isEmpty) {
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
    final signature = '$project|$content|${attachmentIds.join(',')}';
    if (_pendingRequestId == null || _pendingSignature != signature) {
      // 发送超时重试沿用同一请求标识：桌面据此返回原结果，不重复建会话或触发模型。
      _pendingRequestId = newRequestId();
      _pendingSignature = signature;
    }
    try {
      final id = await widget.session.sendConversation(
        project,
        content,
        attachmentIds: attachmentIds,
        draftId: attachmentIds.isEmpty ? null : _ensureDraftId(),
        requestId: _pendingRequestId,
      );
      _pendingRequestId = null;
      _pendingSignature = null;
      _draftId = null;
      if (!mounted) return;
      _input.clear();
      DraftStore.instance.clear(_draftKey);
      setState(() => _attachments.clear());
      FocusScope.of(context).unfocus();
      widget.onCreated(id);
    } catch (error) {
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
        : projects.isEmpty
        ? '电脑上还没有项目，请先在 Nioma 中创建项目。'
        : widget.profile.label;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    Text('想聊点什么？', style: theme.textTheme.headlineSmall),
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
          if (projects.isNotEmpty)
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
                                    });
                                  },
                          ),
                        ),
                ),
              ],
            ),
          ChatComposer(
            controller: _input,
            focusNode: _focusNode,
            busy: _sending || _hasUploading,
            onSend: !widget.loading && _projectId != null ? _send : null,
            attachmentsEnabled: widget.session.supportsAttachments,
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
