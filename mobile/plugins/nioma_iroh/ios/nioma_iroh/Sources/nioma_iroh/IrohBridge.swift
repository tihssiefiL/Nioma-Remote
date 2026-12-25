import Foundation
import IrohLib
import Network
import Security

/// 与 Android `IrohBridge.kt` 对等的 iOS 传输桥：
/// - 身份密钥由 Keychain 保存（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），不出原生层；
/// - 只做传输原语（publicKey / sign / connect / exchange / disconnect / path / relayStatus / shutdown），
///   重试、超时、长轮询策略由共享的 Dart `IrohNet` 决定，双端只有这一处策略实现；
/// - 所有 iroh 调用串行执行，结果回主线程返回给 Flutter。
final class IrohBridge: @unchecked Sendable {
    private static let tag = "NiomaIroh"
    private static let alpn = Data("nioma/remote/1".utf8)
    private static let maxReplyBytes: UInt32 = 4_000_000
    // 实际超时由 Dart 侧传入（共享一份策略）；这里的默认值只在参数缺失时兜底。
    private static let defaultConnectTimeoutMs = 8_000
    private static let defaultRequestTimeoutMs = 15_000

    // 必须保持强引用：uniffi 的 Cleaner 会在对象被 GC 时释放 Rust 句柄。
    private var endpoint: Endpoint?
    private var connections: [String: Connection] = [:]
    private var tickets: [String: String?] = [:]

