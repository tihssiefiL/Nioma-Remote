package com.nioma.iroh

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import computer.iroh.Connection
import computer.iroh.Endpoint
import computer.iroh.EndpointAddr
import computer.iroh.EndpointId
import computer.iroh.EndpointOptions
import computer.iroh.EndpointTicket
import computer.iroh.IrohAndroid
import computer.iroh.SecretKey
import computer.iroh.presetN0
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey as JceSecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 手机端 Iroh 网络桥：身份密钥由 Android Keystore 的 AES 密钥包裹后存 SharedPreferences，
 * 与桌面通信走 ALPN `nioma/remote/1` 上的 `{ path, data }` / `{ code, body }` JSON 消息。
 * 所有 iroh 调用串行在单线程上执行，结果回主线程返回给 Flutter。
 */
class IrohBridge(private val context: Context) {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    // 必须保持强引用：uniffi 的 Cleaner 会在对象被 GC 时释放 Rust 句柄。
    private var endpoint: Endpoint? = null
    private val connections = mutableMapOf<String, Connection>()
    private val tickets = mutableMapOf<String, String?>()

    private val connectivity by lazy { context.getSystemService(ConnectivityManager::class.java) }

    init {
        IrohAndroid.installAndroidContext(context.applicationContext)
        try {
            connectivity?.registerNetworkCallback(
                NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build(),
                object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) = notifyNetworkChange()
                },
            )
        } catch (error: Throwable) {
            Log.w(TAG, "registerNetworkCallback failed: ${error.javaClass.simpleName}: ${error.message}")
        }
    }

    /**
     * 切网（Wi-Fi ↔ 蜂窝）后让 iroh 端点重建路径，并立即丢弃旧连接：
     * 不丢弃的话旧 QUIC 连接要等请求超时（25s）才触发重建，期间走死路或继续走中继。
     */
    private fun notifyNetworkChange() {
        worker.execute {
            runBlocking {
                runCatching { endpoint?.networkChange() }
                connections.values.forEach { conn -> runCatching { conn.close(0L, "network-change".toByteArray()) } }
                connections.clear()
            }
        }
    }

    fun handle(method: String, args: Map<String, Any?>, reply: (Any?) -> Unit, fail: (String, String) -> Unit) {
        worker.execute {
            try {
                val value = runBlocking { dispatch(method, args) }
                main.post { reply(value) }
            } catch (error: RequestTimeoutException) {
                Log.w(TAG, "$method timeout")
                main.post { fail("IROH_TIMEOUT", error.message ?: "桌面响应超时") }
            } catch (error: Throwable) {
                Log.w(TAG, "$method failed", error)
                val detail = "${error.javaClass.simpleName}: ${error.message ?: error.javaClass.name}"
                main.post { fail("IROH_ERROR", detail) }
            }
        }
    }

    private suspend fun dispatch(method: String, args: Map<String, Any?>): Any? {
        val endpoint = ensureEndpoint()
        return when (method) {
            "publicKey" -> Base64.encodeToString(endpoint.id().toBytes(), Base64.NO_WRAP)
            "sign" -> {
                val payload = Base64.decode(args["payload"] as String, Base64.NO_WRAP)
                val signature = endpoint.secretKey().use { key -> key.sign(payload) }
                signature.use { Base64.encodeToString(it.toBytes(), Base64.NO_WRAP) }
            }
            "connect" -> {
                connect(endpoint, args["endpointId"] as String, args["ticket"] as String?)
                null
            }
            "request" -> request(
                endpoint,
                args["endpointId"] as String,
                args["path"] as String,
                args["data"] as String?,
                args["longPoll"] == true,
            )
            "path" -> path(args["endpointId"] as String)
            "relayStatus" -> endpoint.homeRelayStatus().map { relay ->
                mapOf("url" to relay.url, "connected" to relay.isConnected)
            }
            "disconnect" -> {
                val id = args["endpointId"] as String
                connections.remove(id)?.let { conn ->
                    runCatching { conn.close(0L, "bye".toByteArray()) }
                }
                null
            }
            "shutdown" -> {
                connections.values.forEach { conn -> runCatching { conn.close(0L, "shutdown".toByteArray()) } }
                connections.clear()
                runCatching { endpoint.shutdown() }
                this.endpoint = null
                null
            }
            else -> throw IllegalArgumentException("unknown method: $method")
        }
    }

    private suspend fun ensureEndpoint(): Endpoint {
        endpoint?.let { return it }
        val secretBytes = IdentityStore.loadOrCreate(context) { SecretKey.generate().toBytes() }
        val options = EndpointOptions(
            preset = presetN0(),
            secretKey = secretBytes,
            alpns = listOf(ALPN),
            relayMode = null,
        )
        val bound = Endpoint.bind(options)
        endpoint = bound
        return bound
    }

    private suspend fun connect(endpoint: Endpoint, desktopId: String, ticket: String?) {
        tickets[desktopId] = ticket
        if (connections[desktopId] != null) return
        val addr = address(desktopId, ticket)
        val conn = withTimeout(CONNECT_TIMEOUT_MS) { endpoint.connect(addr, ALPN) }
        val remote = conn.remoteId().toString()
        if (!remote.equals(desktopId, ignoreCase = true)) {
            runCatching { conn.close(0L, "wrong peer".toByteArray()) }
            throw IllegalStateException("connected peer $remote != $desktopId")
        }
        connections[desktopId] = conn
    }

    private fun address(desktopId: String, ticket: String?): EndpointAddr {
        if (!ticket.isNullOrBlank()) {
            val parsed = EndpointTicket.fromString(ticket).endpointAddr()
            if (parsed.id().toString().equals(desktopId, ignoreCase = true)) return parsed
        }
        return EndpointAddr(EndpointId.fromString(desktopId), null, emptyList())
    }

    private suspend fun request(
        endpoint: Endpoint,
        desktopId: String,
        path: String,
        data: String?,
        longPoll: Boolean = false,
    ): String {
        var conn = connections[desktopId]
        if (conn == null) {
            connect(endpoint, desktopId, tickets[desktopId])
            conn = connections[desktopId] ?: throw IllegalStateException("未连接桌面")
        }
        val readTimeoutMs = if (longPoll) LONG_POLL_READ_TIMEOUT_MS else FIRST_ATTEMPT_TIMEOUT_MS
        return try {
            exchange(conn, path, data, FIRST_ATTEMPT_TIMEOUT_MS, readTimeoutMs)
        } catch (timeout: RequestTimeoutException) {
            if (longPoll) {
                // 桌面长轮询最多等待约 6 秒；超过更长读取阈值仍无响应只让本次请求失败，
                // 不据此拆掉整条连接，后续请求会继续复用并在确实失效时重连。
                throw timeout
            }
            retryAfterReconnect(endpoint, desktopId, path, data, longPoll, timeout)
        } catch (first: Throwable) {
            // 连接可能已被对端关闭或网络切换失效：重建一次再试。
            retryAfterReconnect(endpoint, desktopId, path, data, longPoll, first)
        }
    }

    private suspend fun retryAfterReconnect(
        endpoint: Endpoint,
        desktopId: String,
        path: String,
        data: String?,
        longPoll: Boolean,
        first: Throwable,
    ): String {
        connections.remove(desktopId)?.let { conn ->
            runCatching { conn.close(0L, "retry".toByteArray()) }
        }
        connect(endpoint, desktopId, tickets[desktopId])
        val retry = connections[desktopId] ?: throw first
        return exchange(
            retry,
            path,
            data,
            REQUEST_TIMEOUT_MS,
            if (longPoll) LONG_POLL_READ_TIMEOUT_MS else REQUEST_TIMEOUT_MS,
        )
    }

    private suspend fun exchange(
        conn: Connection,
        path: String,
        data: String?,
        writeTimeoutMs: Long,
        readTimeoutMs: Long,
    ): String {
        val stream = withTimeout(writeTimeoutMs) { conn.openBi() }
        val message = "{\"path\":${JSONObject.quote(path)},\"data\":${data ?: "null"}}"
        val payload = message.toByteArray()
        withTimeout(writeTimeoutMs) {
            stream.send().writeAll(payload)
            stream.send().finish()
        }
        val reply = try {
            withTimeout(readTimeoutMs) { stream.recv().readToEnd(MAX_REPLY_BYTES) }
        } catch (error: TimeoutCancellationException) {
            throw RequestTimeoutException()
        }
        return reply.decodeToString()
    }

    /** 单次读取等待超时：由调用方决定是重连重试还是只让本次长轮询失败。 */
    private class RequestTimeoutException : Exception("桌面响应超时")

    private fun path(desktopId: String): Map<String, Any?>? {
        val conn = connections[desktopId] ?: return null
        val selected = conn.paths().firstOrNull { it.isSelected } ?: return null
        return mapOf(
            "mode" to if (selected.isRelay) "relay" else if (selected.isIp) "direct" else "unknown",
            "addr" to selected.remoteAddr,
            "rttMs" to selected.rttMs.toLong(),
        )
    }

    /** 用 Android Keystore 的 AES-GCM 密钥包裹 iroh 身份密钥，密文与 IV 存 SharedPreferences。 */
    private object IdentityStore {
        private const val PREFS = "nioma_identity"
        private const val FIELD = "endpoint_key"
        private const val ALIAS = "nioma-iroh-identity"

        private fun aesKey(): JceSecretKey {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (store.getKey(ALIAS, null) as? JceSecretKey)?.let { return it }
            val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            generator.init(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build()
            )
            return generator.generateKey()
        }

        fun loadOrCreate(context: Context, generate: () -> ByteArray): ByteArray {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            prefs.getString(FIELD, null)?.let { stored ->
                try {
                    val sealed = Base64.decode(stored, Base64.NO_WRAP)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.DECRYPT_MODE, aesKey(), GCMParameterSpec(128, sealed.copyOfRange(0, 12)))
                    return cipher.doFinal(sealed.copyOfRange(12, sealed.size))
                } catch (error: Throwable) {
                    Log.w(TAG, "identity decrypt failed, regenerating: ${error.message}")
                }
            }
            val secret = generate()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, aesKey())
            val sealed = cipher.iv + cipher.doFinal(secret)
            prefs.edit().putString(FIELD, Base64.encodeToString(sealed, Base64.NO_WRAP)).apply()
            return secret
        }
    }

    private inline fun <T : AutoCloseable, R> T.use(block: (T) -> R): R {
        try {
            return block(this)
        } finally {
            close()
        }
    }

    companion object {
        private const val TAG = "NiomaIroh"
        private val ALPN = "nioma/remote/1".toByteArray()
        private const val MAX_REPLY_BYTES = 4_000_000u
        // 息屏后 Wi-Fi 省电会丢包：连接失效时快速失败并重连，避免等 25 秒才重试（及时提醒延迟目标 10 秒内）。
        private const val CONNECT_TIMEOUT_MS = 8_000L
        private const val FIRST_ATTEMPT_TIMEOUT_MS = 6_000L
        // 桌面会话长轮询（sessions/get 带 cursor）运行中最多等待 6 秒再合并 100ms，
        // 读取等待必须高于服务端挂起时间；其它请求仍保留 6 秒快速发现失效连接。
        private const val LONG_POLL_READ_TIMEOUT_MS = 8_000L
        private const val REQUEST_TIMEOUT_MS = 15_000L
    }
}
