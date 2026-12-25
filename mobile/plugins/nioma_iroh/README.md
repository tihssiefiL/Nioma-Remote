# nioma_iroh

Nioma 手机端的 Iroh 网络桥本地插件：Android（Kotlin + `computer.iroh:iroh-android:2.0.0`）与 iOS（Swift + `iroh-ffi` 2.0.0 的 `IrohLib`）实现同一组 MethodChannel 方法。两端共用同一份 Rust 核心与协议（ALPN `nioma/remote/1`），Dart 侧 `lib/src/iroh_net.dart` 只有一份实现。

## 共用边界（避免双端逻辑分叉）

- **Dart 负责所有策略**：重试、重连、超时（6s 首次 / 8s 长轮询读取 / 15s 重试）、长轮询判定、JSON 信封解析、`{ path, data }` 的 `data` 编码都在 `IrohNet`，由 `test/iroh_retry_test.dart` 用 MethodChannel 桩覆盖，双端行为一致。
- **原生只提供传输原语**：身份密钥读写与签名、建连、单次流交换、断开、线路快照、中继状态。原生不做重试，超时值由 Dart 通过参数传入，默认值仅作兜底。
- **原生差异只在平台存储与网络监听**：Android 用 Keystore AES-GCM 包裹密钥存 SharedPreferences + `ConnectivityManager`；iOS 用 Keychain（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`）+ `NWPathMonitor`。两者在切网时都会调用 `networkChange()` 并关闭旧连接。

## 通道契约（`com.nioma.remote/iroh`）

| 方法 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `publicKey` | 无 | `String` | 本机 iroh EndpointId 的 base64（32 字节） |
| `sign` | `payload`：UTF-8 文本的 base64 | `String` | 用身份密钥签名，返回 base64 |
| `connect` | `endpointId`、`ticket`（可空）、`timeoutMs` | `null` | 建立或复用连接；校验对端 ID 与 `endpointId` 一致 |
| `exchange` | `endpointId`、`path`、`data`（JSON 文本或 null）、`writeTimeoutMs`、`readTimeoutMs` | `String` | 单次尝试：打开双向流，写 `{"path":...,"data":...}`，读完回复（上限 4 MB） |
| `disconnect` | `endpointId` | `null` | 关闭并移除该连接 |
| `path` | `endpointId` | `Map?` | `{ mode: direct/relay/unknown, addr, rttMs }` |
| `relayStatus` | 无 | `List<Map>` | `{ url, connected }` |
| `shutdown` | 无 | `null` | 关闭全部连接与端点 |

错误码：`IROH_TIMEOUT`（连接/写/读超时）、`IROH_ERROR`（其他原生错误，含对端不一致、未连接桌面、未知方法）。

## 实现位置

- Android：`android/src/main/kotlin/com/nioma/iroh/NiomaIrohPlugin.kt`、`IrohBridge.kt`
- iOS：`ios/nioma_iroh/Sources/nioma_iroh/NiomaIrohPlugin.swift`、`IrohBridge.swift`
- iOS 依赖：`ios/nioma_iroh/Package.swift` 固定 `iroh-ffi` 2.0.0（SPM 从 GitHub Release 下载 `IrohLib.xcframework`，二进制 target 要求 iOS 17.5+）
