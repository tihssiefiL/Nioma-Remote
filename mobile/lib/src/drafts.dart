/// 草稿缓存：切换电脑或离开页面时保留输入框内容（只存本机内存，不落盘）。
///
/// 键按「电脑 + 场景 + 会话」隔离：新会话草稿 `new:<desktopId>`，
/// 会话草稿 `conv:<desktopId>:<sessionId>`。
class DraftStore {
  DraftStore._();
  static final DraftStore instance = DraftStore._();

  final Map<String, String> _texts = <String, String>{};

  String? read(String key) => _texts[key];

  void write(String key, String? value) {
    final text = value ?? '';
    if (text.isEmpty) {
      _texts.remove(key);
    } else {
      _texts[key] = text;
    }
  }

  void clear(String key) {
    _texts.remove(key);
  }

  void clearAll() {
    _texts.clear();
  }
}
