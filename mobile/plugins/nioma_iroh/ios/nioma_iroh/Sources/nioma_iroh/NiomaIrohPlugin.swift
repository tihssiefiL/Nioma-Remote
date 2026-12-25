import Flutter

/// 把 Iroh 网络桥注册成 Flutter 插件：主引擎与 Workmanager 后台引擎都会自动注册它。
/// 通道契约与 Android 端 `NiomaIrohPlugin` 完全一致，见 `plugins/nioma_iroh/README.md`。
public class NiomaIrohPlugin: NSObject, FlutterPlugin {
    private let bridge = IrohBridge()

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "com.nioma.remote/iroh",
            binaryMessenger: registrar.messenger()
        )
        let instance = NiomaIrohPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        bridge.handle(
            method: call.method,
            args: args,
            reply: { value in result(value) },
            fail: { code, message in
                result(FlutterError(code: code, message: message, details: nil))
            }
        )
    }
}
