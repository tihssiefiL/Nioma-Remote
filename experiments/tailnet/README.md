# Nioma 内嵌 tsnet 通信实验

在 macOS 运行 `bash verify.sh --mobile`。需要 Go 1.27.4、Xcode、Android NDK 27、Flutter 和已经执行过 flutter pub get 的 mobile 目录。省略 --mobile 只验证 macOS 通信。脚本把产物写到临时目录。

测试使用本地控制服务、DERP 和 STUN，启动临时桌面节点。独立 Dart 进程经 FFI 加载 Go 动态库，启动第二个节点。手机侧仅在回环地址监听随机端口，转发到指定 tailnet 地址。Dart HttpClient 通过该端口建立 HTTPS，按测试服务的证书 DER 校验对端。直接让 connectionFactory 返回普通 Socket 会跳过 TLS，不能用在这条路径上。

该实验只使用临时目录和本机测试控制地址。不要把测试注册参数用于产品。正式接入需设计设备登录、撤销和密钥存储，限制本地转发入口，复用 Bridge 的双向 TLS 与 RPC 签名。现有应用未引用此模块。Android 和 iOS 构建仅生成 arm64 原生库，仍需测试 App 链接、真机切网、休眠恢复和推送。
