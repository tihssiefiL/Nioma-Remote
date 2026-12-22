import 'dart:io';

import 'package:flutter/services.dart';

import 'store.dart';

const MethodChannel _channel = MethodChannel('com.nioma.remote/device');
const SecureKeyValueStore _store = SecureKeyValueStore();
const String _nameKey = 'nioma.device.name';

/// 平台渠道不可用时显示的通用设备名。
String fallbackDeviceName() {
  if (Platform.isAndroid) return 'Android 手机';
  if (Platform.isIOS) return 'iPhone';
  return '手机';
}

/// 配对与设备列表显示的设备名：优先用户设置的手机名称，缺省用型号。
String? deviceDisplayName(String? name, String? model) {
  final trimmedName = (name ?? '').trim();
  final trimmedModel = (model ?? '').trim();
  final display = trimmedName.isNotEmpty ? trimmedName : trimmedModel;
  return display.isEmpty ? null : display;
}

Future<String?> _platformName() async {
  try {
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'getDeviceInfo',
    );
    if (raw == null) return null;
    return deviceDisplayName(raw['name'] as String?, raw['model'] as String?);
  } catch (_) {
    return null;
  }
}

Future<String?> _readName() async {
  try {
    final value = await _store.read(_nameKey);
    return value == null || value.isEmpty ? null : value;
  } catch (_) {
    return null;
  }
}

Future<void> _writeName(String name) async {
  try {
    await _store.write(_nameKey, name);
  } catch (_) {
    // 安全存储不可用时仍可使用本次读取到的名称。
  }
}

/// 手机系统名称（配对时默认设备名）；`refresh` 为 false 时优先用上次缓存。
Future<String> systemDeviceName({bool refresh = false}) async {
  if (!refresh) {
    final cached = await _readName();
    if (cached != null) return cached;
  }
  final live = await _platformName();
  if (live != null) {
    await _writeName(live);
    return live;
  }
  return (await _readName()) ?? fallbackDeviceName();
}
