# Nioma Remote

Nioma 移动远控（自用直连）的私有仓库：桌面伴侣进程 `desktop-bridge`（Go）+ 手机 App `mobile`（Flutter，Android 优先，保留 iOS 工程）。

公开 Nioma 仓库只提供版本化本机接口（`127.0.0.1`，`RemoteHttpServer`）、设备配对/授权与 Worker 任务审批；Bridge 与手机 App 在本仓库。

```
手机 Flutter App ──TLS 1.3 + 证书固定 + mTLS──▶ desktop-bridge (Go) ──127.0.0.1 + Bridge Token──▶ Nioma 本机远控接口
                                                  │
                                                  └─ 周期心跳上报直连地址（局域网 / Tailscale）到 Nioma，写入配对载荷
```

## 目录

| 路径 | 说明 |
| --- | --- |
| `desktop-bridge/` | Go 单二进制桌面 Bridge（macOS / Windows / Linux 可交叉编译，无 cgo）。 |
| `mobile/` | Flutter 手机 App：扫码/手动粘贴配对、任务列表/详情、只读提交、取消、待审批项批准/拒绝。 |

## 安全模型

- **配对**：Nioma 在设置页生成短时一次性配对载荷（含桌面指纹、会话 ID、一次性码、nonce、过期时间与 Bridge 直连地址）。手机校验载荷后本机生成 Ed25519 设备密钥与 ECDSA P-256 TLS 密钥，用新私钥对 nonce 签名；桌面显式确认后登记 Ed25519 公钥并授权项目/权限。配对载荷不含任何长期凭据。
- **传输**：手机到 Bridge 使用 TLS 1.3；服务器证书指纹固定在配对载荷里（`certFingerprint = base64url(sha256(DER))`，无填充），不依赖系统 CA。桌面确认后 Bridge 用本机 CA 给手机的 ECDSA 公钥签发客户端证书（CN = 桌面设备 ID）；`/v1/rpc` 强制客户端证书（mTLS）且要求请求体 `deviceId` 与证书 CN 一致。每个 RPC 仍由设备 Ed25519 私钥对协议签名载荷签名，Nioma 按已配对设备公钥验签。
- **Bridge 凭据**：Nioma「设置 → 远程连接」生成 Bridge Token（只显示一次），Bridge 存在本机配置文件（0600），每条转发请求带 `Authorization: Bearer <token>`。本仓库 Bridge 只代理三个固定路由，不暴露 Nioma 其他接口。
- **撤销**：桌面撤销设备后，Bridge 心跳返回的有效设备列表里消失即立即关闭该设备的现有连接并拒绝新连接；若下一次 RPC 先收到 Nioma 的 `REMOTE_DEVICE_UNKNOWN`，Bridge 也会记入撤销并关闭连接（回执先返回给手机再断开）。
- **审批**：风险分级、是否可批（`approve` / `approveHighRisk` 权限位）、是否需长按确认均由桌面决定；手机只提交 `approve` / `deny` 决议。`deny` 策略项没有批准/拒绝入口；其他设备提交的任务不能代批；决议在桌面侧幂等，并记录来源设备（手机名称）到会话交互历史。普通风险单次确认；高危与越界写入长按 1.5 秒后再确认一次；越界写入强制显示完整目标路径。
- **失败语义**：手机只有收到桌面返回的 `taskId`（或审批决议被桌面接受）才显示「已接单」/「已批准」；连接失败或超时明确显示失败/离线，不假装已排队。提交重试复用同一 `requestId` 与内容，桌面持久去重，不会重复创建任务；同 ID 不同内容被拒绝（`REMOTE_REQUEST_DUPLICATE`）。

## desktop-bridge（Go）

要求 Go 1.24+，无第三方依赖。

```bash
cd desktop-bridge
go test ./...
go vet ./...
go build -o nioma-bridge .
# 交叉编译 Windows（无 cgo）
GOOS=windows GOARCH=amd64 go build -o nioma-bridge.exe .
```

首次运行需在 Nioma「设置 → 远程连接」启用远程连接并生成 Bridge 凭据，然后：

```bash
./nioma-bridge -token <Bridge Token> -url http://127.0.0.1:17891/remote
```

常用参数（首次传入会保存到配置；后续直接运行即可）：

| 参数 | 说明 |
| --- | --- |
| `-token` | Nioma 里生成的 Bridge Token；保存在配置目录（0600），不打印。 |
| `-url` | Nioma 本机远控地址，默认 `http://127.0.0.1:17891/remote`。 |
| `-port` | 手机直连端口，默认 `17892`。 |
| `-listen` | 监听地址，默认 `:<port>`；测试可 `127.0.0.1:<port>`。 |
| `-advertise` | 额外上报地址，逗号分隔，如 `192.168.1.20`、`mymac.local:17892` 或 `https://100.x.x.x:17892`；不传则自动探测局域网私网 IPv4 与 Tailscale `100.64/10` IPv4。 |
| `-config-dir` | 配置与证书目录，默认 `os.UserConfigDir()/nioma-bridge`（macOS `~/Library/Application Support/nioma-bridge`，Windows `%AppData%\nioma-bridge`）。 |
| `-version` | 打印版本。 |

