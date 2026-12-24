import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/conversation.dart';
import 'package:nioma_remote/src/debug_log.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/signing.dart';

import 'debug_test.dart' show kEndpoint, sampleProfile;

class _CapturingClient extends RemoteApiClient {
  _CapturingClient(BridgeEndpoint ep)
    : super(endpointId: ep.endpointId, ticket: ep.ticket);

  final Map<String, Duration> timeouts = {};

  @override
  Future<dynamic> rpc({
    required DeviceIdentity identity,
    required String deviceId,
    required String method,
    String? requestId,
    int? issuedAt,
    Duration timeout = const Duration(seconds: 12),
    Object? params,
  }) async {
    timeouts[method] = timeout;
    if (method == 'hello') return {'protocolVersion': 1};
    return {
      'session': {
        'id': 's1',
        'projectId': 'p1',
        'title': '测试',
        'running': true,
        'updatedAt': 1,
      },
      'cursor': 'next',
      'unchanged': true,
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.nioma.remote/iroh');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    DebugLog.instance.clear();
  });

  test(
    'marks cursor sessions/get as long poll and maps native timeout without closing the client',
    () async {
      final longPollFlags = <bool?>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'publicKey':
                return base64Encode(List<int>.filled(32, 2));
              case 'sign':
                return 'c2ln';
              case 'connect':
                return null;
              case 'path':
                return null;
              case 'request':
                final args = call.arguments as Map;
                final longPoll = args['longPoll'] as bool?;
                longPollFlags.add(longPoll);
                if (longPoll == true) {
                  throw PlatformException(
                    code: 'IROH_TIMEOUT',
                    message: '桌面响应超时',
                  );
                }
                return jsonEncode({
                  'code': 200,
                  'body': {
                    'ok': true,
                    'result': {'unchanged': true},
                  },
                });
            }
            return null;
          });
      final identity = await DeviceIdentity.load();
      final client = RemoteApiClient(endpointId: kEndpoint, ticket: 'ticket');
      expect(
        await client.rpc(
          identity: identity,
          deviceId: 'd1',
          method: 'sessions/get',
          params: {'sessionId': 's1'},
        ),
        {'unchanged': true},
      );
      expect(longPollFlags, [false]);
      await expectLater(
        client.rpc(
          identity: identity,
          deviceId: 'd1',
          method: 'sessions/get',
          params: {'sessionId': 's1', 'cursor': 'cur'},
          timeout: const Duration(seconds: 25),
        ),
        throwsA(
          isA<RemoteTransportException>().having(
            (error) => error.message,
            'message',
            '连接桌面超时，请检查网络后重试',
          ),
        ),
      );
      expect(longPollFlags, [false, true]);
    },
  );

  test(
    'watchConversation uses the extended long-poll deadline and hello covers connect',
    () async {
      final profile = sampleProfile();
      final client = _CapturingClient(profile.selectedEndpoint!);
      final session = DesktopSession(profile, clientFactory: (_) => client);
      final previous = ConversationDetail({
        'session': {
          'id': 's1',
          'projectId': 'p1',
          'title': '测试',
          'running': true,
          'updatedAt': 1,
        },
        'cursor': 'cur',
        'turns': <Object>[],
      });
      final next = await session.watchConversation(previous);
      expect(identical(next, previous), isTrue);
      expect(client.timeouts['hello'], const Duration(seconds: 12));
      expect(client.timeouts['sessions/get'], const Duration(seconds: 25));
      session.dispose();
    },
  );
}
