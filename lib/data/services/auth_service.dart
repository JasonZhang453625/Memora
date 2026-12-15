import 'dart:async';
import 'dart:convert';
import '../../shared/utils/app_log.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import '../../config/backend_config.dart';

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

String _normalizeAccessToken(String value) {
  var token = value.trim();
  token = token.replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
  token = token.trim();
  if (token.isEmpty) throw const FormatException('Empty access token.');
  return token;
}

class AuthService {
  static const String _boxName = 'auth_session';
  static const String _sessionKey = 'session';
  static const int displayNameMaxLength = 40;

  final http.Client _http;

  AuthService({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  // Refresh-token rotation makes a refresh token single-use on many
  // backends. Keep concurrent callers on the same refresh operation so a
  // cold-start validation and an automatic sync cannot invalidate each
  // other's token.
  Future<AuthSession>? _refreshInFlight;
  String? _refreshTokenInFlight;
  int _sessionGeneration = 0;

  Box<dynamic>? _box;

  Future<Box<dynamic>> _sessionBox() async {
    try {
      await Hive.initFlutter();
    } catch (_) {
      // Hive may already be initialized by the app repository providers.
    }
    return _box ??= await Hive.openBox<dynamic>(_boxName);
  }

  bool get isAvailable => BackendConfig.isConfigured;

  static bool isSessionRejected(AuthApiException error) {
    final code = error.code?.trim().toUpperCase();
    if (code != null && _terminalSessionErrorCodes.contains(code)) {
      return true;
    }

    // Older backend versions may not return a structured error code. Accept
    // only an explicitly token/session-related terminal message in that case;
    // never treat an unrelated 400/403 as a logout instruction.
    final message = error.message.toLowerCase();
    final mentionsAuth =
        message.contains('token') || message.contains('session');
    final mentionsTerminalState = RegExp(
      r'\b(expired|invalid|revoked|revocation|not found)\b',
    ).hasMatch(message);
    final statusCode = error.statusCode;
    if ((statusCode == 400 || statusCode == 403) &&
        mentionsAuth &&
        mentionsTerminalState &&
        message != 'invalid server session response.') {
      return true;
    }

    // A refresh request that receives 401 has been rejected by the auth
    // server. Other 4xx responses are deliberately kept retryable: a generic
    // 400/403 can be caused by a deploy, proxy, or device-policy issue and
    // must not silently log the user out.
    return error.statusCode == 401;
  }

  static const Set<String> _terminalSessionErrorCodes = {
    'DEVICE_REVOKED',
    'INVALID_REFRESH_TOKEN',
    'INVALID_SESSION',
    'REFRESH_TOKEN_EXPIRED',
    'REFRESH_TOKEN_REVOKED',
    'SESSION_EXPIRED',
    'SESSION_REVOKED',
  };

  Future<AuthSession?> loadSession() async {
    final box = await _sessionBox();
    final raw = box.get(_sessionKey);
    if (raw is! Map) return null;
    try {
      return AuthSession.fromJson(Map<String, dynamic>.from(raw));
    } catch (error, stackTrace) {
      AppLog.warn('auth.session.decode', error, stackTrace);
      // A session written by an older build must not poison every future
      // startup. The user's articles remain in their other Hive boxes.
      await clearLocalSession();
      return null;
    }
  }

  Future<void> sendOtp(String email) async {
    if (!BackendConfig.isConfigured) throw BackendNotConfiguredException();

    final uri = BackendConfig.uri('/auth/request-otp');
    debugPrint('[Auth] sendOtp -> $uri');
    try {
      final response = await _http
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email.trim(), 'purpose': 'login'}),
          )
          .timeout(const Duration(seconds: 20));
      _throwIfFailed(response);
    } catch (e, st) {
      debugPrint('[Auth] sendOtp ERROR: $e\n$st');
      rethrow;
    }
  }

  Future<AuthSession> verifyOtp(String email, String token) async {
    if (!BackendConfig.isConfigured) throw BackendNotConfiguredException();
    final generation = _beginSessionChange();

    final device = await _deviceInfo();
    final response = await _http
        .post(
          BackendConfig.uri('/auth/verify-otp'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'email': email.trim(),
            'otp': token.replaceAll(RegExp(r'\s+'), ''),
            'deviceName': device.name,
            'platform': device.platform,
            'appVersion': device.appVersion,
          }),
        )
        .timeout(const Duration(seconds: 20));
    _throwIfFailed(response);

    final session = AuthSession.fromJson(_decodeObject(response));
    _ensureUsableSession(session);
    await _saveSession(session, expectedGeneration: generation);
    return session;
  }

  Future<AuthSession> refresh(AuthSession session) {
    final generation = _sessionGeneration;
    final refreshToken = session.refreshToken;
    final inFlight = _refreshInFlight;
    if (inFlight != null && _refreshTokenInFlight == refreshToken) {
      return inFlight;
    }

    late final Future<AuthSession> tracked;
    tracked = _refreshOnce(session, generation).whenComplete(() {
      if (identical(_refreshInFlight, tracked)) {
        _refreshInFlight = null;
        _refreshTokenInFlight = null;
      }
    });
    _refreshInFlight = tracked;
    _refreshTokenInFlight = refreshToken;
    return tracked;
  }

  Future<AuthSession> _refreshOnce(AuthSession session, int generation) async {
    final response = await _http
        .post(
          BackendConfig.uri('/auth/refresh'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'refreshToken': session.refreshToken}),
        )
        .timeout(const Duration(seconds: 20));
    _throwIfFailed(response);

    final json = _decodeObject(response);
    final refreshed = session.copyWith(
      accessToken: json['accessToken'] as String,
      refreshToken: json['refreshToken'] as String,
      refreshTokenExpiresAt: json['refreshTokenExpiresAt'] as String?,
    );
    _ensureUsableSession(refreshed);
    await _replaceSession(refreshed, expectedGeneration: generation);
    return refreshed;
  }

  Future<AuthSession?> getMe(AuthSession session) async {
    return _authorizedUserRequest(
      session,
      (active) => _authorizedGet('/me', active),
    );
  }

  /// Updates the signed-in user's [displayName] on the backend (`PATCH /me`).
  /// Passing null or whitespace-only clears the custom display name.
  Future<AuthSession> updateDisplayName(
    AuthSession session,
    String? displayName,
  ) async {
    if (!BackendConfig.isConfigured) throw BackendNotConfiguredException();
    final trimmed = displayName?.trim() ?? '';
    if (trimmed.characters.length > displayNameMaxLength) {
      throw const AuthApiException(
        'Display name must be at most $displayNameMaxLength characters.',
        statusCode: 400,
        code: 'invalid_display_name',
      );
    }
    final payloadValue = trimmed.isEmpty ? null : trimmed;
    return _authorizedUserRequest(
      session,
      (active) => _authorizedPatch(
        '/me',
        active,
        {'displayName': payloadValue},
      ),
    );
  }

  /// Redeems a subscription code via `POST /me/subscription/redeem` and updates
  /// the stored session with the resulting subscription state.
  Future<AuthSession> redeemSubscriptionCode(
    AuthSession session,
    String code,
  ) async {
    if (!BackendConfig.isConfigured) throw BackendNotConfiguredException();
    final trimmed = code.trim().toUpperCase();
    if (trimmed.isEmpty) {
      throw const AuthApiException(
        'Redemption code is required.',
        statusCode: 400,
        code: 'invalid_code',
      );
    }

    var generation = _sessionGeneration;
    var current = session;
    if (!current.hasValidAccessToken) {
      current = await refresh(current);
      generation += 1;
    }

    var response = await _authorizedPost('/me/subscription/redeem', current, {
      'code': trimmed,
    });
    if (response.statusCode == 401) {
      if (generation != _sessionGeneration) {
        throw const AuthSessionChangedException();
      }
      current = await refresh(current);
      generation += 1;
      response = await _authorizedPost('/me/subscription/redeem', current, {
        'code': trimmed,
      });
    }
    _throwIfFailed(response);
    final decoded = _decodeObject(response);
    final subJson = decoded['subscription'];
    if (subJson is Map) {
      final sub = AuthSubscription.fromJson(Map<String, dynamic>.from(subJson));
      final updated = current.copyWith(
        user: current.user.copyWith(
          plan: sub.tier,
          planExpiresAt: sub.expiresAt,
          subscription: sub,
        ),
      );
      await _saveSession(updated, expectedGeneration: generation);
      return updated;
    }
    return (await getMe(current)) ?? current;
  }

  /// Fetches live tier quota definitions from `GET /subscription/tiers`.
  /// Falls back to default tier definitions if the endpoint is unavailable.
  Future<List<SubscriptionTierConfig>> fetchSubscriptionTiers() async {
    if (!BackendConfig.isConfigured) return SubscriptionTierConfig.defaults;
    try {
      final response = await _http
          .get(BackendConfig.uri('/subscription/tiers'))
          .timeout(const Duration(seconds: 12));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return SubscriptionTierConfig.defaults;
      }
      final decoded = _decodeObject(response);
      final raw = decoded['tiers'];
      if (raw is! List || raw.isEmpty) {
        return SubscriptionTierConfig.defaults;
      }
      final parsed = raw
          .whereType<Map>()
          .map(
            (e) => SubscriptionTierConfig.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(growable: false);
      return parsed.isEmpty ? SubscriptionTierConfig.defaults : parsed;
    } catch (_) {
      return SubscriptionTierConfig.defaults;
    }
  }

  Future<AuthSession> _authorizedUserRequest(
    AuthSession session,
    Future<http.Response> Function(AuthSession active) send,
  ) async {
    var generation = _sessionGeneration;
    var current = session;
    // Avoid sending an obviously stale token from an older client build. A
    // valid refresh token can still recover the session without a full login.
    if (!current.hasValidAccessToken) {
      current = await refresh(current);
      generation += 1;
    }

    final response = await send(current);
    if (response.statusCode == 401) {
      // An old request can finish after logout or a new OTP login. Do not
      // start its refresh under the new session's generation.
      if (generation != _sessionGeneration) {
        throw const AuthSessionChangedException();
      }
      final refreshed = await refresh(current);
      generation += 1;
      final retry = await send(refreshed);
      _throwIfFailed(retry);
      return _mergeMe(
        refreshed,
        _decodeObject(retry),
        expectedGeneration: generation,
      );
    }
    _throwIfFailed(response);
    return _mergeMe(
      current,
      _decodeObject(response),
      expectedGeneration: generation,
    );
  }

  Future<void> clearLocalSession() async {
    _beginSessionChange();
    final box = await _sessionBox();
    await box.delete(_sessionKey);
  }

  Future<void> signOut(AuthSession? session) async {
    // Invalidate local credentials before the network request. Any refresh or
    // /me request that finishes later observes a stale generation and cannot
    // write its session back to Hive.
    await clearLocalSession();
    // The old token is captured by the revoke request. The local account
    // switch need not wait for a possibly offline server.
    unawaited(_revoke(session));
  }

  Future<void> _revoke(AuthSession? session) async {
    if (session != null) {
      try {
        await _http
            .post(
              BackendConfig.uri('/auth/logout'),
              headers: {
                'Authorization': 'Bearer ${session.accessToken}',
                'Content-Type': 'application/json',
              },
              body: '{}',
            )
            .timeout(const Duration(seconds: 10));
      } catch (_) {
        // Local sign-out should still succeed when the network is unavailable.
      }
    }
  }

  int _beginSessionChange() {
    _sessionGeneration += 1;
    _refreshInFlight = null;
    _refreshTokenInFlight = null;
    return _sessionGeneration;
  }

  Future<void> _saveSession(
    AuthSession session, {
    int? expectedGeneration,
  }) async {
    final box = await _sessionBox();
    if (expectedGeneration != null &&
        expectedGeneration != _sessionGeneration) {
      throw const AuthSessionChangedException();
    }
    await box.put(_sessionKey, session.toJson());
  }

  Future<void> _replaceSession(
    AuthSession session, {
    required int expectedGeneration,
  }) async {
    final box = await _sessionBox();
    if (expectedGeneration != _sessionGeneration) {
      throw const AuthSessionChangedException();
    }

    // Token rotation creates a new session generation. Older /me responses
    // can still update the UI if left unchecked, so invalidate them before the
    // replacement reaches persistent storage.
    _sessionGeneration += 1;
    await box.put(_sessionKey, session.toJson());
  }

  Future<http.Response> _authorizedGet(String path, AuthSession session) {
    return _http
        .get(
          BackendConfig.uri(path),
          headers: {'Authorization': 'Bearer ${session.accessToken}'},
        )
        .timeout(const Duration(seconds: 20));
  }

  Future<http.Response> _authorizedPatch(
    String path,
    AuthSession session,
    Map<String, dynamic> body,
  ) {
    return _http
        .patch(
          BackendConfig.uri(path),
          headers: {
            'Authorization': 'Bearer ${session.accessToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));
  }

  Future<http.Response> _authorizedPost(
    String path,
    AuthSession session,
    Map<String, dynamic> body,
  ) {
    return _http
        .post(
          BackendConfig.uri(path),
          headers: {
            'Authorization': 'Bearer ${session.accessToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));
  }

  Future<AuthSession> _mergeMe(
    AuthSession session,
    Map<String, dynamic> json, {
    required int expectedGeneration,
  }) async {
    final userJson = json['user'];
    final deviceJson = json['device'];
    final merged = session.copyWith(
      user: userJson is Map
          ? AuthUser.fromJson(Map<String, dynamic>.from(userJson))
          : session.user,
      device: deviceJson is Map
          ? AuthDevice.fromJson(Map<String, dynamic>.from(deviceJson))
          : session.device,
    );
    if (merged.user.id != session.user.id ||
        merged.device.userId != session.user.id) {
      throw const AuthApiException('Inconsistent account identity.', statusCode: 401);
    }
    await _saveSession(merged, expectedGeneration: expectedGeneration);
    return merged;
  }

  Map<String, dynamic> _decodeObject(http.Response response) {
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) return decoded;
    throw const AuthApiException('Invalid server response.');
  }

  void _throwIfFailed(http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) return;

    var message = 'Request failed with status ${response.statusCode}.';
    String? code;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map) {
        final errorObj = decoded['error'];
        if (errorObj is Map) {
          message = (errorObj['message'] ?? message).toString();
          final rawCode = errorObj['code'];
          if (rawCode is String && rawCode.trim().isNotEmpty) {
            code = rawCode.trim();
          }
        } else {
          message = (decoded['message'] ?? errorObj ?? message).toString();
          final rawCode =
              decoded['code'] ??
              decoded['errorCode'] ??
              (errorObj is String ? errorObj : null);
          if (rawCode is String && rawCode.trim().isNotEmpty) {
            code = rawCode.trim();
          }
        }
      }
    } catch (_) {
      if (response.body.isNotEmpty) message = response.body;
    }
    throw AuthApiException(
      message,
      statusCode: response.statusCode,
      code: code,
    );
  }

  void _ensureUsableSession(AuthSession session) {
    if (!session.hasValidAccessToken || session.refreshToken.isEmpty) {
      throw const AuthApiException('Invalid server session response.');
    }
  }

  Future<_DeviceInfo> _deviceInfo() async {
    final package = await PackageInfo.fromPlatform();
    return _DeviceInfo(
      name: _deviceName(),
      platform: _platformName(),
      appVersion: package.version,
    );
  }

  String _platformName() {
    if (kIsWeb) return 'web';
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return 'android';
      case TargetPlatform.iOS:
        return 'ios';
      case TargetPlatform.macOS:
        return 'macos';
      case TargetPlatform.windows:
        return 'windows';
      case TargetPlatform.linux:
        return 'linux';
      case TargetPlatform.fuchsia:
        return 'fuchsia';
    }
  }

  String _deviceName() {
    if (kIsWeb) return 'Memora Web';
    return 'Memora ${_platformName()}';
  }
}

