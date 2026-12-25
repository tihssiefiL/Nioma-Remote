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
            } catch (error: TimeoutCancellationException) {
                Log.w(TAG, "$method timeout")
                main.post { fail("IROH_TIMEOUT", "桌面响应超时") }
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
                connect(
                    endpoint,
                    args["endpointId"] as String,
                    args["ticket"] as String?,
                    timeoutArg(args["timeoutMs"], DEFAULT_CONNECT_TIMEOUT_MS),
                )
                null
            }
            "exchange" -> exchange(
                args["endpointId"] as String,
                args["path"] as String,
                args["data"] as String?,
                timeoutArg(args["writeTimeoutMs"], DEFAULT_REQUEST_TIMEOUT_MS),
                timeoutArg(args["readTimeoutMs"], DEFAULT_REQUEST_TIMEOUT_MS),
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

    private suspend fun connect(endpoint: Endpoint, desktopId: String, ticket: String?, timeoutMs: Long) {
        tickets[desktopId] = ticket
        if (connections[desktopId] != null) return
        val addr = address(desktopId, ticket)
        val conn = withTimeout(timeoutMs) { endpoint.connect(addr, ALPN) }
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

    /** 单次交换：连接必须已由 `connect` 建立；重试与超时策略由 Dart 侧决定。 */
    private suspend fun exchange(
        desktopId: String,
        path: String,
        data: String?,
        writeTimeoutMs: Long,
        readTimeoutMs: Long,
    ): String {
        val conn = connections[desktopId] ?: throw IllegalStateException("未连接桌面")
        val stream = withTimeout(writeTimeoutMs) { conn.openBi() }
        val message = "{\"path\":${JSONObject.quote(path)},\"data\":${data ?: "null"}}"
        val payload = message.toByteArray()
        withTimeout(writeTimeoutMs) {
            stream.send().writeAll(payload)
            stream.send().finish()
        }
        val reply = withTimeout(readTimeoutMs) { stream.recv().readToEnd(MAX_REPLY_BYTES) }
        return reply.decodeToString()
    }

    private fun timeoutArg(value: Any?, fallback: Long): Long {
        val parsed = (value as? Number)?.toLong() ?: return fallback
        return if (parsed > 0) parsed else fallback
    }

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
        // 实际超时由 Dart 侧传入（共享一份策略）；这里的默认值只在参数缺失时兜底。
        private const val DEFAULT_CONNECT_TIMEOUT_MS = 8_000L
        private const val DEFAULT_REQUEST_TIMEOUT_MS = 15_000L
    }
}
