import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:acervo_hc/src/config/google_sync_config.dart';
import 'package:acervo_hc/src/service/log.dart';

class GoogleAuthException implements Exception {
  final String code;
  final String message;

  const GoogleAuthException(this.code, this.message);

  bool get isTokenRevoked => code == 'token_revoked';

  bool get isCancelled => code == 'cancelled';

  /// Google's token endpoint enforces a `client_secret` for "Desktop app"
  /// clients, even for PKCE (public client) requests.
  bool get isMissingClientSecret => code == 'missing_client_secret';

  bool get isInvalidClient => code == 'invalid_client';

  bool get isRedirectUriMismatch => code == 'redirect_uri_mismatch';

  @override
  String toString() => 'GoogleAuthException($code): $message';
}

class GoogleAuthResult {
  final String email;
  final String? displayName;
  final String? photoUrl;
  final String accessToken;
  final String refreshToken;
  final DateTime accessTokenExpiry;

  const GoogleAuthResult({
    required this.email,
    this.displayName,
    this.photoUrl,
    required this.accessToken,
    required this.refreshToken,
    required this.accessTokenExpiry,
  });
}

class GoogleTokenRefreshResult {
  final String accessToken;
  final DateTime accessTokenExpiry;
  final String? refreshToken;

  const GoogleTokenRefreshResult({
    required this.accessToken,
    required this.accessTokenExpiry,
    this.refreshToken,
  });
}

/// Pure-Dart Google OAuth 2.0 client using loopback redirect + PKCE (S256).
///
/// Works uniformly across Windows, Linux, macOS, Android, and iOS without
/// platform-specific native Google Sign-In SDK dependencies.
class GoogleAuthClient {
  final Dio _dio;

  HttpServer? _pendingServer;
  Completer<Map<String, String>>? _pendingCallbackCompleter;

