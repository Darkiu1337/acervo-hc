import 'dart:convert';

/// Google OAuth client credentials used by the Drive sync feature.
///
/// Google's token endpoint requires a `client_secret` for "Desktop app"
/// clients even when PKCE is used, and the full secret is only displayed once
/// when the client is created. This helper makes it painless to restore those
/// two values from whatever the user still has at hand.
class GoogleOAuthCredentials {
  final String clientId;
  final String clientSecret;

  const GoogleOAuthCredentials({
    this.clientId = '',
    this.clientSecret = '',
  });

  bool get hasClientId => clientId.isNotEmpty;

  bool get hasClientSecret => clientSecret.isNotEmpty;

  bool get isComplete => hasClientId && hasClientSecret;

  bool get isEmpty => clientId.isEmpty && clientSecret.isEmpty;

  static const List<String> _idSuffixes = <String>[
    '.apps.googleusercontent.com',
    '.googleusercontent.com',
  ];

  /// Best-effort parser for user input.
  ///
  /// Accepts:
  /// * the `client_secret_*.json` file downloaded from the Google Cloud Console
  ///   (`{"installed": {...}}`, `{"web": {...}}` or a flat object),
  /// * a single client ID or a single `GOCSPX-...` secret,
  /// * a `client_id:client_secret` / `client_id|client_secret` pair,
  /// * the two values on separate lines or separated by spaces/commas.
  static GoogleOAuthCredentials parse(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const GoogleOAuthCredentials();
    }

    // A JSON-looking paste that fails to decode is a mistake, not a client ID.
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return _tryParseJson(trimmed) ?? const GoogleOAuthCredentials();
    }

    return _parsePlainText(trimmed);
  }

  static GoogleOAuthCredentials? _tryParseJson(String raw) {
    if (!raw.startsWith('{') && !raw.startsWith('[')) {
      return null;
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) {
      return null;
    }

    Map<dynamic, dynamic> source = decoded;
    for (final String wrapper in <String>['installed', 'web', 'desktop', 'android', 'ios']) {
      final dynamic nested = decoded[wrapper];
      if (nested is Map) {
        source = nested;
        break;
      }
    }

    String read(String key) {
      final dynamic direct = source[key] ?? decoded[key];
      return direct is String ? direct.trim() : '';
    }

    return GoogleOAuthCredentials(
      clientId: read('client_id'),
      clientSecret: read('client_secret'),
    );
  }

  static GoogleOAuthCredentials _parsePlainText(String raw) {
    final List<String> tokens = raw
        .split(RegExp(r'[\s,;|]+'))
        .map((String token) => token.trim())
        .where((String token) =>
            token.isNotEmpty &&
            !token.contains('//') &&
            !token.contains('{') &&
            !token.contains('}') &&
            !token.contains('"'))
        .toList();

    String clientId = '';
    String clientSecret = '';

    void assign(String value) {
      if (value.isEmpty) {
        return;
      }
      if (value.startsWith('GOCSPX-')) {
        clientSecret = clientSecret.isEmpty ? value : clientSecret;
        return;
      }
      if (_looksLikeClientId(value)) {
        clientId = clientId.isEmpty ? value : clientId;
        return;
      }
      // `client_id:client_secret` typed as a single token.
      final int separator = value.indexOf(':');
      if (separator > 0) {
        assign(value.substring(0, separator));
        assign(value.substring(separator + 1));
        return;
      }
      clientId = clientId.isEmpty ? value : clientId;
    }

    for (final String token in tokens) {
      assign(token);
    }

    return GoogleOAuthCredentials(clientId: clientId, clientSecret: clientSecret);
  }

  static bool _looksLikeClientId(String value) {
    for (final String suffix in _idSuffixes) {
      if (value.endsWith(suffix)) {
        return true;
      }
    }
    return false;
  }
}