    private let lock = NSLock()
    private var tail: Task<Void, Never>?
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] _ in
            self?.notifyNetworkChange()
        }
        monitor.start(queue: DispatchQueue(label: "com.nioma.iroh.network"))
    }

    deinit {
        monitor.cancel()
    }

    func handle(
        method: String,
        args: [String: Any],
        reply: @escaping (Any?) -> Void,
        fail: @escaping (String, String) -> Void
    ) {
        enqueue { [weak self] in
            guard let self else { return }
            do {
                let value = try await self.dispatch(method: method, args: args)
                DispatchQueue.main.async { reply(value) }
            } catch is TimeoutError {
                NSLog("[NiomaIroh] \(method) timeout")
                DispatchQueue.main.async { fail("IROH_TIMEOUT", "桌面响应超时") }
            } catch let error as BridgeError {
                NSLog("[NiomaIroh] \(method) failed: \(error.message)")
                DispatchQueue.main.async { fail(error.code, error.message) }
            } catch {
                let detail = "\(type(of: error)): \(error.localizedDescription)"
                NSLog("[NiomaIroh] \(method) failed: \(detail)")
                DispatchQueue.main.async { fail("IROH_ERROR", detail) }
            }
        }
    }

    /// 串行队列：上一次任务结束后才执行下一次，保证 iroh 句柄与连接表不被并发修改。
    private func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        lock.lock()
        let previous = tail
        let task = Task {
            _ = await previous?.value
            await operation()
        }
        tail = task
        lock.unlock()
    }

    /// 切网（Wi-Fi ↔ 蜂窝）后让 iroh 端点重建路径，并立即丢弃旧连接；
    /// 不丢弃的话旧 QUIC 连接要等请求超时才触发重建，期间走死路或继续走中继。
    private func notifyNetworkChange() {
        enqueue { [weak self] in
            guard let self else { return }
            if let endpoint = self.endpoint {
                await endpoint.networkChange()
            }
            for connection in self.connections.values {
                try? connection.close(errorCode: 0, reason: Data("network-change".utf8))
            }
            self.connections.removeAll()
        }
    }

    private func dispatch(method: String, args: [String: Any]) async throws -> Any? {
        let endpoint = try await ensureEndpoint()
        switch method {
        case "publicKey":
            return endpoint.id().toBytes().base64EncodedString()
        case "sign":
            guard let payloadB64 = args["payload"] as? String,
                  let payload = Data(base64Encoded: payloadB64) else {
                throw BridgeError(code: "IROH_ERROR", message: "缺少 payload")
            }
            let signature = endpoint.secretKey().sign(message: payload).toBytes()
            return signature.base64EncodedString()
        case "connect":
            try await connect(
                endpoint,
                desktopId: try requiredString(args, "endpointId"),
                ticket: args["ticket"] as? String,
                timeoutMs: timeoutArg(args["timeoutMs"], Self.defaultConnectTimeoutMs)
            )
            return nil
        case "exchange":
            return try await exchange(
                desktopId: try requiredString(args, "endpointId"),
                path: try requiredString(args, "path"),
                data: args["data"] as? String,
                writeTimeoutMs: timeoutArg(args["writeTimeoutMs"], Self.defaultRequestTimeoutMs),
                readTimeoutMs: timeoutArg(args["readTimeoutMs"], Self.defaultRequestTimeoutMs)
            )
        case "path":
            return path(desktopId: try requiredString(args, "endpointId"))
        case "relayStatus":
            return endpoint.homeRelayStatus().map { relay -> [String: Any] in
                ["url": relay.url, "connected": relay.isConnected]
            }
        case "disconnect":
            let desktopId = try requiredString(args, "endpointId")
            if let connection = connections.removeValue(forKey: desktopId) {
                try? connection.close(errorCode: 0, reason: Data("bye".utf8))
            }
            return nil
        case "shutdown":
            for connection in connections.values {
                try? connection.close(errorCode: 0, reason: Data("shutdown".utf8))
            }
            connections.removeAll()
            if let endpoint = self.endpoint {
                try? await endpoint.close()
            }
            self.endpoint = nil
            return nil
        default:
            throw BridgeError(code: "IROH_ERROR", message: "unknown method: \(method)")
        }
    }

    private func ensureEndpoint() async throws -> Endpoint {
        if let endpoint = self.endpoint {
            return endpoint
        }
        let secret = IdentityStore.loadOrCreate {
            SecretKey.generate().toBytes()
        }
        let options = EndpointOptions(
            preset: presetN0(),
            bindAddr: nil,
            secretKey: secret,
            alpns: [Self.alpn],
            relayMode: nil,
            minRelayProtocolVersion: nil,
            keyExchange: nil,
            protocols: nil
        )
        let bound = try await Endpoint.bind(options: options)
        self.endpoint = bound
        return bound
    }

    private func connect(
        _ endpoint: Endpoint,
        desktopId: String,
        ticket: String?,
        timeoutMs: Int
    ) async throws {
        tickets[desktopId] = ticket
        if connections[desktopId] != nil {
            return
        }
        let addr = try address(desktopId: desktopId, ticket: ticket)
        let alpn = Self.alpn
        let conn = try await runWithTimeout(timeoutMs) {
            try await endpoint.connect(addr: addr, alpn: alpn)
        }
        let remote = conn.remoteId().description
        if remote.lowercased() != desktopId.lowercased() {
            try? conn.close(errorCode: 0, reason: Data("wrong peer".utf8))
            throw BridgeError(
                code: "IROH_ERROR",
                message: "connected peer \(remote) != \(desktopId)"
            )
        }
        connections[desktopId] = conn
    }

    private func address(desktopId: String, ticket: String?) throws -> EndpointAddr {
        if let ticket, !ticket.isEmpty,
           let parsed = try? EndpointTicket.fromString(str: ticket).endpointAddr(),
           parsed.id().description.lowercased() == desktopId.lowercased() {
            return parsed
        }
        return EndpointAddr(
            id: try EndpointId.fromString(s: desktopId),
            relayUrl: nil,
            addresses: []
        )
    }

    /// 单次交换：连接必须已由 `connect` 建立；重试与超时策略由 Dart 侧决定。
    private func exchange(
        desktopId: String,
        path: String,
        data: String?,
        writeTimeoutMs: Int,
        readTimeoutMs: Int
    ) async throws -> String {
        guard let conn = connections[desktopId] else {
            throw BridgeError(code: "IROH_ERROR", message: "未连接桌面")
        }
        let stream = try await runWithTimeout(writeTimeoutMs) {
            try await conn.openBi()
        }
        let message = "{\"path\":\(jsonQuote(path)),\"data\":\(data ?? "null")}"
        let payload = Data(message.utf8)
        let send = stream.send()
        try await runWithTimeout(writeTimeoutMs) {
            try await send.writeAll(buf: payload)
            try await send.finish()
        }
        let recv = stream.recv()
        let reply: Data = try await runWithTimeout(readTimeoutMs) {
            try await recv.readToEnd(sizeLimit: Self.maxReplyBytes)
        }
        return String(data: reply, encoding: .utf8) ?? ""
    }

    private func path(desktopId: String) -> [String: Any]? {
        guard let conn = connections[desktopId],
              let selected = conn.paths().first(where: { $0.isSelected }) else {
            return nil
        }
        let mode = selected.isRelay ? "relay" : (selected.isIp ? "direct" : "unknown")
        return [
            "mode": mode,
            "addr": selected.remoteAddr,
            "rttMs": Int(selected.rttMs)
        ]
    }

    private func requiredString(_ args: [String: Any], _ key: String) throws -> String {
        guard let value = args[key] as? String else {
            throw BridgeError(code: "IROH_ERROR", message: "缺少参数 \(key)")
        }
        return value
    }

    private func timeoutArg(_ value: Any?, _ fallback: Int) -> Int {
        guard let number = value as? NSNumber else { return fallback }
        let parsed = number.intValue
        return parsed > 0 ? parsed : fallback
    }

    private func jsonQuote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// 用 Keychain 通用密码项保存 iroh 身份密钥（卸载重装后 Keychain 项可能仍在，沿用旧身份）。
    private enum IdentityStore {
        private static let service = "com.nioma.remote.iroh"
        private static let account = "endpoint_key"

        static func loadOrCreate(generate: () -> Data) -> Data {
            if let existing = load() {
                return existing
            }
            let secret = generate()
            if !save(secret) {
                NSLog("[NiomaIroh] keychain save failed; identity will not persist")
            }
            return secret
        }

        private static func baseQuery() -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
        }

        private static func load() -> Data? {
            var query = baseQuery()
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
                return nil
            }
            return data
        }

        private static func save(_ data: Data) -> Bool {
            SecItemDelete(baseQuery() as CFDictionary)
            var attributes = baseQuery()
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
        }
    }
}

private struct BridgeError: Error {
    let code: String
    let message: String
}

private struct TimeoutError: Error {}

/// 超时竞争：超时后立即返回，晚到的原生结果被丢弃（只回复一次）。
private final class TimeoutRace<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resolve(_ result: Result<T, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

/// 给 uniffi 异步调用加超时。uniffi 的 Future 无法真正取消，超时后底层的调用仍在后台完成，
/// 但结果不会影响已经返回的请求，与 Android 侧 `withTimeout` 的可观察行为一致。
private func runWithTimeout<T>(
    _ milliseconds: Int,
    _ operation: @escaping () async throws -> T
) async throws -> T {
    let limit = max(milliseconds, 1)
    return try await withCheckedThrowingContinuation { continuation in
        let race = TimeoutRace(continuation)
        Task {
            do {
                race.resolve(.success(try await operation()))
            } catch {
                race.resolve(.failure(error))
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(limit)) {
            race.resolve(.failure(TimeoutError()))
        }
    }
}
