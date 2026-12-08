import 'dart:convert';

import 'package:get/get.dart';
import 'package:uuid/uuid.dart';
import 'package:acervo_hc/src/config/google_sync_config.dart';
import 'package:acervo_hc/src/enum/config_enum.dart';
import 'package:acervo_hc/src/service/jh_service.dart';
import 'package:acervo_hc/src/service/log.dart';

GoogleSyncSetting googleSyncSetting = GoogleSyncSetting();

enum GoogleSyncStatus {
  idle,
  signingIn,
  syncing,
  success,
  error,
}

/// Tombstone categories for deletions that must propagate across devices.
enum SyncTombstoneCategory {
  localFavorite,
  alreadyRead,
  history,
  blockRuleGroup,
  quickSearch,
  watchedBookmark,
}

/// Local-only configuration for Google Drive sync.
///
/// This bean is intentionally excluded from cloud sync payloads because it holds
/// device-local OAuth tokens, per-device ID, custom client credentials, and
/// local sync bookkeeping.
class GoogleSyncSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  // Account & OAuth state
  final RxnString email = RxnString();
  final RxnString displayName = RxnString();
  final RxnString photoUrl = RxnString();
  String? accessToken;
  String? refreshToken;
  DateTime? accessTokenExpiry;
  String deviceId = '';

  // Optional user-provided OAuth credentials (override build-time defaults)
  final RxString customClientId = ''.obs;
  final RxString customClientSecret = ''.obs;

  // Sync schedule preferences
  final RxBool autoSyncEnabled = true.obs;
  final RxBool syncOnStartup = true.obs;
  final RxInt autoSyncIntervalMinutes = 15.obs;

  // Category toggles (all enabled by default so "sync everything" works out of the box)
  final RxBool syncAppSettings = true.obs;
  final RxBool syncAccountsAndCookies = true.obs;
  final RxBool syncFavorites = true.obs;
  final RxBool syncAlreadyRead = true.obs;
  final RxBool syncReadProgress = true.obs;
  final RxBool syncHistory = true.obs;
  final RxBool syncWatchedProgress = true.obs;
  final RxBool syncSearchAndBlockRules = true.obs;

  // Sync status & bookkeeping
  final Rx<GoogleSyncStatus> status = GoogleSyncStatus.idle.obs;
  final Rxn<DateTime> lastSyncTime = Rxn<DateTime>();
  final RxnString lastSyncError = RxnString();
  final RxnInt remoteFileSizeBytes = RxnInt();
  String? remoteFileId;

  /// Per-section last local modification timestamp (epoch ms).
  Map<String, int> localUpdatedAtMs = <String, int>{};

  /// Deletion tombstones per category: `itemKey -> deletedAtMs`.
  Map<SyncTombstoneCategory, Map<String, int>> tombstones = <SyncTombstoneCategory, Map<String, int>>{
    for (final SyncTombstoneCategory category in SyncTombstoneCategory.values) category: <String, int>{},
  };

  bool get isSignedIn => (refreshToken != null && refreshToken!.isNotEmpty) && (email.value != null && email.value!.isNotEmpty);

  String get effectiveClientId {
    final String custom = customClientId.value.trim();
    return custom.isNotEmpty ? custom : GoogleSyncConfig.defaultClientId.trim();
  }

  String get effectiveClientSecret {
    final String customSecret = customClientSecret.value.trim();
    if (customSecret.isNotEmpty) {
      return customSecret;
    }
    // Never pair the built-in secret with a user-provided client ID: Google
    // rejects a mismatched id/secret pair as `invalid_client`.
    if (customClientId.value.trim().isNotEmpty) {
      return '';
    }
    return GoogleSyncConfig.defaultClientSecret.trim();
  }

  /// Google requires the `client_secret` for "Desktop app" OAuth clients even
  /// when PKCE is used, so a client ID alone cannot complete the token exchange.
  bool get hasClientId => effectiveClientId.isNotEmpty;

  bool get hasClientSecret => effectiveClientSecret.isNotEmpty;

  bool get hasOAuthCredentials => hasClientId && hasClientSecret;

  bool get hasBuildInCredentials =>
      GoogleSyncConfig.defaultClientId.trim().isNotEmpty &&
      GoogleSyncConfig.defaultClientSecret.trim().isNotEmpty;

  bool get hasCustomCredentials => customClientId.value.trim().isNotEmpty;

  @override
  ConfigEnum get configEnum => ConfigEnum.googleSyncSetting;

  @override
  void applyBeanConfig(String configString) {
    final Map<String, dynamic> map = Map<String, dynamic>.from(jsonDecode(configString) as Map);

    email.value = map['email'] as String?;
    displayName.value = map['displayName'] as String?;
    photoUrl.value = map['photoUrl'] as String?;
    accessToken = map['accessToken'] as String?;
    refreshToken = map['refreshToken'] as String?;
    final int? expiryMs = (map['accessTokenExpiryMs'] as num?)?.toInt();
    accessTokenExpiry = expiryMs != null ? DateTime.fromMillisecondsSinceEpoch(expiryMs) : null;
    deviceId = (map['deviceId'] as String?)?.trim() ?? '';

    customClientId.value = (map['customClientId'] as String?) ?? '';
    customClientSecret.value = (map['customClientSecret'] as String?) ?? '';

    autoSyncEnabled.value = (map['autoSyncEnabled'] as bool?) ?? true;
    syncOnStartup.value = (map['syncOnStartup'] as bool?) ?? true;
    autoSyncIntervalMinutes.value = ((map['autoSyncIntervalMinutes'] as num?)?.toInt() ?? 15).clamp(5, 1440);

    syncAppSettings.value = (map['syncAppSettings'] as bool?) ?? true;
    syncAccountsAndCookies.value = (map['syncAccountsAndCookies'] as bool?) ?? true;
    syncFavorites.value = (map['syncFavorites'] as bool?) ?? true;
    syncAlreadyRead.value = (map['syncAlreadyRead'] as bool?) ?? true;
    syncReadProgress.value = (map['syncReadProgress'] as bool?) ?? true;
    syncHistory.value = (map['syncHistory'] as bool?) ?? true;
    syncWatchedProgress.value = (map['syncWatchedProgress'] as bool?) ?? true;
    syncSearchAndBlockRules.value = (map['syncSearchAndBlockRules'] as bool?) ?? true;

    final int? lastSyncMs = (map['lastSyncTimeMs'] as num?)?.toInt();
    lastSyncTime.value = lastSyncMs != null ? DateTime.fromMillisecondsSinceEpoch(lastSyncMs) : null;
    remoteFileSizeBytes.value = (map['remoteFileSizeBytes'] as num?)?.toInt();
    remoteFileId = map['remoteFileId'] as String?;

    localUpdatedAtMs = <String, int>{};
    if (map['localUpdatedAtMs'] is Map) {
      (map['localUpdatedAtMs'] as Map).forEach((dynamic key, dynamic value) {
        if (value is num) {
          localUpdatedAtMs[key.toString()] = value.toInt();
        }
      });
    }

    for (final SyncTombstoneCategory category in SyncTombstoneCategory.values) {
      tombstones[category] = <String, int>{};
    }
    if (map['tombstones'] is Map) {
      final Map<dynamic, dynamic> rawTombstones = map['tombstones'] as Map;
      for (final SyncTombstoneCategory category in SyncTombstoneCategory.values) {
        final dynamic rawBucket = rawTombstones[category.name];
        if (rawBucket is Map) {
          rawBucket.forEach((dynamic key, dynamic value) {
            if (value is num) {
              tombstones[category]![key.toString()] = value.toInt();
            }
          });
        }
      }
    }
    pruneExpiredTombstones();
  }

  @override
  String toConfigString() {
    pruneExpiredTombstones();
    return jsonEncode(<String, dynamic>{
      'email': email.value,
      'displayName': displayName.value,
      'photoUrl': photoUrl.value,
      'accessToken': accessToken,
      'refreshToken': refreshToken,
      'accessTokenExpiryMs': accessTokenExpiry?.millisecondsSinceEpoch,
      'deviceId': deviceId,
      'customClientId': customClientId.value,
      'customClientSecret': customClientSecret.value,
      'autoSyncEnabled': autoSyncEnabled.value,
      'syncOnStartup': syncOnStartup.value,
      'autoSyncIntervalMinutes': autoSyncIntervalMinutes.value,
      'syncAppSettings': syncAppSettings.value,
      'syncAccountsAndCookies': syncAccountsAndCookies.value,
      'syncFavorites': syncFavorites.value,
      'syncAlreadyRead': syncAlreadyRead.value,
      'syncReadProgress': syncReadProgress.value,
      'syncHistory': syncHistory.value,
      'syncWatchedProgress': syncWatchedProgress.value,
      'syncSearchAndBlockRules': syncSearchAndBlockRules.value,
      'lastSyncTimeMs': lastSyncTime.value?.millisecondsSinceEpoch,
      'remoteFileSizeBytes': remoteFileSizeBytes.value,
      'remoteFileId': remoteFileId,
      'localUpdatedAtMs': localUpdatedAtMs,
      'tombstones': <String, Map<String, int>>{
        for (final SyncTombstoneCategory category in SyncTombstoneCategory.values)
          category.name: tombstones[category] ?? <String, int>{},
      },
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {
    if (deviceId.isEmpty) {
      deviceId = const Uuid().v4();
      saveBeanConfig();
    }
  }

  Future<void> saveAuthSession({
    required String email,
    String? displayName,
    String? photoUrl,
    required String accessToken,
    required String refreshToken,
    required DateTime accessTokenExpiry,
  }) async {
    log.info('GoogleSyncSetting.saveAuthSession: $email');
    if (deviceId.isEmpty) {
      deviceId = const Uuid().v4();
    }
    this.email.value = email;
    this.displayName.value = displayName;
    this.photoUrl.value = photoUrl;
    this.accessToken = accessToken;
    this.refreshToken = refreshToken;
    this.accessTokenExpiry = accessTokenExpiry;
    lastSyncError.value = null;
    await saveBeanConfig();
  }

  Future<void> updateAccessToken({
    required String accessToken,
    required DateTime accessTokenExpiry,
    String? refreshToken,
  }) async {
    this.accessToken = accessToken;
    this.accessTokenExpiry = accessTokenExpiry;
    if (refreshToken != null && refreshToken.isNotEmpty) {
      this.refreshToken = refreshToken;
    }
    await saveBeanConfig();
  }

  Future<void> clearAuthSession() async {
    log.info('GoogleSyncSetting.clearAuthSession');
    email.value = null;
    displayName.value = null;
    photoUrl.value = null;
    accessToken = null;
    refreshToken = null;
    accessTokenExpiry = null;
    remoteFileId = null;
    remoteFileSizeBytes.value = null;
    lastSyncTime.value = null;
    lastSyncError.value = null;
    status.value = GoogleSyncStatus.idle;
    await saveBeanConfig();
  }

  Future<void> saveCustomOAuthCredentials({
    required String clientId,
    required String clientSecret,
  }) async {
    customClientId.value = clientId.trim();
    customClientSecret.value = clientSecret.trim();
    await saveBeanConfig();
  }

  Future<void> saveAutoSyncEnabled(bool value) async {
    autoSyncEnabled.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSyncOnStartup(bool value) async {
    syncOnStartup.value = value;
    await saveBeanConfig();
  }

  Future<void> saveAutoSyncIntervalMinutes(int minutes) async {
    autoSyncIntervalMinutes.value = minutes.clamp(5, 1440);
    await saveBeanConfig();
  }

  Future<void> saveSyncAppSettings(bool value) async {
    syncAppSettings.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSyncAccountsAndCookies(bool value) async {
    syncAccountsAndCookies.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSyncFavorites(bool value) async {
    syncFavorites.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSyncAlreadyRead(bool value) async {
    syncAlreadyRead.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSyncReadProgress(bool value) async {
    syncReadProgress.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSyncHistory(bool value) async {
    syncHistory.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSyncWatchedProgress(bool value) async {
    syncWatchedProgress.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSyncSearchAndBlockRules(bool value) async {
    syncSearchAndBlockRules.value = value;
    await saveBeanConfig();
  }

  void markLocalSectionUpdated(String sectionKey, [int? timestampMs]) {
    localUpdatedAtMs[sectionKey] = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
  }

  void recordTombstone(SyncTombstoneCategory category, String key, [int? timestampMs]) {
    tombstones[category]![key] = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
  }

  void clearTombstone(SyncTombstoneCategory category, String key) {
    tombstones[category]?.remove(key);
  }

  Map<String, int> getTombstones(SyncTombstoneCategory category) {
    return Map<String, int>.from(tombstones[category] ?? const <String, int>{});
  }

  void replaceTombstones(SyncTombstoneCategory category, Map<String, int> next) {
    tombstones[category] = Map<String, int>.from(next);
  }

  void pruneExpiredTombstones([int? nowMs]) {
    final int cutoff = (nowMs ?? DateTime.now().millisecondsSinceEpoch) - GoogleSyncConfig.tombstoneRetention.inMilliseconds;
    for (final SyncTombstoneCategory category in SyncTombstoneCategory.values) {
      tombstones[category]?.removeWhere((_, int ts) => ts < cutoff);
    }
  }
}
