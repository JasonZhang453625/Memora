import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:memora/config/backend_config.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/shared/providers/auth_provider.dart';

void main() {
  test('uses the API subdomain by default and builds auth URLs', () {
    expect(BackendConfig.baseUrl, 'https://api.memora.wang');
    expect(
      BackendConfig.uri('/auth/request-otp').toString(),
      'https://api.memora.wang/auth/request-otp',
    );
  });

  test('normalizes a stored Bearer prefix and validates UUID claims', () {
    final token = _jwt(
      sessionId: '11111111-1111-1111-1111-111111111111',
      deviceId: '22222222-2222-2222-2222-222222222222',
    );

    final session = AuthSession.fromJson(_sessionJson('  Bearer $token  '));

    expect(session.accessToken, token);
    expect(session.hasValidAccessToken, isTrue);
  });

  test('a session cannot load a device belonging to another user', () {
    final json = _sessionJson('test');
    json['device']['userId'] = 'other';
    expect(() => AuthSession.fromJson(json), throwsFormatException);
  });

  test('an old 401 cannot restart refresh after local sign-out', () async {
    final started = Completer<void>();
    final delayed = Completer<http.Response>();
    final paths = <String>[];
    final auth = AuthService(httpClient: MockClient((request) async {
      paths.add(request.url.path);
      if (!started.isCompleted) started.complete();
      return delayed.future;
    }));
    final session = AuthSession.fromJson(_sessionJson(_jwt(
      sessionId: '11111111-1111-1111-1111-111111111111',
      deviceId: '22222222-2222-2222-2222-222222222222',
    )));
    final dir = await Directory.systemTemp.createTemp('memora-auth-switch-');
    Hive.init(dir.path);
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    final request = auth.getMe(session);
    await started.future;
    await auth.clearLocalSession();
    delayed.complete(http.Response('{}', 401));
    await expectLater(request, throwsA(isA<AuthSessionChangedException>()));
    expect(paths, ['/me']);
    expect(await auth.loadSession(), isNull);
  });

  test('rejects a JWT with legacy non-UUID session claims', () {
    final token = _jwt(
      sessionId: 'legacy-session-id',
      deviceId: '22222222-2222-2222-2222-222222222222',
    );

    final session = AuthSession.fromJson(_sessionJson(token));

    expect(session.hasValidAccessToken, isFalse);
  });

  test('rejects a non-JWT access token', () {
    final session = AuthSession.fromJson(_sessionJson('old-token-format'));

    expect(session.hasValidAccessToken, isFalse);
  });

  test('classifies rejected auth responses for local session cleanup', () {
    expect(
      AuthService.isSessionRejected(
        const AuthApiException(
          'Invalid or expired bearer token',
          statusCode: 401,
        ),
      ),
      isTrue,
    );
    expect(
      AuthService.isSessionRejected(
        const AuthApiException('Bad request', statusCode: 400),
      ),
      isFalse,
    );
    expect(
      AuthService.isSessionRejected(
        const AuthApiException(
          'Invalid or expired refresh token',
          statusCode: 400,
        ),
      ),
      isTrue,
    );
    expect(
      AuthService.isSessionRejected(
        const AuthApiException(
          'Device policy rejected request',
          statusCode: 403,
        ),
      ),
      isFalse,
    );
    expect(
      AuthService.isSessionRejected(
        const AuthApiException(
          'The device was revoked',
          statusCode: 403,
          code: 'DEVICE_REVOKED',
        ),
      ),
      isTrue,
    );
    expect(
      AuthService.isSessionRejected(
        const AuthApiException('Internal server error', statusCode: 500),
      ),
      isFalse,
    );
    expect(
      AuthService.isSessionRejected(
        const AuthApiException('Invalid session storage', statusCode: 500),
      ),
      isFalse,
    );
  });

  test(
    'clears a persisted session when startup validation returns 401',
    () async {
      final fake = _FakeAuthService(
        loadedSession: AuthSession.fromJson(_sessionJson('old-token-format')),
        getMeError: const AuthApiException(
          'Invalid or expired bearer token',
          statusCode: 401,
        ),
      );
      final controller = AuthController(fake);
      addTearDown(controller.dispose);

      await fake.getMeCalled.future;
      await fake.clearCalled.future;
      await controller.initialLoad;
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.valueOrNull, isNull);
      expect(fake.localSessionCleared, isTrue);
    },
  );

  test('coalesces concurrent refresh calls in the auth controller', () async {
    final session = AuthSession.fromJson(
      _sessionJson(
        _jwt(
          sessionId: '11111111-1111-1111-1111-111111111111',
          deviceId: '22222222-2222-2222-2222-222222222222',
        ),
      ),
    );
    final refreshed = AuthSession.fromJson(
      _sessionJson(
        _jwt(
          sessionId: '33333333-3333-3333-3333-333333333333',
          deviceId: '44444444-4444-4444-4444-444444444444',
        ),
      ),
    );
    final fake = _FakeAuthService(loadedSession: null);
    final refreshGate = Completer<AuthSession>();
    fake.refreshGate = refreshGate;
    final controller = AuthController(fake);
    addTearDown(controller.dispose);
    await controller.initialLoad;
    controller.state = AsyncValue.data(session);

    final first = controller.refresh();
    final second = controller.refresh();
    expect(fake.refreshCalls, 1);

    refreshGate.complete(refreshed);
    expect(await first, same(refreshed));
    expect(await second, same(refreshed));
    expect(controller.state.valueOrNull, same(refreshed));
  });

  test('discards an in-flight refresh after sign out', () async {
    final session = AuthSession.fromJson(
      _sessionJson(
        _jwt(
          sessionId: '11111111-1111-1111-1111-111111111111',
          deviceId: '22222222-2222-2222-2222-222222222222',
        ),
      ),
    );
    final refreshed = AuthSession.fromJson(
      _sessionJson(
        _jwt(
          sessionId: '33333333-3333-3333-3333-333333333333',
          deviceId: '44444444-4444-4444-4444-444444444444',
        ),
      ),
    );
    final fake = _FakeAuthService(loadedSession: null);
    final refreshGate = Completer<AuthSession>();
    fake.refreshGate = refreshGate;
    final controller = AuthController(fake);
    addTearDown(controller.dispose);
    await controller.initialLoad;
    controller.state = AsyncValue.data(session);

    final pendingRefresh = controller.refresh();
    await controller.signOut();
    expect(controller.state.valueOrNull, isNull);

    refreshGate.complete(refreshed);
    expect(await pendingRefresh, isNull);
    expect(controller.state.valueOrNull, isNull);
    expect(fake.signOutCalls, 1);
  });

  test('does not reuse an old account refresh after account switch', () async {
    AuthSession session(String sessionId, String deviceId) =>
        AuthSession.fromJson(
          _sessionJson(_jwt(sessionId: sessionId, deviceId: deviceId)),
        );

    final oldSession = session(
      '11111111-1111-1111-1111-111111111111',
      '22222222-2222-2222-2222-222222222222',
    );
    final oldRefreshed = session(
      '33333333-3333-3333-3333-333333333333',
      '44444444-4444-4444-4444-444444444444',
    );
    final newSession = session(
      '55555555-5555-5555-5555-555555555555',
      '66666666-6666-6666-6666-666666666666',
    );
    final newRefreshed = session(
      '77777777-7777-7777-7777-777777777777',
      '88888888-8888-8888-8888-888888888888',
    );
    final oldRefresh = Completer<AuthSession>();
    final newRefresh = Completer<AuthSession>();
    final fake = _FakeAuthService(loadedSession: null)
      ..refreshHandler = (current) =>
          current.accessToken == oldSession.accessToken
          ? oldRefresh.future
          : newRefresh.future;
    final controller = AuthController(fake);
    addTearDown(controller.dispose);
    await controller.initialLoad;

    controller.state = AsyncValue.data(oldSession);
    final pendingOldRefresh = controller.refresh();
    await controller.signOut();
    controller.state = AsyncValue.data(newSession);
    final pendingNewRefresh = controller.refresh();

    expect(fake.refreshCalls, 2);
    newRefresh.complete(newRefreshed);
    expect(await pendingNewRefresh, same(newRefreshed));

    oldRefresh.complete(oldRefreshed);
    expect(await pendingOldRefresh, isNull);
    expect(controller.state.valueOrNull, same(newRefreshed));
  });

  test('updateDisplayName sends PATCH /me, trims, clears, and persists user', () async {
    final dir = Directory.systemTemp.createTempSync('auth_display_name_');
    addTearDown(() async {
      await Hive.close();
      dir.deleteSync(recursive: true);
    });
    Hive.init(dir.path);

    String? capturedMethod;
    String? capturedPath;
    final sentBodies = <Map<String, dynamic>>[];

    final mockClient = MockClient((request) async {
      capturedMethod = request.method;
      capturedPath = request.url.path;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      sentBodies.add(body);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'user': {
              'id': 'user-id',
              'email': 'user@example.com',
              'displayName': body['displayName'],
              'status': 'active',
              'plan': 'free',
              'storageUsedBytes': '0',
            },
          }),
        ),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    });

    final auth = AuthService(httpClient: mockClient);
    final validJwt = _jwt(
      sessionId: '11111111-1111-1111-1111-111111111111',
      deviceId: '22222222-2222-2222-2222-222222222222',
    );
    final initial = AuthSession.fromJson(_sessionJson(validJwt));

    final updated = await auth.updateDisplayName(initial, '  橘猫探索者  ');
    expect(capturedMethod, 'PATCH');
    expect(capturedPath, '/me');
    expect(sentBodies.first['displayName'], '橘猫探索者');
    expect(updated.user.displayName, '橘猫探索者');

    final persisted = await auth.loadSession();
    expect(persisted?.user.displayName, '橘猫探索者');

    final cleared = await auth.updateDisplayName(updated, '   ');
    expect(sentBodies.last['displayName'], isNull);
    expect(cleared.user.displayName, isNull);
  });

  test('updateDisplayName parses structured server errors and enforces max length', () async {
    final mockClient = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'error': {
            'code': 'invalid_display_name',
            'message': 'Display name rejected by server',
          },
        }),
        400,
      );
    });
    final auth = AuthService(httpClient: mockClient);
    final validJwt = _jwt(
      sessionId: '11111111-1111-1111-1111-111111111111',
      deviceId: '22222222-2222-2222-2222-222222222222',
    );
    final initial = AuthSession.fromJson(_sessionJson(validJwt));

    expect(
      () => auth.updateDisplayName(initial, 'a' * 41),
      throwsA(isA<AuthApiException>().having((e) => e.code, 'code', 'invalid_display_name')),
    );

    await expectLater(
      () => auth.updateDisplayName(initial, 'Valid'),
      throwsA(
        isA<AuthApiException>()
            .having((e) => e.code, 'code', 'invalid_display_name')
            .having((e) => e.message, 'message', 'Display name rejected by server'),
      ),
    );
  });

  test('AuthController.updateDisplayName updates state when signed in', () async {
    final validJwt = _jwt(
      sessionId: '11111111-1111-1111-1111-111111111111',
      deviceId: '22222222-2222-4222-8222-222222222222',
    );
    final session = AuthSession.fromJson(_sessionJson(validJwt));
    final fake = _FakeAuthService(loadedSession: session);
    final controller = AuthController(fake);
    addTearDown(controller.dispose);
    await controller.initialLoad;

    await controller.updateDisplayName('新昵称');
    expect(controller.state.valueOrNull?.user.displayName, '新昵称');
  });
}

