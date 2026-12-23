/// 给远程错误补一句可操作的解释：多实例共用身份、设备被撤销等场景用户不容易猜。
String withRemoteErrorHint(String message) {
  if (message.contains('REMOTE_DEVICE_UNKNOWN')) {
    return '$message\n电脑端不认识这台设备：可能已在电脑上解除绑定，或电脑上同时运行了另一个 Nioma 实例（同一身份被两个进程使用）。';
  }
  return message;
}