class AuthSession {
  final String accessToken;
  final String refreshToken;
  final String? refreshTokenExpiresAt;
  final AuthUser user;
  final AuthDevice device;

  const AuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.refreshTokenExpiresAt,
    required this.user,
    required this.device,
  });

  factory AuthSession.fromJson(Map<String, dynamic> json) {
    final rawAccessToken = json['accessToken'];
    final rawRefreshToken = json['refreshToken'];
    if (rawAccessToken is! String ||
        rawRefreshToken is! String ||
        rawRefreshToken.trim().isEmpty) {
      throw const FormatException('Invalid auth session tokens.');
    }

    final user = AuthUser.fromJson(Map<String, dynamic>.from(json['user'] as Map));
    final device = AuthDevice.fromJson(Map<String, dynamic>.from(json['device'] as Map));
    if (user.id.trim().isEmpty || device.userId != user.id) {
      throw const FormatException('Inconsistent account identity.');
    }
    return AuthSession(
      accessToken: _normalizeAccessToken(rawAccessToken),
      refreshToken: rawRefreshToken.trim(),
      refreshTokenExpiresAt: json['refreshTokenExpiresAt'] as String?,
      user: user,
      device: device,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'accessToken': accessToken,
      'refreshToken': refreshToken,
      'refreshTokenExpiresAt': refreshTokenExpiresAt,
      'user': user.toJson(),
      'device': device.toJson(),
    };
  }

  AuthSession copyWith({
    String? accessToken,
    String? refreshToken,
    String? refreshTokenExpiresAt,
    AuthUser? user,
    AuthDevice? device,
  }) {
    return AuthSession(
      accessToken: accessToken == null
          ? this.accessToken
          : _normalizeAccessToken(accessToken),
      refreshToken: refreshToken == null
          ? this.refreshToken
          : refreshToken.trim(),
      refreshTokenExpiresAt:
          refreshTokenExpiresAt ?? this.refreshTokenExpiresAt,
      user: user ?? this.user,
      device: device ?? this.device,
    );
  }

  /// Checks only the JWT shape and the UUID claims required by the backend.
  /// Signature verification remains the server's responsibility.
  bool get hasValidAccessToken {
    final parts = accessToken.split('.');
    if (parts.length != 3) return false;

    try {
      final decoded = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      if (decoded is! Map) return false;
      final claims = Map<String, dynamic>.from(decoded);
      final sessionId = claims['sessionId'];
      final deviceId = claims['deviceId'];
      return sessionId is String &&
          deviceId is String &&
          _uuidPattern.hasMatch(sessionId) &&
          _uuidPattern.hasMatch(deviceId);
    } catch (_) {
      return false;
    }
  }
}

