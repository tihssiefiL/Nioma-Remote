import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// 打开 Markdown 里的链接：只交给系统打开 http / https / mailto，
/// 其余协议（相对路径、锚点、file:、自定义 scheme）不做静默尝试，直接提示。
Future<void> openMarkdownLink(BuildContext context, String? href) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void notify(String message) {
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  final raw = href?.trim() ?? '';
  final uri = raw.isEmpty ? null : Uri.tryParse(raw);
  if (uri == null) {
    notify('无法打开链接');
    return;
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https' && scheme != 'mailto') {
    notify('暂不支持打开该链接：$raw');
    return;
  }
  try {
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened) {
      notify('无法打开链接');
    }
  } catch (_) {
    notify('无法打开链接');
  }
}
