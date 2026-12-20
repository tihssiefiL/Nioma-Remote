/// 手机端诊断日志：只记录请求方法/主机/路径/结果/错误码/耗时，
/// 不记录私钥、证书内容、签名、任务正文、审批命令或配对码。
class DebugLogEntry {
  final int at;
  final String host;
  final String path;
  final String? method;
  final bool ok;
  final int? httpStatus;
  final String? code;
  final String? message;
  final int durationMs;

  const DebugLogEntry({
    required this.at,
    required this.host,
    required this.path,
    this.method,
    required this.ok,
    this.httpStatus,
    this.code,
    this.message,
    required this.durationMs,
  });

  String get target => method ?? path;

  String toLine() {
    final time = DateTime.fromMillisecondsSinceEpoch(at);
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp = '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
    final messagePart = message == null || message!.isEmpty ? '' : ' · ${message!}';
    final codePart = code == null || code!.isEmpty ? '' : ' [$code]';
    final statusPart = ok && httpStatus != null && httpStatus != 200 ? ' HTTP $httpStatus' : '';
    return '$stamp ${ok ? 'OK ' : 'ERR'} $target @ $host ${durationMs}ms$statusPart$codePart$messagePart';
  }
}

/// 进程内环形日志（新的在前，最多 120 条），只用于「调试诊断」页展示与复制。
class DebugLog {
  DebugLog._();

  static final DebugLog instance = DebugLog._();
  static const int maxEntries = 120;

  final List<DebugLogEntry> _entries = <DebugLogEntry>[];

  List<DebugLogEntry> get entries => List<DebugLogEntry>.unmodifiable(_entries);

  void add(DebugLogEntry entry) {
    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
  }

  void clear() {
    _entries.clear();
  }
}
