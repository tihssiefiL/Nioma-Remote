package com.nioma.spike.iroh

import android.app.Activity
import android.content.Context
import android.os.Bundle
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import android.widget.ScrollView
import android.widget.TextView
import computer.iroh.Connection
import computer.iroh.Endpoint
import computer.iroh.EndpointAddr
import computer.iroh.EndpointId
import computer.iroh.EndpointOptions
import computer.iroh.EndpointTicket
import computer.iroh.IrohAndroid
import computer.iroh.RelayMode
import computer.iroh.SecretKey
import computer.iroh.presetMinimal
import computer.iroh.presetN0
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey as JceSecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Iroh 验证 App（P1 实验）：
 *  - 身份密钥持久化：Android Keystore 生成 AES 密钥，包裹 iroh Endpoint 密钥后存 SharedPreferences。
 *  - 配对：--es code <配对码> 发起 pair/request 并轮询 pair/status；桌面确认后调用 hello/ping。
 *  - 直连：不带 code，只给 ticket/desktopId(+relay) 时直接 hello/ping（重连与撤销验证）。
 *
 * adb shell am start -n com.nioma.spike.iroh/.MainActivity \
 *   --es label phone --es ticket "<ticket>" --es code 123456 --es name "Pixel"
 */
class MainActivity : Activity() {
    private val buffer = StringBuilder()
    private lateinit var output: TextView

    // 必须保持强引用：uniffi 的 Cleaner 会在对象被 GC 时释放 Rust 句柄，
    // 局部变量会在长连接期间被回收并报 "endpoint driver future was dropped"。
    private var endpoint: Endpoint? = null
    private var connection: Connection? = null

    private fun say(message: String) {
        Log.i(TAG, message)
        runOnUiThread {
            buffer.append(message).append('\n')
            output.text = buffer.toString()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        output = TextView(this).apply { textSize = 12f; setPadding(32, 32, 32, 32) }
        setContentView(ScrollView(this).apply { addView(output) })
        IrohAndroid.installAndroidContext(applicationContext)

        val label = intent.getStringExtra("label") ?: "android"
        val code = intent.getStringExtra("code")
        val desktopId = intent.getStringExtra("id")
        val relayUrl = intent.getStringExtra("relay")
        val ticket = intent.getStringExtra("ticket")
        val deviceName = intent.getStringExtra("name") ?: "Android 手机"
        val mode = intent.getStringExtra("mode") ?: if (relayUrl.isNullOrBlank()) "n0" else "lan"

        Thread {
            runBlocking {
                try {
                    val (secretBytes, created) = IdentityStore.loadOrCreate(applicationContext) {
                        SecretKey.generate().toBytes()
                    }
                    val preset = if (mode == "n0") presetN0() else presetMinimal()
                    val options = EndpointOptions(
                        preset = preset,
                        secretKey = secretBytes,
                        alpns = listOf(ALPN),
                        relayMode = if (relayUrl.isNullOrBlank()) null else RelayMode.customFromUrls(listOf(relayUrl)),
                    )
                    val bound = Endpoint.bind(options)
                    endpoint = bound
                    say("[$label] id=${bound.id()} identity=${if (created) "new" else "reused"} mode=$mode")

                    val addr: EndpointAddr = when {
                        !ticket.isNullOrBlank() -> EndpointTicket.fromString(ticket).endpointAddr()
                        !desktopId.isNullOrBlank() && !relayUrl.isNullOrBlank() ->
                            EndpointAddr(EndpointId.fromString(desktopId), relayUrl, emptyList())
                        !desktopId.isNullOrBlank() -> EndpointAddr(EndpointId.fromString(desktopId), null, emptyList())
                        else -> {
                            say("[$label] no ticket or id; endpoint ready")
                            return@runBlocking
                        }
                    }

                    val conn = bound.connect(addr, ALPN)
                    connection = conn
                    say("[$label] connected remote=${conn.remoteId()}")

                    if (!code.isNullOrBlank()) {
                        say("[$label] pairing with desktop $desktopId")
                        val name = deviceName.replace("\\", "\\\\").replace("\"", "\\\"")
                        val request = rpc(conn, "pair/request", "{\"code\":\"$code\",\"name\":\"$name\"}")
                        say("[$label] pair/request=$request")
                        val requestId = Regex("\"requestId\":\"([^\"]+)\"").find(request)?.groupValues?.get(1)
                        if (requestId == null) {
                            say("[$label] no requestId; stop")
                            return@runBlocking
                        }
                        var approved = false
                        for (attempt in 1..90) {
                            delay(1000)
                            val status = rpc(conn, "pair/status", "{\"requestId\":\"$requestId\"}")
                            if (attempt == 1 || status.contains("approved") || status.contains("expired")) {
                                say("[$label] pair/status=$status")
                            }
                            if (status.contains("\"approved\"")) { approved = true; break }
                            if (status.contains("\"expired\"")) break
                        }
                        if (!approved) { say("[$label] pairing not approved"); return@runBlocking }
                    }

                    say("[$label] hello=${rpc(conn, "hello", "null")}")
                    say("[$label] ping=${rpc(conn, "ping", "{\"text\":\"来自 Android 的 Iroh 实验请求\"}")}")
                    conn.close(0L, "done".toByteArray())
                } catch (error: Throwable) {
                    say("[$label] FAIL ${error.javaClass.simpleName}: ${error.message}")
                    say(error.stackTraceToString().lines().take(4).joinToString("\n"))
                }
            }
        }.start()
    }

    private suspend fun rpc(conn: Connection, method: String, params: String): String {
        val stream = conn.openBi()
        val payload = "{\"v\":1,\"id\":\"$method-${System.nanoTime()}\",\"method\":\"$method\",\"params\":$params}"
        stream.send().writeAll(payload.toByteArray())
        stream.send().finish()
        return stream.recv().readToEnd(1_000_000u).decodeToString()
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

        fun loadOrCreate(context: Context, generate: () -> ByteArray): Pair<ByteArray, Boolean> {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            prefs.getString(FIELD, null)?.let { stored ->
                try {
                    val sealed = Base64.decode(stored, Base64.NO_WRAP)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.DECRYPT_MODE, aesKey(), GCMParameterSpec(128, sealed.copyOfRange(0, 12)))
                    return cipher.doFinal(sealed.copyOfRange(12, sealed.size)) to false
                } catch (error: Throwable) {
                    Log.w(TAG, "identity decrypt failed, regenerating: ${error.message}")
                }
            }
            val secret = generate()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, aesKey())
            val sealed = cipher.iv + cipher.doFinal(secret)
            prefs.edit().putString(FIELD, Base64.encodeToString(sealed, Base64.NO_WRAP)).apply()
            return secret to true
        }
    }

    companion object {
        private const val TAG = "IrohSpike"
        private val ALPN = "nioma/remote/1".toByteArray()
    }
}
