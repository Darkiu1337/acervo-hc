/// Build-time configuration and endpoints for Google Drive (`appDataFolder`) sync.
///
/// Official releases can embed the credentials of a single "Desktop app" OAuth
/// client so every device can sign in without manual setup:
/// ```bash
/// flutter build ... \
///   --dart-define=GOOGLE_OAUTH_CLIENT_ID=... \
///   --dart-define=GOOGLE_OAUTH_CLIENT_SECRET=...
/// ```
/// The secret is mandatory: Google's token endpoint rejects the authorization
/// code exchange without it for Desktop clients, even when PKCE is used.
/// Users can also provide or override their own OAuth Desktop Client credentials
/// directly in Settings -> Cloud -> Google OAuth Credentials.
class GoogleSyncConfig {
  static const String defaultClientId = String.fromEnvironment(
    'GOOGLE_OAUTH_CLIENT_ID',
    defaultValue: '',
  );

  static const String defaultClientSecret = String.fromEnvironment(
    'GOOGLE_OAUTH_CLIENT_SECRET',
    defaultValue: '',
  );

  static const String authEndpoint = 'https://accounts.google.com/o/oauth2/v2/auth';
  static const String tokenEndpoint = 'https://oauth2.googleapis.com/token';
  static const String revokeEndpoint = 'https://oauth2.googleapis.com/revoke';
  static const String userInfoEndpoint = 'https://www.googleapis.com/oauth2/v3/userinfo';

  static const String driveFilesEndpoint = 'https://www.googleapis.com/drive/v3/files';
  static const String driveUploadEndpoint = 'https://www.googleapis.com/upload/drive/v3/files';

  static const List<String> scopes = <String>[
    'https://www.googleapis.com/auth/drive.appdata',
    'openid',
    'email',
    'profile',
  ];

  /// Gzip-compressed JSON snapshot stored in the user's hidden Drive `appDataFolder`.
  static const String syncFileName = 'acervo_hc_sync_v1.json.gz';

  /// Current schema version of the sync snapshot payload.
  static const int payloadSchemaVersion = 1;

  /// How long deletion tombstones are retained before pruning.
  static const Duration tombstoneRetention = Duration(days: 90);
}
