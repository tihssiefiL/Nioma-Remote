# Iroh 通信验证（P1 实验）

状态：第一轮通过（2026-12-22）。仅验证传输层：端点身份、双向认证、加密通信、请求/响应、局域网/公共中继/私有中继。**不涉及产品代码**，不修改 Nioma 与 `mobile/`。

## 组成

| 路径 | 说明 |
| --- | --- |
| `desktop-node/` | Node 脚本，模拟桌面端（`desktop.mjs` 接受连接）与手机端（`phone.mjs` 发起连接）。依赖 `@number0/iroh@2.0.0`。 |
| `android-spike/` | 原生 Kotlin Android 工程，依赖 `computer.iroh:iroh-android:2.0.0`，把结果打到 logcat 和屏幕。 |

协议形状与内嵌 Tailscale 版一致：ALPN `nioma/remote/1`，每条请求打开一条双向流，发一个 JSON 对象并 `finish`，服务端回一个 JSON 对象。

## 发布版本核实（2026-12-22）

- **Node**：`@number0/iroh@2.0.0`（NAPI 预编译，darwin/win/linux/android 二进制）。用 `ELECTRON_RUN_AS_NODE=1` 在 Nioma 的 Electron 45.6.0（Node 24.23.0）中加载绑定并成功绑定端点：`__napiBindingTarget = native`。
- **Android Kotlin**：Maven Central `computer.iroh:iroh-android:2.0.0`（AAR，含 arm64-v8a / armeabi-v7a / x86 / x86_64 `libiroh_ffi.so`，minSdk 24），依赖 `computer.iroh:iroh:2.0.0` 与 JNA 5.17.0。原生工程 `gradlew :app:assembleDebug` 可直接构建，APK 正常安装运行。
- **Flutter**：没有官方 Dart 绑定；社区 `iroh_flutter` / `iroh_quic` 1.7.0 要求 Dart `^3.12.0`，本机 Flutter（Dart 3.9.0）无法安装。若手机端继续 Flutter，需要升级 Flutter，或在 Flutter 里走平台通道调用 Kotlin/原生模块。
- **自托管中继**：`iroh-relay v1.7.0` 官方 macOS arm64 二进制可下载，`--dev` 模式监听 `http://127.0.0.1:3340`，工程内实测可用。

## 实测结果

| 场景 | 端点身份 | 路径 | 结果 |
| --- | --- | --- | --- |
| Node↔Node 回环，n0 预设 | 匹配 | `ip` 直连 | hello / ping 通 |
| Node↔Node 回环，`presetMinimal`（LAN-only） | 匹配 | `ip` 直连，`relay=[]` | hello / ping 通 |
| Android 真机（R5CT30VLEER）↔ macOS，同 Wi-Fi，`presetMinimal` | 匹配 | `10.18.37.93:port`，`isIp=true`，`isRelay=false` | hello / ping 通 |
| Android 同 Wi-Fi，n0 预设，只给 `EndpointId`（不给 ticket） | 匹配 | 公共中继 `aps1-1.relay.n0.iroh.link`，`isRelay=true` | hello / ping 通 |
| Android 切蜂窝（Wi-Fi 关闭，`rmnet_data0`），n0 预设，只给 `EndpointId` | 匹配 | 公共中继，`isRelay=true`，RTT ≈ 1.2s | hello / ping 通 |
| Android ↔ macOS，仅私有中继（`RelayMode.customFromUrls`，经 `adb reverse tcp:3340`），只给 ID + relay URL | 匹配 | `http://127.0.0.1:3340/`，`isRelay=true` | hello / ping 通 |
| 桌面 + 客户端两端均显式私有中继，仅给 ID + relay URL | 匹配 | 私有中继 | hello / ping 通，`homeRelayStatus` 只列出私有中继 |
| n0 预设 + 覆盖为不可达的私有中继 URL | — | `homeRelayStatus=[]`，`usesPublicN0Relay=false` | 未回落到公共中继 |
| 连接错误端点 ID | 不匹配 | — | 握手失败：`invalid peer certificate: UnknownIssuer` |

要点：

- **无需账号**：n0 公共中继和中继发现直接可用，不需要注册；自托管 `iroh-relay` 也可显式配置。
- **身份即认证**：对端 `EndpointId` 不匹配时握手失败，双方身份由 iroh 的 TLS 层保证，不需要再自建加密。
- **LAN-only 语义**：`presetMinimal`（无中继、无发现）下只能用 ticket 里的直连地址；换网后地址变化无法自动找到对端，符合任务书「若只有 LAN 模式则正确报告不可达」的预期。跨网需要中继或公共发现。

## 发现的问题

1. **Kotlin/Android 绑定的 GC 陷阱（重要）**：uniffi 生成的 Java/Kotlin 句柄用 Cleaner 在对象被 GC 时释放 Rust 对象。最初把 `Endpoint` 存成局部变量，连接建立后（n0 中继路径耗时十几秒，期间发生 GC）继续调 RPC 时失败：
   `IrohException (kind: Stream) Read(ConnectionLost(TransportError(INTERNAL_ERROR, reason: "endpoint driver future was dropped")))`。
   把 `Endpoint` 和 `Connection` 保持在长期存活的对象字段里后正常。产品代码必须持有 Endpoint 强引用（建议单例网络服务持有到关闭为止）。
