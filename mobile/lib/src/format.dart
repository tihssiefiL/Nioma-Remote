import 'package:flutter/material.dart';

String _two(int value) => value.toString().padLeft(2, '0');

String formatDateTime(int milliseconds) {
  if (milliseconds <= 0) return '-';
  final time = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  return '${_two(time.month)}-${_two(time.day)} ${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}';
}

String formatClock(int milliseconds) {
  if (milliseconds <= 0) return '-';
  final time = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  return '${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}';
}

/// 消息时间标注：完整的本地「年-月-日 时:分」，与桌面端同一种写法。
String formatMessageTime(int milliseconds) {
  if (milliseconds <= 0) return '-';
  final time = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  return '${time.year}-${_two(time.month)}-${_two(time.day)} ${_two(time.hour)}:${_two(time.minute)}';
}

String formatDuration(int seconds) {
  if (seconds <= 0) return '0 秒';
  final minutes = seconds ~/ 60;
  final rest = seconds % 60;
  if (minutes == 0) return '$rest 秒';
  return '$minutes 分 $rest 秒';
}

Color taskStatusColor(BuildContext context, String status) {
  final scheme = Theme.of(context).colorScheme;
  final dark = Theme.of(context).brightness == Brightness.dark;
  switch (status) {
    case 'completed':
      return dark ? const Color(0xFF7BD88F) : const Color(0xFF2E7D32);
    case 'failed':
    case 'timeout':
      return scheme.error;
    case 'waiting_approval':
      return dark ? const Color(0xFFFFB74D) : const Color(0xFFB45309);
    case 'running':
      return scheme.primary;
    case 'queued':
      return dark ? const Color(0xFF90CAF9) : const Color(0xFF1565C0);
    case 'cancelled':
    case 'interrupted':
      return scheme.outline;
    default:
      return scheme.primary;
  }
}

Color approvalRiskColor(BuildContext context, String risk) {
  final scheme = Theme.of(context).colorScheme;
  final dark = Theme.of(context).brightness == Brightness.dark;
  switch (risk) {
    case 'normal':
      return dark ? const Color(0xFF90CAF9) : const Color(0xFF1565C0);
    case 'high':
      return scheme.error;
    case 'out_of_scope':
      return dark ? const Color(0xFFD0BCFF) : const Color(0xFF6A3AB2);
    case 'denied':
      return dark ? const Color(0xFFEF9A9A) : const Color(0xFFB71C1C);
    default:
      return scheme.primary;
  }
}