Map<String, dynamic> _sessionJson(String accessToken) {
  return {
    'accessToken': accessToken,
    'refreshToken': 'refresh-token',
    'refreshTokenExpiresAt': null,
    'user': {
      'id': 'user-id',
      'email': 'user@example.com',
      'displayName': null,
      'status': 'active',
      'plan': 'free',
      'storageUsedBytes': '0',
    },
    'device': {
      'id': 'device-id',
      'userId': 'user-id',
      'deviceName': 'Test device',
      'platform': 'test',
      'appVersion': '1.0.0',
    },
  };
}

String _jwt({required String sessionId, required String deviceId}) {
  String encode(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');

  return '${encode({'alg': 'none', 'typ': 'JWT'})}.${encode({'sessionId': sessionId, 'deviceId': deviceId})}.signature';
}

class _FakeAuthService extends AuthService {
  final AuthSession? loadedSession;
  final Object? getMeError;
  final getMeCalled = Completer<void>();
  final clearCalled = Completer<void>();
  Completer<AuthSession>? refreshGate;
  Future<AuthSession> Function(AuthSession session)? refreshHandler;
  int refreshCalls = 0;
  int signOutCalls = 0;
  bool localSessionCleared = false;

  _FakeAuthService({this.loadedSession, this.getMeError});

  @override
  Future<AuthSession?> loadSession() async => loadedSession;

  @override
  Future<AuthSession?> getMe(AuthSession session) async {
    if (!getMeCalled.isCompleted) getMeCalled.complete();
    if (getMeError != null) throw getMeError!;
    return session;
  }

  @override
  Future<AuthSession> refresh(AuthSession session) async {
    refreshCalls += 1;
    final handler = refreshHandler;
    if (handler != null) return handler(session);
    return refreshGate?.future ?? session;
  }

  @override
  Future<AuthSession> updateDisplayName(
    AuthSession session,
    String? displayName,
  ) async {
    final trimmed = displayName?.trim() ?? '';
    return session.copyWith(
      user: session.user.copyWith(
        displayName: trimmed.isEmpty ? null : trimmed,
      ),
    );
  }

  @override
  Future<void> signOut(AuthSession? session) async {
    signOutCalls += 1;
  }

  @override
  Future<void> clearLocalSession() async {
    localSessionCleared = true;
    if (!clearCalled.isCompleted) clearCalled.complete();
  }
}
