# Nioma Remote Mobile

Flutter 手机端 App（Android 优先，保留 iOS 工程）。构建与运行说明见仓库根目录 [`../README.md`](../README.md)。

新增依赖：`image_picker`（拍照 / 相册）与 `file_picker`（系统文件选择器），用于发送附件。Android 清单已声明 `FOREGROUND_SERVICE` 与 `FOREGROUND_SERVICE_DATA_SYNC`，`TimelyService` 以 `dataSync` 前台服务运行「及时提醒」。

本地插件 `plugins/nioma_iroh`：把 Iroh 原生通道（`com.nioma.remote/iroh`）注册成 Flutter 插件，使主引擎与 Workmanager 后台隔离区的 FlutterEngine 都能自动注册该通道（后台 15 分钟周期检查依赖它）。
