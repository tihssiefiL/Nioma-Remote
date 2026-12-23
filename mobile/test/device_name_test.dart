import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/device_name.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.nioma.remote/device');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('uses the phone name for pairing, falling back to the model', () {
    expect(deviceDisplayName('杨杨的手机', 'Google Pixel 9'), '杨杨的手机');
    expect(deviceDisplayName('', 'SM-S928B'), 'SM-S928B');
    expect(deviceDisplayName('', ''), isNull);
  });

  test('reads platform device info for the pairing name', () async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return <String, dynamic>{
            'name': 'Pixel 9 Pro XL',
            'model': 'Google Pixel 9 Pro XL',
          };
        });
    expect(await systemDeviceName(refresh: true), 'Pixel 9 Pro XL');
    expect(calls, ['getDeviceInfo']);
  });

  test('falls back when the platform channel is unavailable', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (call) async => throw MissingPluginException(),
        );
    expect(await systemDeviceName(refresh: true), fallbackDeviceName());
  });
}
