import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api_client.dart';
import '../desktop_session.dart';
import '../models.dart';
import '../signing.dart';
import '../widgets/error_banner.dart';
import '../widgets/status_chip.dart';
import '../format.dart';

class _PendingSubmission {
  final String requestId;
  final String projectId;
  final String title;
  final String description;
  final List<String> acceptance;
  final String mode;
  final int expiresAt;

  const _PendingSubmission({
    required this.requestId,
    required this.projectId,
    required this.title,
    required this.description,
    required this.acceptance,
    required this.mode,
    required this.expiresAt,
  });

  bool sameContent({
    required String projectId,
    required String title,
    required String description,
    required List<String> acceptance,
    required String mode,
  }) =>
      this.projectId == projectId &&
      this.title == title &&
      this.description == description &&
      this.mode == mode &&
      listEquals(this.acceptance, acceptance);
}

/// 新建只读任务：
/// - 桌面只接受只读提交（服务端强制 mode=readonly）；
/// - 只有收到桌面返回的 taskId 才显示「已接单」；
/// - 同一内容重试复用同一 requestId 与有效期，桌面幂等去重不会重复创建任务。
class SubmitTaskPage extends StatefulWidget {
  const SubmitTaskPage({super.key, required this.session, required this.profile});

  final DesktopSession session;
  final DesktopProfile profile;

  @override
  State<SubmitTaskPage> createState() => _SubmitTaskPageState();
}