class AuthSubscription {
  final String tier;
  final String? expiresAt;
  final bool active;
  final Map<String, int> limits;

  const AuthSubscription({
    required this.tier,
    required this.expiresAt,
    required this.active,
    required this.limits,
  });

  factory AuthSubscription.fromJson(Map<String, dynamic> json) {
    final rawLimits = json['limits'];
    final limits = <String, int>{};
    if (rawLimits is Map) {
      for (final entry in rawLimits.entries) {
        final v = entry.value;
        if (entry.key is String && v is num) {
          limits[entry.key as String] = v.toInt();
        }
      }
    }
    return AuthSubscription(
      tier: (json['tier'] ?? 'free').toString().toLowerCase(),
      expiresAt: json['expiresAt'] as String?,
      active: json['active'] == true,
      limits: limits,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'tier': tier,
      'expiresAt': expiresAt,
      'active': active,
      'limits': limits,
    };
  }

  /// Effective tier considering expiration.
  String get effectiveTier {
    if (tier == 'free') return 'free';
    if (!active) return 'free';
    final exp = expiresAt != null ? DateTime.tryParse(expiresAt!) : null;
    if (exp != null && exp.isBefore(DateTime.now())) return 'free';
    return tier;
  }

  bool get isExpiredPaid {
    if (tier == 'free') return false;
    if (!active) return true;
    final exp = expiresAt != null ? DateTime.tryParse(expiresAt!) : null;
    return exp != null && exp.isBefore(DateTime.now());
  }
}

