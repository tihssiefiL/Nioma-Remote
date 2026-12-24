import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../desktop_session.dart';
import '../models.dart';

class AttachmentPage extends StatefulWidget {
  const AttachmentPage({
    super.key,
    required this.item,
    required this.session,
    required this.sessionId,
    required this.turnId,
    required this.index,
    this.includeGeneral = false,
  });
  final DesktopSession session;
  final String sessionId, turnId;
  final int index;
  final RemoteAttachmentInfo item;

  /// 通用会话（Chat）的历史附件读取需要显式允许。
  final bool includeGeneral;
  @override
  State<AttachmentPage> createState() => _AttachmentPageState();
}

class _AttachmentPageState extends State<AttachmentPage> {
  Uint8List? _bytes;
  String? _error, _text;
  double _progress = 0;
  bool _busy = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final item = widget.item;
    try {
      final bytes = await widget.session.readAttachment(
        widget.sessionId,
        widget.turnId,
        widget.index,
        item,
        cancelled: () => !mounted,
        progress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        includeGeneral: widget.includeGeneral,
      );
      if (!mounted) return;
      if (!item.isImage &&
          (item.mimeType.startsWith('text/') ||
              RegExp(
                r'\.(txt|md|csv|json|log|xml|yaml|yml|dart|ts|py|js|sql|html|css)$',
                caseSensitive: false,
              ).hasMatch(item.name))) {
        _text = utf8.decode(bytes.take(65536).toList(), allowMalformed: true);
      }
      setState(() => _bytes = bytes);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _export({bool open = false}) async {
    if (_busy || _bytes == null) return;
    setState(() => _busy = true);
    try {
      final item = widget.item;
      final clean = item.name.replaceAll(RegExp(r'[/\\\x00-\x1F]'), '_').trim();
      final name = clean.isEmpty || clean == '.' || clean == '..'
          ? 'attachment'
          : clean;
      if (open) {
        final dir = Directory(
          '${(await getTemporaryDirectory()).path}/nioma-preview',
        );
        await dir.create(recursive: true);
        // 外部查看器可能延迟读取，仅清理超过一天的预览副本。
        final cutoff = DateTime.now().subtract(const Duration(days: 1));
        await for (final entry in dir.list(followLinks: false)) {
          if (entry is Directory &&
              entry.path.startsWith('${dir.path}/view-') &&
              (await entry.stat()).modified.isBefore(cutoff)) {
            try {
              await entry.delete(recursive: true);
            } on FileSystemException {
              /* 使用中的文件稍后回收 */
            }
          }
        }
        final folder = await dir.createTemp('view-');
        final file = await File('${folder.path}/$name').writeAsBytes(_bytes!);
        if (!mounted) return;
        await const MethodChannel('com.nioma.remote/device').invokeMethod<void>(
          'openAttachment',
          {'path': file.path, 'mime': item.mimeType},
        );
      } else {
        await FilePicker.platform.saveFile(fileName: name, bytes: _bytes!);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(open ? '无法打开，请保存后使用其他应用查看' : '保存失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    final item = widget.item;
    final fallback = Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.insert_drive_file_outlined, size: 48),
          const SizedBox(height: 16),
          Text(Platform.isAndroid ? '请使用其他应用打开此文件' : '请保存文件后查看'),
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(item.name, overflow: TextOverflow.ellipsis),
        actions: [
          if (bytes != null)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text(_progress == 0 ? '本地缓存' : '来自电脑'),
            ),
        ],
      ),
      body: SafeArea(
        child: bytes == null
            ? Center(
                child: _error == null
                    ? CircularProgressIndicator(
                        value: _progress == 0 ? null : _progress,
                      )
                    : Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!),
                            TextButton(
                              onPressed: () {
                                setState(() {
                                  _error = null;
                                  _progress = 0;
                                });
                                _load();
                              },
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
              )
            : Column(
                children: [
                  Expanded(
                    child: item.isImage
                        ? InteractiveViewer(
                            maxScale: 6,
                            child: Center(
                              child: Image(
                                image: ResizeImage(
                                  MemoryImage(bytes),
                                  width: 2048,
                                  height: 4096,
                                  policy: ResizeImagePolicy.fit,
                                ),
                                fit: BoxFit.contain,

                                errorBuilder: (_, _, _) => fallback,
                              ),
                            ),
                          )
                        : _text != null
                        ? SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: SelectableText(_text!),
                          )
                        : fallback,
                  ),
                  if (_text != null && bytes.length > 65536)
                    const Text('仅预览前 64 KB，保存可查看完整内容'),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Wrap(
                      spacing: 12,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _busy ? null : () => _export(),
                          icon: const Icon(Icons.download),
                          label: const Text('保存文件'),
                        ),
                        if (Platform.isAndroid)
                          FilledButton.icon(
                            onPressed: _busy ? null : () => _export(open: true),
                            icon: const Icon(Icons.open_in_new),
                            label: const Text('其他应用打开'),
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