class _SubmitTaskPageState extends State<SubmitTaskPage> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _criteriaController = TextEditingController();

  String? _projectId;
  String _mode = 'readonly';
  _PendingSubmission? _pending;
  bool _submitting = false;
  String? _error;
  WorkerTask? _created;

  @override
  void initState() {
    super.initState();
    final projects = widget.profile.projects;
    if (projects.length == 1) _projectId = projects.first.id;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _criteriaController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final projectId = _projectId;
    final title = _titleController.text.trim();
    final description = _descriptionController.text.trim();
    if (projectId == null || projectId.isEmpty) {
      setState(() => _error = '请选择项目。');
      return;
    }
    if (title.isEmpty) {
      setState(() => _error = '请填写任务标题。');
      return;
    }
    if (description.isEmpty) {
      setState(() => _error = '请填写任务说明。');
      return;
    }
    final acceptance = _criteriaController.text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    final mode = _mode;

    var pending = _pending;
    final reuse = pending != null &&
        pending.sameContent(
          projectId: projectId,
          title: title,
          description: description,
          acceptance: acceptance,
          mode: mode,
        );
    if (!reuse) {
      pending = _PendingSubmission(
        requestId: newRequestId('sub'),
        projectId: projectId,
        title: title,
        description: description,
        acceptance: acceptance,
        mode: mode,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 60 * 1000,
      );
      _pending = pending;
    }
    final request = pending;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final task = await widget.session.submitTask(
        requestId: request.requestId,
        projectId: request.projectId,
        title: request.title,
        description: request.description,
        acceptanceCriteria: request.acceptance,
        mode: request.mode,
        expiresAt: request.expiresAt,
      );
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _created = task;
      });
    } on RemoteApiException catch (error) {
      if (!mounted) return;
      if (error.code == 'REMOTE_REQUEST_EXPIRED') {
        _pending = null;
        setState(() {
          _submitting = false;
          _error = '提交请求已过期，请重新提交（会生成新的请求标识，确保不会重复创建任务）。';
        });
      } else {
        setState(() {
          _submitting = false;
          _error = '提交失败（未接单）：${error.message}';
        });
      }
    } on RemoteTransportException catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '提交失败（未接单）：${error.message}。网络恢复后可点「重试提交」，同一请求不会重复创建任务。';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '提交失败（未接单）：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('新建任务')),
      body: _created != null ? _buildSuccess(context, _created!) : _buildForm(context),
    );
  }

  Widget _buildSuccess(BuildContext context, WorkerTask task) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final green = theme.brightness == Brightness.dark
        ? const Color(0xFF7BD88F)
        : const Color(0xFF2E7D32);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 40, 20, 24),
      children: [
        Icon(Icons.check_circle, size: 68, color: green),
        const SizedBox(height: 12),
        Text(
          '已接单',
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Text(
          '桌面已创建任务并返回任务号',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    StatusChip(label: task.statusLabel, color: taskStatusColor(context, task.status)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        task.input.title,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text('任务号', style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline)),
                const SizedBox(height: 2),
                SelectableText(
                  task.id,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                ),
                const SizedBox(height: 8),
                Text(
                  '桌面分配任务号后才算接单。可在任务列表与任务详情查看进度、结果与待审批项；只能取消自己提交的任务。',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).pop(task),
          icon: const Icon(Icons.visibility_outlined),
          label: const Text('查看任务'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('返回任务列表'),
        ),
      ],
    );
  }

  Widget _buildForm(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final projects = widget.profile.projects;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        if (_error != null) ErrorBanner(message: _error!),
        InfoBanner(
          message: _mode == 'write'
              ? '写任务：桌面按 Worker 审批策略执行——普通命令自动放行；高危命令与授权目录外写入会停在待审批，需要在手机「待审批」处理或由桌面确认。需要设备有「提交写任务」权限。桌面返回任务号后才显示「已接单」。'
              : '只读任务：桌面按只读方式运行，不会修改项目文件，也不加载写入/命令类工具；任务先进入桌面队列，桌面返回任务号后才显示「已接单」。',
          icon: _mode == 'write' ? Icons.edit_outlined : Icons.lock_outline,
        ),
        Text('任务类型', style: theme.textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            ChoiceChip(
              label: const Text('只读任务'),
              selected: _mode == 'readonly',
              onSelected: (_) => setState(() => _mode = 'readonly'),
            ),
            ChoiceChip(
              label: const Text('写任务（可修改项目文件）'),
              selected: _mode == 'write',
              onSelected: (_) => setState(() => _mode = 'write'),
            ),
          ],
        ),
        if (_mode == 'write')
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '写任务需要桌面为该设备开启「提交写任务」权限；高危操作仍需在待审批中批准。',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error, height: 1.4),
            ),
          ),
        const SizedBox(height: 14),
        Text('项目', style: theme.textTheme.titleSmall),
        const SizedBox(height: 6),
        if (projects.isEmpty)
          const InfoBanner(
            message: '还没有可访问的项目：请在电脑 Nioma「设置 → 远程连接」里为这台设备勾选授权项目。',
            icon: Icons.folder_off_outlined,
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final project in projects)
                ChoiceChip(
                  label: Text(project.name),
                  selected: _projectId == project.id,
                  onSelected: (_) => setState(() => _projectId = project.id),
                ),
            ],
          ),
        const SizedBox(height: 14),
        TextField(
          controller: _titleController,
          maxLength: 120,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(labelText: '任务标题', hintText: '例如：检查项目测试状态'),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _descriptionController,
          minLines: 4,
          maxLines: 8,
          decoration: const InputDecoration(
            labelText: '任务说明',
            hintText: '说明要检查什么、要回答的问题或需要的交付内容',
            alignLabelWithHint: true,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _criteriaController,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(
            labelText: '验收标准（可选，每行一条）',
            hintText: '例如：\n列出未通过的测试\n说明失败原因',
            alignLabelWithHint: true,
          ),
        ),
        const SizedBox(height: 12),
        if (_pending != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              '请求标识：${_pending!.requestId}；重试同一请求不会重复创建任务。',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline, height: 1.35),
            ),
          ),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.send_outlined),
          label: Text(
            _submitting
                ? '提交中…（尚未接单）'
                : (_pending != null && _error != null
                    ? '重试提交'
                    : (_mode == 'write' ? '提交写任务' : '提交只读任务')),
          ),
        ),
        if (_submitting) ...[
          const SizedBox(height: 10),
          const LinearProgressIndicator(),
          const SizedBox(height: 6),
          Text(
            '提交中：在桌面返回任务号之前不会显示已接单。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          '任务的状态、结果与审批以桌面为准；离线时会明确显示提交失败（未接单），不会假装已排队。',
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline, height: 1.4),
        ),
      ],
    );
  }
}
