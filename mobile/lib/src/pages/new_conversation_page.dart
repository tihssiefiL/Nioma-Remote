import 'package:flutter/material.dart';

import '../desktop_session.dart';
import '../models.dart';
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
  String? _projectId;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _syncProject();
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
    _projectId = projects.length == 1 && _input.text.isEmpty
        ? projects.first.id
        : null;
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final project = _projectId;
    final content = _input.text.trim();
    if (widget.loading || _sending || project == null || content.isEmpty) {
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final id = await widget.session.sendConversation(project, content);
      if (!mounted) return;
      _input.clear();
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
                                : (id) => setState(() => _projectId = id),
                          ),
                        ),
                ),
              ],
            ),
          ChatComposer(
            controller: _input,
            busy: _sending,
            onSend: !widget.loading && _projectId != null ? _send : null,
          ),
        ],
      ),
    );
  }
}