- 首次启动自动生成 Bridge CA 与服务器证书（存 `<config-dir>/certs/`，私钥 0600）；`server.pem` 的证书指纹会随心跳上报并进入配对载荷。
- 每 10 秒心跳 `POST /remote/bridge/heartbeat`（Bridge Token 鉴权）上报端点并取回有效设备 ID；Bridge 不在线时，Nioma 的配对载荷里没有直连地址，App 会提示先启动 Bridge 并重新生成配对码。
- 路由：`POST /v1/pair`、`POST /v1/pair/status`、`POST /v1/rpc`（仅 POST，请求体上限 64 KiB）。`/v1/pair` 会截留手机附带的 `tlsPublicKeyPem`（不转发给 Nioma），桌面确认后由 `pair/status` 响应下发 `clientCertPem`。
- 退出/崩溃不影响 Nioma 的 MCP 外部接管通道；电脑睡眠或 Nioma/Bridge 退出时 App 显示离线。
- 可由 Nioma 桌面端自动托管启动：启用远程连接且已有 Bridge 凭据时自动拉起子进程（Token 通过环境变量 `NIOMA_BRIDGE_TOKEN` 传入，不出现在进程参数中；配置/证书在 Nioma 配置目录的 `bridge/` 下），设置页可手动启动/停止，退出 Nioma 时自动停止；可用 `NIOMA_BRIDGE_BIN` 指定可执行文件路径。

## mobile（Flutter）

要求 Flutter 3.35+（Dart 3.9），Android SDK（minSdk 23、NDK 27.0.12077973、CMake 3.22.1）与 JDK 17/21。若 Flutter 默认选中的 JDK 过新，可切换：

```bash
flutter config --jdk-dir <JDK 17 或 21 路径>
```

```bash
cd mobile
flutter pub get
flutter analyze
flutter test
flutter run -d <android-device>
flutter build apk --debug
# 真机体验请用 release 包（debug 包是 JIT，流畅度明显较差）
flutter build apk --release
```

功能与页面：

- **首页**：本机已配对桌面档案列表；「扫码配对电脑」进入配对。移除本机档案只删手机保存的密钥/证书，不撤销桌面设备（需在 Nioma 设置页撤销）。
- **配对页**：相机扫码（`mobile_scanner`）或「手动粘贴配对载荷」（模拟器/无相机环境）；核对桌面指纹、手动选择线路（支持多个端点，手动选择线路，不自动从私网切公网）；显示等待桌面确认状态；桌面确认后保存档案并进入桌面页。
- **桌面页**：任务 / 待审批两个 Tab；前台每 3 秒轮询，后台暂停；顶部显示在线/离线（以最后一次桌面响应为准）、上次同步时间与当前线路（多个端点可手动切换）。
  - 任务：按项目筛选；FAB「新建只读任务」；任务卡片显示状态、待审批提示、失败原因。
  - 新建任务：选择任务类型（只读任务 / 写任务，写任务需设备具备「提交写任务」权限）、项目、标题、说明、验收标准（每行一条）；写任务按桌面 Worker 审批策略执行，高危命令与越界写入进入待审批；提交中不显示已接单，桌面返回任务号才显示「已接单」；失败/超时保留同一请求标识可重试（不重复创建任务）。
  - 任务详情：前台每 2 秒拉取桌面状态与执行进度；执行中显示「正在思考 / 正在生成回复 / 正在调用工具：xxx」、最近工具步骤、思考过程与流式输出；展示任务说明/验收标准/结果摘要（Markdown 渲染）/改动文件/验证结果/结束原因；等待审批时内嵌待审批卡片；非终态可「取消任务」；可输入消息追加到同一会话继续/返工（仅自己提交的任务，远程任务仍按只读模式执行）。
  - 待审批：按桌面返回的 `risk` / `canApprove` / `canReject` / `requiresLongPress` 展示；普通风险单次确认批准；高危与越界写入长按 1.5 秒后再确认一次，越界写入强制显示完整目标路径与预览；`denied` 项无批准/拒绝按钮；无权限或他人任务给出置灰原因。
- **存储**：档案（含设备 Ed25519 种子、TLS 客户端私钥、Bridge 签发的客户端证书、端点列表）存 `flutter_secure_storage`（Android 加密私有存储 / iOS Keychain）；尚未接入 Android Keystore 硬件密钥绑定。
- **平台配置**：Android 已加 `INTERNET` / `CAMERA` 权限与中文应用名 `Nioma 远程`；iOS `Info.plist` 已加相机与本地网络用途说明（保留 iOS 工程与跨平台 Dart 代码）。
- **调试诊断**：首页右上角进入；展示运行环境与已配对桌面摘要（设备、桌面指纹、权限、线路，不含私钥与证书内容），可逐线路测试 `hello`（延迟与错误），查看最近请求日志（方法、主机、结果、错误码、耗时；不含任务正文、签名、配对码），一键复制诊断信息与清空日志。
