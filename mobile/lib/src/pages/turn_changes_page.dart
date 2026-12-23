import 'package:flutter/material.dart';

import '../api_client.dart';
import '../desktop_session.dart';
import '../models.dart';
import '../widgets/error_banner.dart';

/// 某一轮的改动列表 + 真实自动验收记录。
///
/// 入口：对话页每轮回复下的「文件数 / 增删行数」。首版只读：不提供暂存、回滚、提交。
class TurnChangesPage extends StatefulWidget {
  const TurnChangesPage({
    super.key,
    required this.session,
    required this.sessionId,
    required this.turnId,
  });

  final DesktopSession session;
  final String sessionId;
  final String turnId;

  @override
  State<TurnChangesPage> createState() => _TurnChangesPageState();
}

class _TurnChangesPageState extends State<TurnChangesPage> {
  TurnChanges? _data;
  final List<RemoteTurnChangeItem> _items = <RemoteTurnChangeItem>[];
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  String? _nextCursor;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    if (!widget.session.supportsTurnChanges) {
      setState(() {
        _loading = false;
        _error = '电脑端版本不支持查看改动，请升级电脑端后再试。';
      });
      return;
    }
    try {
      final result = await widget.session.turnChanges(
        sessionId: widget.sessionId,
        turnId: widget.turnId,
      );
      if (!mounted) return;
      setState(() {
        _data = result;
        _items
          ..clear()
          ..addAll(result.items);
        _nextCursor = result.nextCursor;
        _loading = false;
      });
    } on RemoteApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.code == 'REMOTE_CHANGE_NOT_FOUND'
            ? '这一轮的改动记录已过期或已被清理。'
            : e.message;
      });
    } on RemoteTransportException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _loadMore() async {
    final cursor = _nextCursor;
    if (cursor == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final result = await widget.session.turnChanges(
        sessionId: widget.sessionId,
        turnId: widget.turnId,
        cursor: cursor,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _nextCursor = result.nextCursor;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = _data;
    return Scaffold(
      appBar: AppBar(
        title: const Text('本轮改动'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? ErrorBanner(message: _error!, onRetry: _load)
            : ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
                children: [
                  if (data != null) _verificationCard(context, data),
                  const SizedBox(height: 8),
                  if (_items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 32, 8, 8),
                      child: Text(
                        data?.status == 'running'
                            ? '这一轮仍在运行，暂无改动记录。'
                            : '本轮没有记录到文件改动。',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  else ...[
                    if (data != null && !data.diffRecorded)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          '本轮未保存差异：旧记录只有文件列表，无法查看具体修改内容。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '仅统计本轮文件写入工具记录的改动；命令产生的改动可能未包含。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ),
                    for (var i = 0; i < _items.length; i++)
                      _changeTile(context, i),
                    if (_nextCursor != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Center(
                          child: TextButton(
                            onPressed: _loadingMore ? null : _loadMore,
                            child: Text(
                              _loadingMore ? '正在加载…' : '加载更多文件',
                            ),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _verificationCard(BuildContext context, TurnChanges data) {
    final theme = Theme.of(context);
    final status = data.verificationStatus;
    final (label, color) = switch (status) {
      'passed' => ('通过', const Color(0xFF2E7D32)),
      'failed' => ('失败', theme.colorScheme.error),
      'running' => ('执行中', theme.colorScheme.primary),
      _ => ('未执行', theme.colorScheme.outline),
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.fact_check_outlined, size: 18),
                const SizedBox(width: 8),
                Text('自动验收', style: theme.textTheme.titleSmall),
                const Spacer(),
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(color: color),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (status == 'not_run')
              Text(
                '本轮没有自动验收记录（未执行）。回复完成不代表验收通过。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (final item in data.verification)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            switch (item.status) {
                              'passed' => Icons.check_circle_outline,
                              'failed' => Icons.error_outline,
                              _ => Icons.timelapse,
                            },
                            size: 16,
                            color: item.status == 'failed'
                                ? theme.colorScheme.error
                                : null,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              item.command,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontFamily: 'monospace',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            item.statusLabel,
                            style: theme.textTheme.labelSmall,
                          ),
                        ],
                      ),
                      if (item.detail != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 22, top: 2),
                          child: Text(
                            item.detail!,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Widget _changeTile(BuildContext context, int index) {
    final theme = Theme.of(context);
    final item = _items[index];
    final stats = <String>[
      if (item.added != null) '+${item.added}',
      if (item.removed != null) '-${item.removed}',
    ].join(' ');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(
        item.operation == 'added'
            ? Icons.note_add_outlined
            : item.operation == 'deleted'
            ? Icons.delete_outline
            : Icons.edit_outlined,
        size: 20,
      ),
      title: Text(item.path, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          item.operationLabel,
          if (stats.isNotEmpty) stats,
          if (item.reverted) '已回退',
          if (!item.hasDiff) '本轮未保存差异',
          if (item.diffTruncated) '差异已截断',
        ].join(' · '),
        style: theme.textTheme.labelSmall,
      ),
      trailing: IconButton(
        tooltip: '继续修改这个文件',
        icon: const Icon(Icons.edit_note_outlined),
        onPressed: () => Navigator.of(
          context,
        ).pop('继续修改 ${item.path}（轮次 ${shortTurnId(widget.turnId)}）'),
      ),
      onTap: () async {
        final reference = await Navigator.of(context).push<String>(
          MaterialPageRoute(
            builder: (_) => ChangeDiffPage(
              session: widget.session,
              sessionId: widget.sessionId,
              turnId: widget.turnId,
              items: _items,
              initialIndex: index,
            ),
          ),
        );
        if (reference != null && context.mounted) {
          Navigator.of(context).pop(reference);
        }
      },
    );
  }
}

/// 单栏统一 Diff：行号、加减符号、横向滚动、分段加载、文件切换。
class ChangeDiffPage extends StatefulWidget {
  const ChangeDiffPage({
    super.key,
    required this.session,
    required this.sessionId,
    required this.turnId,
    required this.items,
    required this.initialIndex,
  });

  final DesktopSession session;
  final String sessionId;
  final String turnId;
  final List<RemoteTurnChangeItem> items;
  final int initialIndex;

  @override
  State<ChangeDiffPage> createState() => _ChangeDiffPageState();
}

const _binaryExtensions = {
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'bmp',
  'ico',
  'pdf',
  'zip',
  'gz',
  'tar',
  '7z',
  'rar',
  'exe',
  'dll',
  'so',
  'dylib',
  'bin',
  'class',
  'jar',
  'wasm',
  'mp3',
  'mp4',
  'mov',
  'wav',
  'avi',
  'db',
  'sqlite',
  'ttf',
  'woff',
  'woff2',
};

/// 轮次标识在输入框里只展示短前缀，避免把完整 UUID 当作提示词。
String shortTurnId(String id) => id.length <= 8 ? id : id.substring(0, 8);

bool _looksBinary(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0 || dot == path.length - 1) return false;
  return _binaryExtensions.contains(path.substring(dot + 1).toLowerCase());
}

class DiffLine {
  final int? oldLine;
  final int? newLine;
  final String sign;
  final String text;
  const DiffLine(this.oldLine, this.newLine, this.sign, this.text);
}

/// 把统一 Diff 解析成带行号的展示行。
List<DiffLine> parseUnifiedDiff(String diff) {
  final lines = <DiffLine>[];
  var oldLine = 0;
  var newLine = 0;
  final header = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');
  for (final raw in diff.split('\n')) {
    if (raw.startsWith('--- ') ||
        raw.startsWith('+++ ') ||
        raw.startsWith('diff ') ||
        raw.startsWith('Index: ') ||
        raw.startsWith('====')) {
      continue;
    }
    final match = header.firstMatch(raw);
    if (match != null) {
      oldLine = int.parse(match.group(1)!);
      newLine = int.parse(match.group(2)!);
      lines.add(DiffLine(null, null, '@', raw));
      continue;
    }
    if (raw.startsWith('+')) {
      lines.add(DiffLine(null, newLine++, '+', raw.substring(1)));
    } else if (raw.startsWith('-')) {
      lines.add(DiffLine(oldLine++, null, '-', raw.substring(1)));
    } else if (raw.startsWith(' ')) {
      lines.add(DiffLine(oldLine++, newLine++, ' ', raw.substring(1)));
    } else if (raw.isNotEmpty) {
      lines.add(DiffLine(oldLine++, newLine++, ' ', raw));
    }
  }
  return lines;
}

class _ChangeDiffPageState extends State<ChangeDiffPage> {
  late int _index;
  String _diff = '';
  String? _nextCursor;
  String? _truncated;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int? _selectedLine;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _load();
  }

  RemoteTurnChangeItem get _item => widget.items[_index];

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _diff = '';
      _nextCursor = null;
      _truncated = null;
      _selectedLine = null;
    });
    if (_looksBinary(_item.path)) {
      setState(() {
        _loading = false;
        _truncated = 'binary';
      });
      return;
    }
    if (!_item.hasDiff) {
      setState(() {
        _loading = false;
        _truncated = 'record-missing';
      });
      return;
    }
    try {
      final segment = await widget.session.changeDiff(
        sessionId: widget.sessionId,
        turnId: widget.turnId,
        changeId: _item.id,
      );
      if (!mounted) return;
      setState(() {
        _diff = segment.diff;
        _nextCursor = segment.nextCursor;
        _truncated = segment.truncated;
        _loading = false;
      });
    } on RemoteApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.code == 'REMOTE_CHANGE_NOT_FOUND'
            ? '这条改动记录已过期或已被清理。'
            : e.message;
      });
    } on RemoteTransportException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _loadMore() async {
    final cursor = _nextCursor;
    if (cursor == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final segment = await widget.session.changeDiff(
        sessionId: widget.sessionId,
        turnId: widget.turnId,
        changeId: _item.id,
        cursor: cursor,
      );
      if (!mounted) return;
      setState(() {
        _diff = _diff.isEmpty ? segment.diff : '$_diff\n${segment.diff}';
        _nextCursor = segment.nextCursor;
        if (segment.truncated != null) _truncated = segment.truncated;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _switchFile(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= widget.items.length) return;
    setState(() => _index = next);
    _load();
  }

  void _continueModify() {
    final line = _selectedLine;
    final reference =
        '继续修改 ${_item.path}（轮次 ${shortTurnId(widget.turnId)}${line == null ? '' : '，第 $line 行'}）';
    Navigator.of(context).pop(reference);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lines = parseUnifiedDiff(_diff);
    return Scaffold(
      appBar: AppBar(
        title: Text(_item.path, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '上一个文件',
            onPressed: _index > 0 ? () => _switchFile(-1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          IconButton(
            tooltip: '下一个文件',
            onPressed: _index < widget.items.length - 1
                ? () => _switchFile(1)
                : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _continueModify,
        icon: const Icon(Icons.edit_note_outlined),
        label: const Text('继续修改'),
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? ErrorBanner(message: _error!, onRetry: _load)
            : _truncated == 'binary'
            ? _notice(theme, '二进制文件不支持差异预览。')
            : _truncated == 'record-missing'
            ? _notice(theme, '本轮未保存该文件的差异（旧记录只有文件列表）。')
            : _diffView(context, lines, theme),
      ),
    );
  }

  Widget _notice(ThemeData theme, String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );

  Widget _diffView(BuildContext context, List<DiffLine> lines, ThemeData theme) {
    return Column(
      children: [
        if (_truncated == 'desktop-cap')
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Text(
              '桌面保存的差异超过上限，已截断显示。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        Expanded(
          child: Scrollbar(
            child: SingleChildScrollView(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: MediaQuery.sizeOf(context).width,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final line in lines) _diffRow(line, theme),
                      if (_nextCursor != null)
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: TextButton(
                            onPressed: _loadingMore ? null : _loadMore,
                            child: Text(
                              _loadingMore ? '正在加载…' : '加载更多差异',
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _diffRow(DiffLine line, ThemeData theme) {
    final isHunk = line.sign == '@';
    final isAdd = line.sign == '+';
    final isRemove = line.sign == '-';
    final color = isAdd
        ? const Color(0xFF2E7D32)
        : isRemove
        ? theme.colorScheme.error
        : theme.colorScheme.onSurface;
    final background = isAdd
        ? const Color(0x1A2E7D32)
        : isRemove
        ? const Color(0x1AB3261E)
        : Colors.transparent;
    final lineNumber = line.newLine ?? line.oldLine;
    final selected = lineNumber != null && _selectedLine == lineNumber;
    final row = Container(
      color: selected ? theme.colorScheme.primary.withValues(alpha: 0.12) : background,
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 44,
            child: Text(
              line.oldLine?.toString() ?? '',
              textAlign: TextAlign.right,
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: 'monospace',
                color: theme.colorScheme.outline,
              ),
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              line.newLine?.toString() ?? '',
              textAlign: TextAlign.right,
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: 'monospace',
                color: theme.colorScheme.outline,
              ),
            ),
          ),
          SizedBox(
            width: 18,
            child: Text(
              isHunk ? ' ' : line.sign,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                color: color,
              ),
            ),
          ),
          Text(
            line.text,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              color: color,
            ),
          ),
          const SizedBox(width: 12),
        ],
      ),
    );
    if (lineNumber == null) return row;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(
        () => _selectedLine = _selectedLine == lineNumber ? null : lineNumber,
      ),
      child: row,
    );
  }
}
