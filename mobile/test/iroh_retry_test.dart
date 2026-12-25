import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/iroh_net.dart';

/// 重试、重连与超时策略在共享的 Dart 层实现，Android / iOS 原生只做单次交换。
/// 这里用 MethodChannel 桩验证这份共享逻辑，双端行为因此一致。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.nioma.remote/iroh');

  void mock(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Map<String, dynamic> okReply() => {
    'code': 200,
    'body': {
      'ok': true,
      'result': {'id': 's1'},
    },
  };

  test('首次交换失败后拆连接重连并以 15 秒超时重试一次', () async {
    const endpoint = 'retry-endpoint';
    final calls = <String>[];
    final connectArgs = <Map<String, Object?>>[];
    final exchanges = <Map<String, Object?>>[];
    mock((call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'connect':
          connectArgs.add(Map<String, Object?>.from(call.arguments as Map));
          return null;
        case 'path':
          return null;
        case 'disconnect':
          return null;
        case 'exchange':
          exchanges.add(Map<String, Object?>.from(call.arguments as Map));
          if (exchanges.length == 1) {
            throw PlatformException(code: 'IROH_ERROR', message: '连接已断开');
          }
          return jsonEncode(okReply());
      }
      return null;
    });

    await IrohNet.connect(endpoint, 'ticket-1');
    final body = await IrohNet.request(endpoint, '', '{"hello":true}');

    expect(body['ok'], isTrue);
    expect(exchanges, hasLength(2));
    // 首次尝试：6 秒写 / 6 秒读。
    expect(exchanges[0]['writeTimeoutMs'], 6000);
    expect(exchanges[0]['readTimeoutMs'], 6000);
    // 重试：15 秒写读。
    expect(exchanges[1]['writeTimeoutMs'], 15000);
    expect(exchanges[1]['readTimeoutMs'], 15000);
    // 重连顺序：先断开旧连接，再用保存的 ticket 重连。
    final disconnectAt = calls.lastIndexOf('disconnect');
    final reconnectAt = calls.lastIndexOf('connect');
    expect(disconnectAt, greaterThan(0));
    expect(reconnectAt, greaterThan(disconnectAt));
    expect(connectArgs, hasLength(2));
    expect(connectArgs.last['ticket'], 'ticket-1');
    expect(connectArgs.last['timeoutMs'], 8000);
  });

  test('长轮询读取超时只让本次失败，不拆连接也不重试', () async {
    const endpoint = 'longpoll-timeout-endpoint';
    var exchanges = 0;
    var disconnects = 0;
    var connects = 0;
    mock((call) async {
      switch (call.method) {
        case 'connect':
          connects++;
          return null;
        case 'path':
          return null;
        case 'disconnect':
          disconnects++;
          return null;
        case 'exchange':
          exchanges++;
          throw PlatformException(code: 'IROH_TIMEOUT', message: '桌面响应超时');
      }
      return null;
    });

    await IrohNet.connect(endpoint, 'ticket-2');
    await expectLater(
      IrohNet.request(
        endpoint,
        '',
        '{"method":"sessions/get"}',
        longPoll: true,
      ),
      throwsA(
        isA<RemoteBridgeException>()
            .having((e) => e.code, 'code', 'IROH_TIMEOUT')
            .having((e) => e.message, 'message', '桌面响应超时'),
      ),
    );
    expect(exchanges, 1);
    expect(disconnects, 0);
    expect(connects, 1);
  });

  test('长轮询遇到非超时错误仍重连重试，且重试读取超时保持 8 秒', () async {
    const endpoint = 'longpoll-error-endpoint';
    final exchanges = <Map<String, Object?>>[];
    mock((call) async {
      switch (call.method) {
        case 'connect':
        case 'path':
        case 'disconnect':
          return null;
        case 'exchange':
          exchanges.add(Map<String, Object?>.from(call.arguments as Map));
          if (exchanges.length == 1) {
            throw PlatformException(code: 'IROH_ERROR', message: '流被重置');
          }
          return jsonEncode(okReply());
      }
      return null;
    });

    await IrohNet.connect(endpoint, 'ticket-3');
    final body = await IrohNet.request(
      endpoint,
      '',
      '{"method":"sessions/get"}',
      longPoll: true,
    );
    expect(body['ok'], isTrue);
    expect(exchanges, hasLength(2));
    expect(exchanges[0]['readTimeoutMs'], 8000);
    expect(exchanges[1]['writeTimeoutMs'], 15000);
    expect(exchanges[1]['readTimeoutMs'], 8000);
  });

  test('当前平台没有原生实现时不重试，直接抛出', () async {
    const endpoint = 'missing-plugin-endpoint';
    var exchanges = 0;
    mock((call) async {
      switch (call.method) {
        case 'connect':
        case 'path':
          return null;
        case 'exchange':
          exchanges++;
          throw MissingPluginException('no implementation');
      }
      return null;
    });

    await IrohNet.connect(endpoint, 'ticket-4');
    await expectLater(
      IrohNet.request(endpoint, '', '{}'),
      throwsA(
        isA<RemoteBridgeException>().having(
          (e) => e.code,
          'code',
          isNull,
        ),
      ),
    );
    expect(exchanges, 1);
  });

  test('无 ticket 的连接沿用之前保存的 ticket', () async {
    const endpoint = 'ticket-cache-endpoint';
    final tickets = <Object?>[];
    mock((call) async {
      switch (call.method) {
        case 'connect':
          tickets.add((call.arguments as Map)['ticket']);
          return null;
        case 'path':
          return null;
        case 'disconnect':
          return null;
      }
      return null;
    });

    await IrohNet.connect(endpoint, 'ticket-5');
    await IrohNet.connect(endpoint, null);
    expect(tickets, ['ticket-5', 'ticket-5']);
  });
}