class SubscriptionTierConfig {
  final String tier;
  final int maxRunning;
  final int maxActive;
  final Map<String, int> limits;

  const SubscriptionTierConfig({
    required this.tier,
    required this.maxRunning,
    required this.maxActive,
    required this.limits,
  });

  int get chatDailyLimit => limits['chat'] ?? 0;
  int get summaryDailyLimit => limits['summary'] ?? 0;
  int get imageDailyLimit => limits['image'] ?? 0;
  int get webDailyLimit => limits['web'] ?? 0;

  factory SubscriptionTierConfig.fromJson(Map<String, dynamic> json) {
    final rawLimits = json['limits'];
    final limits = <String, int>{};
    if (rawLimits is Map) {
      for (final entry in rawLimits.entries) {
        final v = entry.value;
        if (entry.key is String && v is num) {
          limits[entry.key as String] = v.toInt();
        }
      }
    }
    return SubscriptionTierConfig(
      tier: (json['tier'] ?? 'free').toString().toLowerCase(),
      maxRunning: (json['maxRunning'] as num?)?.toInt() ?? 1,
      maxActive: (json['maxActive'] as num?)?.toInt() ?? 3,
      limits: limits,
    );
  }

  static const List<SubscriptionTierConfig> defaults = [
    SubscriptionTierConfig(
      tier: 'free',
      maxRunning: 1,
      maxActive: 3,
      limits: {'chat': 30, 'summary': 25, 'image': 15, 'web': 15},
    ),
    SubscriptionTierConfig(
      tier: 'plus',
      maxRunning: 2,
      maxActive: 6,
      limits: {'chat': 60, 'summary': 50, 'image': 30, 'web': 30},
    ),
    SubscriptionTierConfig(
      tier: 'pro',
      maxRunning: 4,
      maxActive: 12,
      limits: {'chat': 150, 'summary': 125, 'image': 75, 'web': 75},
    ),
  ];
}

