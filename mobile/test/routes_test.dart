import 'package:flutter_test/flutter_test.dart';
import 'package:nioma_remote/src/api_client.dart';
import 'package:nioma_remote/src/desktop_session.dart';
import 'package:nioma_remote/src/models.dart';
import 'package:nioma_remote/src/signing.dart';

import 'debug_test.dart' show kEndpoint, sampleProfile;

class RouteClient extends RemoteApiClient {
  RouteClient(BridgeEndpoint ep, this.call)
    : super(endpointId: ep.endpointId, ticket: ep.ticket);
  final dynamic Function(String, String) call;
  @override
  Future<dynamic> rpc({
    required DeviceIdentity identity,
    required String deviceId,
    required String method,
    String? requestId,
    int? issuedAt,
    Duration timeout = const Duration(seconds: 12),
    Object? params,
  }) async => call(endpointId, method);
}

class NamesClient extends RemoteApiClient {
  NamesClient(BridgeEndpoint ep, this.calls, {this.missing = false})
    : super(endpointId: ep.endpointId, ticket: ep.ticket);

  final List<(String, Object?)> calls;
  final bool missing;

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
    if (method == 'hello') return {'protocolVersion': 1};
    calls.add((method, params));
    if (method == 'profile/get' && missing) {
      throw const RemoteApiException('REMOTE_METHOD_UNKNOWN', '未知方法');
    }
    if (method == 'profile/get') {
      return {'desktopName': '书房 MacBook', 'deviceName': '杨杨的 Pixel 9'};
    }
    if (method == 'profile/update') {
      return {'desktopName': '新电脑', 'deviceName': '新手机'};
    }
    return const [];
  }
}

void main() {
  final profile = sampleProfile();

  test('verifies hello once, reuses the connection, and keeps writes failing', () async {
    final calls = <String>[];
    final session = DesktopSession(
      profile,
      clientFactory: (ep) {
        expect(ep.endpointId, kEndpoint);
        expect(ep.ticket, 'ticket-debug');
        return RouteClient(ep, (endpointId, method) {
          calls.add(method);
          if (method == 'hello') return {'protocolVersion': 1};
          if (method == 'tasks/cancel') {
            throw const RemoteTransportException('offline');
          }
          return [];
        });
      },
    );
    await Future.wait([session.listProjects(), session.listProjects()]);
    await expectLater(
      session.cancelTask('t'),
      throwsA(isA<RemoteTransportException>()),
    );
    expect(calls, [
      'hello',
      'projects/list',
      'projects/list',
      'tasks/cancel',
    ]);
    expect(session.profile.id, profile.id);
    expect(session.profile.endpoints.single.kind, 'iroh');
    session.dispose();
  });

  test('reads and updates synced profile names', () async {
    final calls = <(String, Object?)>[];
    final session = DesktopSession(
      profile,
      clientFactory: (ep) => NamesClient(ep, calls),
    );
    final names = await session.getProfileNames();
    expect(names?.desktopName, '书房 MacBook');
    expect(names?.deviceName, '杨杨的 Pixel 9');
    final updated = await session.updateProfileNames(
      desktopName: '新电脑',
      deviceName: '新手机',
    );
    expect(updated.desktopName, '新电脑');
    expect(updated.deviceName, '新手机');
    expect(calls.map((call) => call.$1).toList(), [
      'profile/get',
      'profile/update',
    ]);
    expect(calls[0].$2, isNull);
    expect(calls[1].$2, {'desktopName': '新电脑', 'deviceName': '新手机'});
    session.dispose();
  });

  test('profile name lookup ignores desktops that do not support it', () async {
    final session = DesktopSession(
      profile,
      clientFactory: (ep) => NamesClient(ep, [], missing: true),
    );
    expect(await session.getProfileNames(), isNull);
    session.dispose();
  });

  test('failed hello leaves the saved profile untouched', () async {
    final session = DesktopSession(
      profile,
      clientFactory: (ep) => RouteClient(
        ep,
        (endpointId, method) => throw const RemoteTransportException('offline'),
      ),
    );
    await expectLater(
      session.listProjects(),
      throwsA(isA<RemoteTransportException>()),
    );
    expect(session.profile, profile);
    session.dispose();
  });

  test('profile without iroh endpoint reports a clear transport error', () async {
    final broken = profile.copyWith(
      endpoints: const [BridgeEndpoint(kind: 'iroh', endpointId: 'x', ticket: '')],
    );
    final session = DesktopSession(broken);
    await expectLater(
      session.listProjects(),
      throwsA(
        isA<RemoteTransportException>().having(
          (error) => error.message,
          'message',
          contains('重新扫码配对'),
        ),
      ),
    );
    session.dispose();
  });
}