  GoogleAuthClient({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 30),
            ));

  bool get hasPendingSignIn => _pendingServer != null;

  /// Cancels an in-flight browser OAuth flow and releases the loopback socket.
  Future<void> cancelPendingSignIn() async {
    final Completer<Map<String, String>>? completer = _pendingCallbackCompleter;
    _pendingCallbackCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(const GoogleAuthException('cancelled', 'Sign-in cancelled by user'));
    }
    await _closePendingServer();
  }

  /// Starts an interactive OAuth 2.0 + PKCE login flow via the system browser.
  Future<GoogleAuthResult> signIn({
    required String clientId,
    String clientSecret = '',
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final String trimmedClientId = clientId.trim();
    final String trimmedSecret = clientSecret.trim();
    if (trimmedClientId.isEmpty) {
      throw const GoogleAuthException('missing_credentials', 'Google OAuth Client ID is not configured');
    }

    await cancelPendingSignIn();

    final String codeVerifier = _generateRandomUrlSafeString(64);
    final String codeChallenge = _computeCodeChallenge(codeVerifier);
    final String state = _generateRandomUrlSafeString(24);

    final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _pendingServer = server;
    final Completer<Map<String, String>> callbackCompleter = Completer<Map<String, String>>();
    _pendingCallbackCompleter = callbackCompleter;

    final String redirectUri = 'http://127.0.0.1:${server.port}/oauth2callback';

    _listenForCallback(server: server, expectedState: state, completer: callbackCompleter);

    final Uri authUri = Uri.parse(GoogleSyncConfig.authEndpoint).replace(
      queryParameters: <String, String>{
        'client_id': trimmedClientId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': GoogleSyncConfig.scopes.join(' '),
        'code_challenge': codeChallenge,
        'code_challenge_method': 'S256',
        'state': state,
        'access_type': 'offline',
        'prompt': 'consent',
      },
    );

    try {
      final bool launched = await launchUrl(authUri, mode: LaunchMode.externalApplication);
      if (!launched) {
        throw const GoogleAuthException('browser_launch_failed', 'Failed to open browser for Google sign-in');
      }

      final Map<String, String> callbackParams = await callbackCompleter.future.timeout(
        timeout,
        onTimeout: () => throw const GoogleAuthException('timeout', 'Google sign-in timed out'),
      );

      if (callbackParams.containsKey('error')) {
        final String err = callbackParams['error'] ?? 'access_denied';
        final String desc = callbackParams['error_description'] ?? err;
        if (err == 'access_denied') {
          throw const GoogleAuthException('cancelled', 'Access denied by user');
        }
        if (err == 'redirect_uri_mismatch') {
          throw GoogleAuthException('redirect_uri_mismatch', desc);
        }
        throw GoogleAuthException('oauth_error', desc);
      }

      final String? code = callbackParams['code'];
      if (code == null || code.isEmpty) {
        throw const GoogleAuthException('oauth_error', 'Missing authorization code from Google');
      }

      final Map<String, dynamic> tokenData = await _exchangeAuthCode(
        clientId: trimmedClientId,
        clientSecret: trimmedSecret,
        code: code,
        codeVerifier: codeVerifier,
        redirectUri: redirectUri,
      );

      final String accessToken = (tokenData['access_token'] as String?) ?? '';
      final String refreshToken = (tokenData['refresh_token'] as String?) ?? '';
      final int expiresIn = (tokenData['expires_in'] as num?)?.toInt() ?? 3600;

      if (accessToken.isEmpty) {
        throw const GoogleAuthException('oauth_error', 'Google token response missing access_token');
      }
      if (refreshToken.isEmpty) {
        throw const GoogleAuthException('oauth_error', 'Google token response missing refresh_token');
      }

      final Map<String, dynamic> profile = await _fetchUserInfo(accessToken);
      final String email = (profile['email'] as String?)?.trim() ?? '';
      if (email.isEmpty) {
        throw const GoogleAuthException('oauth_error', 'Google profile response missing email');
      }

      return GoogleAuthResult(
        email: email,
        displayName: (profile['name'] as String?)?.trim(),
        photoUrl: (profile['picture'] as String?)?.trim(),
        accessToken: accessToken,
        refreshToken: refreshToken,
        accessTokenExpiry: DateTime.now().add(Duration(seconds: expiresIn)),
      );
    } finally {
      _pendingCallbackCompleter = null;
      await _closePendingServer();
    }
  }

  /// Refreshes an expired access token using a stored refresh token.
  Future<GoogleTokenRefreshResult> refreshAccessToken({
    required String clientId,
    String clientSecret = '',
    required String refreshToken,
  }) async {
    final String trimmedClientId = clientId.trim();
    final String trimmedSecret = clientSecret.trim();
    if (trimmedClientId.isEmpty) {
      throw const GoogleAuthException('missing_credentials', 'Google OAuth Client ID is not configured');
    }

    final Map<String, dynamic> body = <String, dynamic>{
      'client_id': trimmedClientId,
      'refresh_token': refreshToken,
      'grant_type': 'refresh_token',
      if (trimmedSecret.isNotEmpty) 'client_secret': trimmedSecret,
    };

    try {
      final Response<dynamic> response = await _dio.post<dynamic>(
        GoogleSyncConfig.tokenEndpoint,
        data: body,
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      final Map<String, dynamic> data = _decodeJsonMap(response.data);
      final String accessToken = (data['access_token'] as String?) ?? '';
      final int expiresIn = (data['expires_in'] as num?)?.toInt() ?? 3600;
      if (accessToken.isEmpty) {
        throw const GoogleAuthException('oauth_error', 'Refresh response missing access_token');
      }
      return GoogleTokenRefreshResult(
        accessToken: accessToken,
        accessTokenExpiry: DateTime.now().add(Duration(seconds: expiresIn)),
        refreshToken: data['refresh_token'] as String?,
      );
    } on DioException catch (e) {
      final Map<String, dynamic>? errMap = _tryDecodeJsonMap(e.response?.data);
      final String? errCode = errMap?['error'] as String?;
      final String errDesc = (errMap?['error_description'] as String?) ?? e.message ?? 'Token refresh failed';
      if (errCode == 'invalid_grant') {
        throw GoogleAuthException('token_revoked', errDesc);
      }
      final String classified = _classifyTokenError(errMap, errDesc);
      if (classified == 'invalid_client' || classified == 'missing_client_secret') {
        throw GoogleAuthException(classified, errDesc);
      }
      throw GoogleAuthException('network_error', errDesc);
    }
  }

  /// Best-effort revocation of an OAuth token when signing out.
  Future<void> revokeToken(String token) async {
    if (token.trim().isEmpty) {
      return;
    }
    try {
      await _dio.post<dynamic>(
        GoogleSyncConfig.revokeEndpoint,
        data: <String, String>{'token': token},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
    } catch (e) {
      log.warning('GoogleAuthClient.revokeToken failed (ignored): $e');
    }
  }

  void _listenForCallback({
    required HttpServer server,
    required String expectedState,
    required Completer<Map<String, String>> completer,
  }) {
    server.listen(
      (HttpRequest request) async {
        try {
          if (request.uri.path != '/oauth2callback') {
            request.response.statusCode = HttpStatus.notFound;
            await request.response.close();
            return;
          }

          final Map<String, String> params = request.uri.queryParameters;
          final String? returnedState = params['state'];
          final bool stateValid = returnedState == expectedState;
          final bool hasError = params.containsKey('error') || !stateValid;

          request.response.statusCode = hasError ? HttpStatus.badRequest : HttpStatus.ok;
          request.response.headers.contentType = ContentType.html;
          request.response.write(_buildCallbackHtml(success: !hasError));
          await request.response.close();

          if (!completer.isCompleted) {
            if (!stateValid) {
              completer.completeError(
                const GoogleAuthException('oauth_error', 'OAuth state mismatch'),
              );
            } else {
              completer.complete(Map<String, String>.from(params));
            }
          }
        } catch (e) {
          log.warning('GoogleAuthClient callback handler error: $e');
        }
      },
      onError: (Object error) {
        if (!completer.isCompleted) {
          completer.completeError(GoogleAuthException('network_error', error.toString()));
        }
      },
    );
  }

  Future<void> _closePendingServer() async {
    final HttpServer? server = _pendingServer;
    _pendingServer = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  Future<Map<String, dynamic>> _exchangeAuthCode({
    required String clientId,
    required String clientSecret,
    required String code,
    required String codeVerifier,
    required String redirectUri,
  }) async {
    final Map<String, dynamic> body = <String, dynamic>{
      'client_id': clientId,
      'code': code,
      'code_verifier': codeVerifier,
      'redirect_uri': redirectUri,
      'grant_type': 'authorization_code',
      if (clientSecret.isNotEmpty) 'client_secret': clientSecret,
    };

    try {
      final Response<dynamic> response = await _dio.post<dynamic>(
        GoogleSyncConfig.tokenEndpoint,
        data: body,
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      return _decodeJsonMap(response.data);
    } on DioException catch (e) {
      final Map<String, dynamic>? errMap = _tryDecodeJsonMap(e.response?.data);
      final String errDesc = (errMap?['error_description'] as String?) ??
          (errMap?['error'] as String?) ??
          e.message ??
          'Token exchange failed';
      throw GoogleAuthException(_classifyTokenError(errMap, errDesc), errDesc);
    }
  }

  Future<Map<String, dynamic>> _fetchUserInfo(String accessToken) async {
    try {
      final Response<dynamic> response = await _dio.get<dynamic>(
        GoogleSyncConfig.userInfoEndpoint,
        options: Options(
          headers: <String, String>{'Authorization': 'Bearer $accessToken'},
        ),
      );
      return _decodeJsonMap(response.data);
    } on DioException catch (e) {
      throw GoogleAuthException('network_error', e.message ?? 'Failed to fetch Google user profile');
    }
  }

  static String _generateRandomUrlSafeString(int byteLength) {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(byteLength, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static String _computeCodeChallenge(String codeVerifier) {
    final Digest digest = sha256.convert(utf8.encode(codeVerifier));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }

  /// Maps Google's token-endpoint error payloads to stable codes the UI can
  /// translate into actionable messages.
  static String _classifyTokenError(Map<String, dynamic>? errMap, String description) {
    final String error = ((errMap?['error'] as String?) ?? '').toLowerCase();
    final String desc = description.toLowerCase();
    if (desc.contains('client_secret is missing') ||
        desc.contains('client secret is missing') ||
        desc.contains('client_secret missing')) {
      return 'missing_client_secret';
    }
    if (desc.contains('redirect_uri_mismatch')) {
      return 'redirect_uri_mismatch';
    }
    if (error == 'invalid_client' || error == 'unauthorized_client' || desc.contains('unauthorized_client')) {
      return 'invalid_client';
    }
    return 'oauth_error';
  }

  static Map<String, dynamic> _decodeJsonMap(dynamic raw) {
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    if (raw is String && raw.isNotEmpty) {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    }
    return <String, dynamic>{};
  }

  static Map<String, dynamic>? _tryDecodeJsonMap(dynamic raw) {
    try {
      final Map<String, dynamic> map = _decodeJsonMap(raw);
      return map.isEmpty ? null : map;
    } catch (_) {
      return null;
    }
  }

  static String _buildCallbackHtml({required bool success}) {
    final String title = success ? 'googleSyncAuthSuccessTitle'.tr : 'googleSyncAuthErrorTitle'.tr;
    final String body = success ? 'googleSyncAuthSuccessHint'.tr : 'googleSyncAuthErrorHint'.tr;
    final String accent = success ? '#16a34a' : '#dc2626';
    final String icon = success ? '&#10003;' : '&#10007;';
    return '''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Acervo H&amp;C</title>
  <style>
    body { font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif; background: #121216; color: #f4f4f5; display: flex; align-items: center; justify-content: center; min-height: 100vh; margin: 0; }
    .card { background: #1c1c22; border: 1px solid #2e2e38; border-radius: 16px; padding: 32px 36px; max-width: 420px; text-align: center; box-shadow: 0 12px 32px rgba(0,0,0,0.4); }
    .badge { width: 56px; height: 56px; border-radius: 50%; background: $accent; color: #fff; font-size: 28px; line-height: 56px; margin: 0 auto 16px; }
    h1 { font-size: 20px; margin: 0 0 10px; }
    p { font-size: 14px; color: #a1a1aa; margin: 0; line-height: 1.5; }
  </style>
</head>
<body>
  <div class="card">
    <div class="badge">$icon</div>
    <h1>$title</h1>
    <p>$body</p>
  </div>
</body>
</html>''';
  }
}