class AuthUser {
  static const Object _keepValue = Object();

  final String id;
  final String email;
  final String? displayName;
  final String status;
  final String plan;
  final String? planExpiresAt;
  final AuthSubscription? subscription;
  final String storageUsedBytes;

  const AuthUser({
    required this.id,
    required this.email,
    required this.displayName,
    required this.status,
    required this.plan,
    this.planExpiresAt,
    this.subscription,
    required this.storageUsedBytes,
  });

  /// Effective active tier (`free`, `plus`, or `pro`).
  String get effectiveTier {
    final sub = subscription;
    if (sub != null) return sub.effectiveTier;
    final normalized = plan.toLowerCase();
    if (normalized == 'free') return 'free';
    final exp = planExpiresAt != null ? DateTime.tryParse(planExpiresAt!) : null;
    if (exp != null && exp.isBefore(DateTime.now())) return 'free';
    return normalized;
  }

  AuthUser copyWith({
    String? id,
    String? email,
    Object? displayName = _keepValue,
    String? status,
    String? plan,
    Object? planExpiresAt = _keepValue,
    Object? subscription = _keepValue,
    String? storageUsedBytes,
  }) {
    return AuthUser(
      id: id ?? this.id,
      email: email ?? this.email,
      displayName: identical(displayName, _keepValue)
          ? this.displayName
          : displayName as String?,
      status: status ?? this.status,
      plan: plan ?? this.plan,
      planExpiresAt: identical(planExpiresAt, _keepValue)
          ? this.planExpiresAt
          : planExpiresAt as String?,
      subscription: identical(subscription, _keepValue)
          ? this.subscription
          : subscription as AuthSubscription?,
      storageUsedBytes: storageUsedBytes ?? this.storageUsedBytes,
    );
  }

