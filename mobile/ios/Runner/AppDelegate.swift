import workmanager_apple
import UserNotifications
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    WorkmanagerPlugin.registerPeriodicTask(withIdentifier: "com.nioma.remote.refresh")
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // UIScene 生命周期下由 Flutter 在隐式引擎创建后回调；插件与应用级通道都在这里注册。
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let deviceChannel = FlutterMethodChannel(
      name: "com.nioma.remote/device",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    deviceChannel.setMethodCallHandler { call, result in
      if call.method == "getDeviceInfo" {
        let device = UIDevice.current
        result(["name": device.name, "model": device.model])
      } else if call.method == "minimize" {
        DispatchQueue.main.async {
          UIApplication.shared.perform(#selector(NSXPCConnection.suspend))
        }
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    // 消息通知角标：Dart 在打开应用 / 关闭通知时清零 iOS 应用图标角标。
    let badgeChannel = FlutterMethodChannel(
      name: "com.nioma.remote/notifications",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    badgeChannel.setMethodCallHandler { call, result in
      guard call.method == "setBadge" || call.method == "scheduleTest" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      if call.method == "scheduleTest" {
        let content = UNMutableNotificationContent()
        content.title = args["title"] as? String ?? "Nioma"
        content.body = args["body"] as? String ?? "测试通知"
        content.sound = UNNotificationSound.default
        if let payload = args["payload"] as? String {
          content.userInfo = ["payload": payload]
        }
        if let badge = args["badgeNumber"] as? Int {
          content.badge = NSNumber(value: badge)
        }
        let rawDelay = (args["delaySeconds"] as? NSNumber)?.doubleValue ?? 1
        let trigger = UNTimeIntervalNotificationTrigger(
          timeInterval: max(rawDelay, 1),
          repeats: false
        )
        let identifier = "nioma-test-\(Int(Date().timeIntervalSince1970))"
        let request = UNNotificationRequest(
          identifier: identifier,
          content: content,
          trigger: trigger
        )
        UNUserNotificationCenter.current().add(request) { error in
          DispatchQueue.main.async {
            if let error = error {
              result(
                FlutterError(
                  code: "TEST_NOTIFICATION_ERROR",
                  message: error.localizedDescription,
                  details: nil
                )
              )
            } else {
              result(nil)
            }
          }
        }
        return
      }
      let count = max(args["count"] as? Int ?? 0, 0)
      UNUserNotificationCenter.current().setBadgeCount(count) { error in
        DispatchQueue.main.async {
          if let error = error {
            result(
              FlutterError(
                code: "BADGE_ERROR",
                message: error.localizedDescription,
                details: nil
              )
            )
          } else {
            result(nil)
          }
        }
      }
    }
  }
}
