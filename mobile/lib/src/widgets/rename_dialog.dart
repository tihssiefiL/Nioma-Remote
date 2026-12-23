import 'package:flutter/material.dart';

import '../api_client.dart';

/// 把改名失败转成用户能读懂的一句话。
String renameErrorMessage(Object error) {
  if (error is RemoteApiException) {
    if (error.code == 'REMOTE_METHOD_UNKNOWN') {
      return '电脑端版本不支持修改名称，请更新电脑端后再试';
    }
    return '修改名称失败：${error.message}';
  }
  return '修改名称失败：$error';
}

/// 单字段改名对话框：会话与项目共用。
///
/// 保存按钮在名称为空或没改动时不可点，避免一次无意义的往返；保存的是压掉
/// 多余空白、去掉首尾空格的名字（与桌面端存储同一口径）。取消返回 null。
Future<String?> showRenameDialog(
  BuildContext context, {
  required String title,
  required String label,
  required String initialValue,
  int maxLength = 60,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => RenameDialog(
      title: title,
      label: label,
      initialValue: initialValue,
      maxLength: maxLength,
    ),
  );
}

class RenameDialog extends StatefulWidget {
  const RenameDialog({
    super.key,
    required this.title,
    required this.label,
    required this.initialValue,
    this.maxLength = 60,
  });

  final String title;
  final String label;
  final String initialValue;
  final int maxLength;

  @override
  State<RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<RenameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static String _normalize(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ');

  String get _next => _normalize(_controller.text);

  bool get _valid =>
      _next.isNotEmpty && _next != _normalize(widget.initialValue);

  void _submit() {
    if (!_valid) return;
    Navigator.of(context).pop(_next);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: widget.maxLength,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: widget.label,
          border: const OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _valid ? _submit : null,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