  factory AuthUser.fromJson(Map<String, dynamic> json) {
    final rawSub = json['subscription'];
    return AuthUser(
      id: json['id'] as String,
      email: json['email'] as String,
      displayName: json['displayName'] as String?,
      status: (json['status'] ?? 'active').toString(),
      plan: (json['plan'] ?? 'free').toString().toLowerCase(),
      planExpiresAt: json['planExpiresAt'] as String?,
      subscription: rawSub is Map
          ? AuthSubscription.fromJson(Map<String, dynamic>.from(rawSub))
          : null,
      storageUsedBytes: (json['storageUsedBytes'] ?? '0').toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'email': email,
      'displayName': displayName,
      'status': status,
      'plan': plan,
      'planExpiresAt': planExpiresAt,
      if (subscription != null) 'subscription': subscription!.toJson(),
      'storageUsedBytes': storageUsedBytes,
    };
  }
}

class AuthDevice {
  final String id;
  final String userId;
  final String deviceName;
  final String platform;
  final String? appVersion;

  const AuthDevice({
    required this.id,
    required this.userId,
    required this.deviceName,
    required this.platform,
    required this.appVersion,
  });

  factory AuthDevice.fromJson(Map<String, dynamic> json) {
    return AuthDevice(
      id: json['id'] as String,
      userId: json['userId'] as String,
      deviceName: (json['deviceName'] ?? '').toString(),
      platform: (json['platform'] ?? '').toString(),
      appVersion: json['appVersion'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'userId': userId,
      'deviceName': deviceName,
      'platform': platform,
      'appVersion': appVersion,
    };
  }
}

class AuthApiException implements Exception {
  final String message;
  final int? statusCode;
  final String? code;

  const AuthApiException(this.message, {this.statusCode, this.code});

  @override
  String toString() => message;
}

class AuthSessionChangedException implements Exception {
  const AuthSessionChangedException();

  @override
  String toString() => 'The active auth session changed.';
}

class BackendNotConfiguredException implements Exception {
  @override
  String toString() => 'Memora backend is not configured';
}

class _DeviceInfo {
  final String name;
  final String platform;
  final String appVersion;

  const _DeviceInfo({
    required this.name,
    required this.platform,
    required this.appVersion,
  });
}
