package com.nioma.iroh

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 把 Iroh 网络桥注册成 Flutter 插件：主引擎与 Workmanager 后台隔离区创建的
 * FlutterEngine 都会自动注册它，后台周期检查因此也能用 `com.nioma.remote/iroh` 通道。
 */
class NiomaIrohPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var bridge: IrohBridge? = null
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val bridge = IrohBridge(binding.applicationContext)
        this.bridge = bridge
        val channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
        this.channel = channel
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val bridge = bridge
        if (bridge == null) {
            result.notImplemented()
            return
        }
        @Suppress("UNCHECKED_CAST")
        val args = (call.arguments as? Map<String, Any?>) ?: emptyMap()
        bridge.handle(
            call.method,
            args,
            { value -> result.success(value) },
            { code, message -> result.error(code, message, null) },
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        bridge = null
    }

    companion object {
        private const val CHANNEL = "com.nioma.remote/iroh"
    }
}
