import 'package:flutter_test/flutter_test.dart';
import 'package:acervo_hc/src/utils/google_oauth_credentials.dart';

void main() {
  group('GoogleOAuthCredentials.parse', () {
    test('reads Google installed-app client JSON', () {
      const String raw = '''
{
  "installed": {
    "client_id": "1234567890-abc.apps.googleusercontent.com",
    "project_id": "acervohc",
    "auth_uri": "https://accounts.google.com/o/oauth2/auth",
    "token_uri": "https://oauth2.googleapis.com/token",
    "client_secret": "GOCSPX-abc123",
    "redirect_uris": ["http://localhost"]
  }
}''';

      final GoogleOAuthCredentials credentials = GoogleOAuthCredentials.parse(raw);
      expect(credentials.clientId, '1234567890-abc.apps.googleusercontent.com');
      expect(credentials.clientSecret, 'GOCSPX-abc123');
      expect(credentials.isComplete, isTrue);
    });

    test('reads flat and web-layout JSON', () {
      final GoogleOAuthCredentials flat = GoogleOAuthCredentials.parse(
        '{"client_id":"id.apps.googleusercontent.com","client_secret":"GOCSPX-secret"}',
      );
      expect(flat.isComplete, isTrue);
      expect(flat.clientSecret, 'GOCSPX-secret');

      final GoogleOAuthCredentials web = GoogleOAuthCredentials.parse(
        '{"web":{"client_id":"web.apps.googleusercontent.com","client_secret":"GOCSPX-web"}}',
      );
      expect(web.clientId, 'web.apps.googleusercontent.com');
      expect(web.clientSecret, 'GOCSPX-web');
    });

    test('classifies a single client id or secret', () {
      final GoogleOAuthCredentials idOnly =
          GoogleOAuthCredentials.parse('1234567890-abc.apps.googleusercontent.com');
      expect(idOnly.hasClientId, isTrue);
      expect(idOnly.hasClientSecret, isFalse);

      final GoogleOAuthCredentials secretOnly = GoogleOAuthCredentials.parse('GOCSPX-onlysecret');
      expect(secretOnly.hasClientId, isFalse);
      expect(secretOnly.clientSecret, 'GOCSPX-onlysecret');
    });

    test('reads an id:secret pair and multiline input', () {
      final GoogleOAuthCredentials pair = GoogleOAuthCredentials.parse(
        '1234567890-abc.apps.googleusercontent.com:GOCSPX-abc123',
      );
      expect(pair.isComplete, isTrue);

      final GoogleOAuthCredentials multiline = GoogleOAuthCredentials.parse(
        '1234567890-abc.apps.googleusercontent.com\nGOCSPX-abc123',
      );
      expect(multiline.isComplete, isTrue);
    });

    test('returns empty credentials for blank or invalid input', () {
      expect(GoogleOAuthCredentials.parse('').isEmpty, isTrue);
      expect(GoogleOAuthCredentials.parse('   ').isEmpty, isTrue);
      expect(GoogleOAuthCredentials.parse('{invalid json').isEmpty, isTrue);
    });
  });
}