2. **错误端点 ID 的失败信息**：`the cryptographic handshake failed: error 48: invalid peer certificate: UnknownIssuer`，握手阶段直接失败，不需要等超时。
3. **Flutter 绑定滞后**：社区 `iroh_flutter` 1.7.0 要求 Dart ^3.12，当前 Flutter 无法使用；如果继续用 Flutter 需要升级，否则用原生 Kotlin 模块 + 平台通道，或自建 FFI。
4. **Electron 打包未验证**：只验证了 Electron 运行时加载（`ELECTRON_RUN_AS_NODE`）。打包进 asar 时需要确认原生 `.node` 二进制放 `asarUnpack`。

## 未验证

- 真正无 WAN 的物理网络下 LAN-only（当前只在同 Wi-Fi 有外网时验证了 `presetMinimal` 不使用中继/发现）。
- 应用层配对码 + 桌面确认 + 私钥安全存储（本轮只做传输层）。
- 断网切换、恢复后重连（iroh 有 `networkChange()`，未实测）。
- Windows / Linux 真机、iOS。
- 自建 relay 的公网 TLS 部署（本地 `--dev` 明文已验证）。

## 复现

```bash
# 桌面端（端到端模拟），输出 id 与 ticket
cd desktop-node
npm install
node desktop.mjs            # n0 预设（公共中继 + 发现）
node desktop.mjs --lan      # 仅直连地址（presetMinimal）
node desktop.mjs --relay http://127.0.0.1:3340   # 显式私有中继

# 另一终端：模拟手机端
node phone.mjs <ticket>              # 用 ticket 连接（含直连地址与 relay）
node phone.mjs <ticket> --lan        # LAN-only
node phone.mjs <ticket> --relay http://127.0.0.1:3340 --relay-only

# Electron 运行时加载检查
ELECTRON_RUN_AS_NODE=1 <Nioma>/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron electron-check.mjs

# 私有中继（不自建时用官方 dev 二进制）
iroh-relay --dev   # 监听 http://127.0.0.1:3340

# Android 真机（R5CT30VLEER）
cd ../android-spike
JAVA_HOME=<JDK 21> ./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb logcat -c
adb shell am start -n com.nioma.spike.iroh/.MainActivity \
  --es mode lan --es label phone --es ticket "<desktop ticket>"
adb logcat -d -s IrohSpike
# 仅给 EndpointId（n0 发现 + 中继）：
adb shell am start -n com.nioma.spike.iroh/.MainActivity --es mode n0 --es id "<desktop id>"
```

## 第二轮：配对与身份闭环（2026-12-22）

新增：

- `desktop-node/pairing-desktop.mjs`：配对守护脚本（桌面模拟）。身份（Endpoint 密钥）持久化在 `--state` 目录的 `desktop.json`（0600）；生成 6 位一次性配对码（5 分钟有效）；收到 `pair/request` 后在 stdin 等 `y` 确认才登记设备；支持 `code`（新码）、`devices`、`revoke <id>`（立即关闭该设备连接并拒绝后续请求）。
- `android-spike/.../MainActivity.kt`：身份密钥用 **Android Keystore** 的 AES-256-GCM 密钥包裹后存 `SharedPreferences`（`endpoint_key` 为 Base64 密文）；支持 `--es code <配对码>` 走配对（`pair/request` + 轮询 `pair/status`），不带 code 时直接 `hello`/`ping`（重连与撤销验证）。
- `test-pairing.sh`：真机端到端脚本（`DEVICE=<serial> bash test-pairing.sh`）。

实测（R5CT30VLEER，同 Wi-Fi LAN-only 路径）：

| 步骤 | 结果 |
| --- | --- |
| 1. 手机带正确配对码发起 `pair/request`，桌面在 stdin 输入 `y` 确认 | `pair/status` 返回 `approved`，随后 `hello`、`ping` 成功；桌面事件 `pair_request` → `pair_approved` |
| 2. 重启 App（不带 code、同一身份） | 日志 `identity=reused`，EndpointId 与第 1 步一致，`hello` 直接成功 |
| 3. 桌面 `revoke <deviceId>` | 现有连接被关闭（`connection_closed reason=closed`），再次连接 `hello` 返回 `REMOTE_DEVICE_UNKNOWN` |
| 4. 桌面 `code` 生成新配对码，手机重新配对并确认 | 再次 `pair_approved`，`hello` 成功 |
| 错误配对码 `000000` | `pair/request` 返回 `REMOTE_PAIRING_INVALID`，不产生待确认请求 |
| Keystore 包裹 | `run-as ... cat shared_prefs/nioma_identity.xml` 只看到 Base64 密文，无明文密钥 |

过程中修掉的两个问题：

- `pair/status` 原先只在未登记分支处理；桌面批准后设备立刻变为已登记，手机轮询会收到 `REMOTE_METHOD_UNKNOWN`。改为对已登记设备也开放 `pair/status`。
- 通过 `adb shell am start --es name "中文名称"` 传参时，中文字符会让 `am` 的参数解析错乱（`pkg=实验机`，后面的 extras 全部丢失）；实验脚本改用 ASCII 设备名，产品里名称由 App 自己生成，不经命令行传参。

未覆盖：配对码过期与尝试次数锁定（代码已写，未在真机单独走一遍）、应用层额外签名（目前设备身份直接由 iroh 握手认证 + 配对码确认，未叠加自建签名）、切网后的自动重连。
