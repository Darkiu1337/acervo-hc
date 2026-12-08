import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart' hide Value;
import 'package:acervo_hc/src/config/google_sync_config.dart';
import 'package:acervo_hc/src/config/theme_config.dart';
import 'package:acervo_hc/src/database/dao/gallery_history_dao.dart';
import 'package:acervo_hc/src/database/database.dart';
import 'package:acervo_hc/src/enum/config_enum.dart';
import 'package:acervo_hc/src/extension/get_logic_extension.dart';
import 'package:acervo_hc/src/model/gallery.dart';
import 'package:acervo_hc/src/model/gallery_history_model.dart';
import 'package:acervo_hc/src/model/google_sync_payload.dart';
import 'package:acervo_hc/src/network/eh_request.dart';
import 'package:acervo_hc/src/network/google_auth_client.dart';
import 'package:acervo_hc/src/network/google_drive_client.dart';
import 'package:acervo_hc/src/service/already_read_service.dart';
import 'package:acervo_hc/src/service/built_in_blocked_user_service.dart';
import 'package:acervo_hc/src/service/google_sync_merger.dart';
import 'package:acervo_hc/src/service/history_service.dart';
import 'package:acervo_hc/src/service/jh_service.dart';
import 'package:acervo_hc/src/service/local_block_rule_service.dart';
import 'package:acervo_hc/src/service/local_config_service.dart';
import 'package:acervo_hc/src/service/local_favorite_service.dart';
import 'package:acervo_hc/src/service/log.dart';
import 'package:acervo_hc/src/service/quick_search_service.dart';
import 'package:acervo_hc/src/service/read_progress_service.dart';
import 'package:acervo_hc/src/service/search_history_service.dart';
import 'package:acervo_hc/src/service/storage_service.dart';
import 'package:acervo_hc/src/service/watched_progress_service.dart';
import 'package:acervo_hc/src/service/xlecx_catalog_service.dart';
import 'package:acervo_hc/src/service/xlecx_session_service.dart';
import 'package:acervo_hc/src/setting/advanced_setting.dart';
import 'package:acervo_hc/src/setting/archive_bot_setting.dart';
import 'package:acervo_hc/src/setting/download_setting.dart';
import 'package:acervo_hc/src/setting/eh_setting.dart';
import 'package:acervo_hc/src/setting/favorite_setting.dart';
import 'package:acervo_hc/src/setting/google_sync_setting.dart';
import 'package:acervo_hc/src/setting/keyboard_shortcut_setting.dart';
import 'package:acervo_hc/src/setting/mouse_setting.dart';
import 'package:acervo_hc/src/setting/network_setting.dart';
import 'package:acervo_hc/src/setting/performance_setting.dart';
import 'package:acervo_hc/src/setting/preference_setting.dart';
import 'package:acervo_hc/src/setting/read_setting.dart';
import 'package:acervo_hc/src/setting/security_setting.dart';
import 'package:acervo_hc/src/setting/site_setting.dart';
import 'package:acervo_hc/src/setting/style_setting.dart';
import 'package:acervo_hc/src/setting/user_setting.dart';
import 'package:acervo_hc/src/widget/app_manager.dart';

GoogleSyncService googleSyncService = GoogleSyncService();

class GoogleSyncOperationResult {
  final bool success;
  final String? errorMessage;
  final bool uploaded;
  final bool appliedRemote;

  const GoogleSyncOperationResult({
    required this.success,
    this.errorMessage,
    this.uploaded = false,
    this.appliedRemote = false,
  });
}

/// Orchestrates Google OAuth 2.0 login and automatic/manual synchronization
/// of all user data via Google Drive's private `appDataFolder`.
class GoogleSyncService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const Duration _debounceDelay = Duration(seconds: 15);
  static const Duration _startupDelay = Duration(seconds: 3);
  static const Duration _resumeMinGap = Duration(minutes: 5);
  static const String _subKeySeparator = '::';

  /// Single-value `local_config` entries included in the App Settings category.
  static const List<ConfigEnum> _syncedSingleSettings = <ConfigEnum>[
    ConfigEnum.styleSetting,
    ConfigEnum.readSetting,
    ConfigEnum.preferenceSetting,
    ConfigEnum.networkSetting,
    ConfigEnum.EHSetting,
    ConfigEnum.siteSetting,
    ConfigEnum.mouseSetting,
    ConfigEnum.performanceSetting,
    ConfigEnum.advancedSetting,
    ConfigEnum.downloadSetting,
    ConfigEnum.archiveBotSetting,
    ConfigEnum.keyboardShortcutSetting,
    ConfigEnum.securitySetting,
    ConfigEnum.downloadPageBodyType,
    ConfigEnum.displayArchiveGroups,
    ConfigEnum.displayGalleryGroups,
    ConfigEnum.enableSearchHistoryTranslation,
    ConfigEnum.displayBlockingRulesGroup,
  ];

  /// Multi-subkey `local_config` entries included in the App Settings category.
  static const List<ConfigEnum> _syncedMultiSubKeySettings = <ConfigEnum>[
    ConfigEnum.searchConfig,
    ConfigEnum.galleryNeuralMode,
  ];

  final GoogleAuthClient _authClient = GoogleAuthClient();
  final GoogleDriveClient _driveClient = GoogleDriveClient();

  bool _isApplyingRemote = false;
  bool _syncInFlight = false;
  bool _pendingSyncAfterCurrent = false;
  bool _hasUnsyncedLocalChanges = false;
  Timer? _debounceTimer;
  Timer? _periodicTimer;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies
    ..addAll(<JHLifeCircleBean>[
      localConfigService,
      storageService,
      googleSyncSetting,
      ehRequest,
      historyService,
      localBlockRuleService,
      quickSearchService,
      searchHistoryService,
      readProgressService,
      styleSetting,
      preferenceSetting,
      readSetting,
      downloadSetting,
      networkSetting,
      ehSetting,
      siteSetting,
      mouseSetting,
      performanceSetting,
      advancedSetting,
      archiveBotSetting,
      keyboardShortcutSetting,
      securitySetting,
      userSetting,
      favoriteSetting,
      builtInBlockedUserService,
    ]);

  @override
  Future<void> doInitBean() async {
    _attachLocalChangeListeners();
  }

  @override
  Future<void> doAfterBeanReady() async {
    AppManager.registerDidChangeAppLifecycleStateCallback(_onAppLifecycleStateChanged);

    ever(googleSyncSetting.autoSyncEnabled, (_) => _reschedulePeriodicTimer());
    ever(googleSyncSetting.autoSyncIntervalMinutes, (_) => _reschedulePeriodicTimer());
    ever(googleSyncSetting.email, (_) => _reschedulePeriodicTimer());

    _reschedulePeriodicTimer();

    if (googleSyncSetting.isSignedIn &&
        googleSyncSetting.autoSyncEnabled.isTrue &&
        googleSyncSetting.syncOnStartup.isTrue) {
      Future<void>.delayed(_startupDelay, () {
        if (googleSyncSetting.isSignedIn && googleSyncSetting.autoSyncEnabled.isTrue) {
          unawaited(syncNow(silent: true));
        }
      });
    }
  }

  bool get isBusy =>
      googleSyncSetting.status.value == GoogleSyncStatus.signingIn ||
      googleSyncSetting.status.value == GoogleSyncStatus.syncing;

  GoogleSyncCategories get currentCategories => GoogleSyncCategories(
        appSettings: googleSyncSetting.syncAppSettings.value,
        accountsAndCookies: googleSyncSetting.syncAccountsAndCookies.value,
        favorites: googleSyncSetting.syncFavorites.value,
        alreadyRead: googleSyncSetting.syncAlreadyRead.value,
        readProgress: googleSyncSetting.syncReadProgress.value,
        history: googleSyncSetting.syncHistory.value,
        watchedProgress: googleSyncSetting.syncWatchedProgress.value,
        searchAndBlockRules: googleSyncSetting.syncSearchAndBlockRules.value,
      );

  /// Signs in with Google OAuth 2.0 + PKCE and runs an initial smart sync.
  Future<GoogleSyncOperationResult> signIn() async {
    if (!googleSyncSetting.hasClientId) {
      final String msg = 'googleSyncMissingCredentials'.tr;
      googleSyncSetting.lastSyncError.value = msg;
      googleSyncSetting.status.value = GoogleSyncStatus.error;
      return GoogleSyncOperationResult(success: false, errorMessage: msg);
    }
    if (!googleSyncSetting.hasClientSecret) {
      final String msg = 'googleSyncClientSecretRequired'.tr;
      googleSyncSetting.lastSyncError.value = msg;
      googleSyncSetting.status.value = GoogleSyncStatus.error;
      return GoogleSyncOperationResult(success: false, errorMessage: msg);
    }

    googleSyncSetting.status.value = GoogleSyncStatus.signingIn;
    googleSyncSetting.lastSyncError.value = null;

    try {
      final GoogleAuthResult auth = await _authClient.signIn(
        clientId: googleSyncSetting.effectiveClientId,
        clientSecret: googleSyncSetting.effectiveClientSecret,
      );

      await googleSyncSetting.saveAuthSession(
        email: auth.email,
        displayName: auth.displayName,
        photoUrl: auth.photoUrl,
        accessToken: auth.accessToken,
        refreshToken: auth.refreshToken,
        accessTokenExpiry: auth.accessTokenExpiry,
      );

      _reschedulePeriodicTimer();
      return await syncNow();
    } on GoogleAuthException catch (e) {
      log.warning('Google sign-in failed: $e');
      if (e.isCancelled) {
        googleSyncSetting.status.value = GoogleSyncStatus.idle;
        return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncAuthCancelled'.tr);
      }
      final String message = _describeAuthError(e);
      googleSyncSetting.lastSyncError.value = message;
      googleSyncSetting.status.value = GoogleSyncStatus.error;
      return GoogleSyncOperationResult(success: false, errorMessage: message);
    } catch (e, s) {
      log.error('Google sign-in unexpected error', e, s);
      googleSyncSetting.lastSyncError.value = e.toString();
      googleSyncSetting.status.value = GoogleSyncStatus.error;
      return GoogleSyncOperationResult(success: false, errorMessage: e.toString());
    }
  }

  /// Cancels an in-flight OAuth browser login.
  Future<void> cancelSignIn() async {
    await _authClient.cancelPendingSignIn();
    if (googleSyncSetting.status.value == GoogleSyncStatus.signingIn) {
      googleSyncSetting.status.value = GoogleSyncStatus.idle;
    }
  }

  /// Disconnects Google account and stops automatic syncing.
  Future<void> signOut() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _periodicTimer?.cancel();
    _periodicTimer = null;
    _hasUnsyncedLocalChanges = false;
    _pendingSyncAfterCurrent = false;

    final String? tokenToRevoke = googleSyncSetting.refreshToken ?? googleSyncSetting.accessToken;
    await googleSyncSetting.clearAuthSession();
    if (tokenToRevoke != null && tokenToRevoke.isNotEmpty) {
      unawaited(_authClient.revokeToken(tokenToRevoke));
    }
  }

  /// Two-way smart merge sync with Google Drive `appDataFolder`.
  Future<GoogleSyncOperationResult> syncNow({bool silent = false}) async {
    if (!googleSyncSetting.isSignedIn) {
      return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncNotSignedIn'.tr);
    }
    if (!currentCategories.hasAnyEnabled) {
      return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncNoCategorySelected'.tr);
    }
    if (_syncInFlight) {
      _pendingSyncAfterCurrent = true;
      return const GoogleSyncOperationResult(success: true);
    }

    _syncInFlight = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    googleSyncSetting.status.value = GoogleSyncStatus.syncing;
    if (!silent) {
      googleSyncSetting.lastSyncError.value = null;
    }

    try {
      final GoogleSyncCategories categories = currentCategories;
      final ({GoogleDriveFileMeta? meta, GoogleSyncPayload? payload}) remote = await _fetchRemoteSnapshot();
      final GoogleSyncPayload local = await collectLocalSnapshot();

      bool uploaded = false;
      bool appliedRemote = false;

      if (remote.payload == null) {
        final GoogleDriveFileMeta savedMeta = await _uploadSnapshot(local, existingFileId: remote.meta?.id);
        _recordSyncSuccess(savedMeta);
        uploaded = true;
      } else {
        final GoogleSyncPayload merged = GoogleSyncMerger.merge(
          local: local,
          remote: remote.payload!,
          enabled: categories,
          deviceId: googleSyncSetting.deviceId,
        );

        final bool localChanged = !GoogleSyncMerger.contentEquals(local, merged);
        final bool remoteChanged = !GoogleSyncMerger.contentEquals(remote.payload!, merged);

        if (localChanged) {
          await _applySnapshotLocally(merged, categories: categories, overwriteAll: false);
          appliedRemote = true;
        }

        if (remoteChanged || remote.meta == null) {
          final GoogleDriveFileMeta savedMeta = await _uploadSnapshot(merged, existingFileId: remote.meta?.id);
          _recordSyncSuccess(savedMeta);
          uploaded = true;
        } else {
          _recordSyncSuccess(remote.meta!);
        }
      }

      _hasUnsyncedLocalChanges = false;
      await googleSyncSetting.saveBeanConfig();
      return GoogleSyncOperationResult(
        success: true,
        uploaded: uploaded,
        appliedRemote: appliedRemote,
      );
    } catch (e, s) {
      return _handleSyncError(e, s);
    } finally {
      _syncInFlight = false;
      if (_pendingSyncAfterCurrent) {
        _pendingSyncAfterCurrent = false;
        _scheduleDebouncedSync();
      }
    }
  }

  /// Overwrites the cloud snapshot with this device's current local data.
  Future<GoogleSyncOperationResult> forceUpload() async {
    if (!googleSyncSetting.isSignedIn) {
      return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncNotSignedIn'.tr);
    }
    if (_syncInFlight) {
      return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncBusy'.tr);
    }

    _syncInFlight = true;
    _debounceTimer?.cancel();
    googleSyncSetting.status.value = GoogleSyncStatus.syncing;
    googleSyncSetting.lastSyncError.value = null;

    try {
      final GoogleSyncCategories categories = currentCategories;
      final ({GoogleDriveFileMeta? meta, GoogleSyncPayload? payload}) remote = await _fetchRemoteSnapshot();
      final GoogleSyncPayload local = await collectLocalSnapshot();

      final GoogleSyncPayload toUpload = _composeOverwriteUpload(
        local: local,
        remote: remote.payload,
        categories: categories,
      );

      final GoogleDriveFileMeta savedMeta = await _uploadSnapshot(toUpload, existingFileId: remote.meta?.id);
      _recordSyncSuccess(savedMeta);
      _hasUnsyncedLocalChanges = false;
      await googleSyncSetting.saveBeanConfig();
      return const GoogleSyncOperationResult(success: true, uploaded: true);
    } catch (e, s) {
      return _handleSyncError(e, s);
    } finally {
      _syncInFlight = false;
    }
  }

  /// Downloads the cloud snapshot and overwrites this device's local data
  /// (preserving device-local filesystem paths, layout mode, and sync auth).
  Future<GoogleSyncOperationResult> forceDownload() async {
    if (!googleSyncSetting.isSignedIn) {
      return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncNotSignedIn'.tr);
    }
    if (_syncInFlight) {
      return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncBusy'.tr);
    }

    _syncInFlight = true;
    _debounceTimer?.cancel();
    googleSyncSetting.status.value = GoogleSyncStatus.syncing;
    googleSyncSetting.lastSyncError.value = null;

    try {
      final ({GoogleDriveFileMeta? meta, GoogleSyncPayload? payload}) remote = await _fetchRemoteSnapshot();
      if (remote.payload == null || remote.meta == null) {
        final String msg = 'googleSyncNoRemoteBackup'.tr;
        googleSyncSetting.lastSyncError.value = msg;
        googleSyncSetting.status.value = GoogleSyncStatus.error;
        return GoogleSyncOperationResult(success: false, errorMessage: msg);
      }

      await _applySnapshotLocally(remote.payload!, categories: currentCategories, overwriteAll: true);
      _recordSyncSuccess(remote.meta!);
      _hasUnsyncedLocalChanges = false;
      await googleSyncSetting.saveBeanConfig();
      return const GoogleSyncOperationResult(success: true, appliedRemote: true);
    } catch (e, s) {
      return _handleSyncError(e, s);
    } finally {
      _syncInFlight = false;
    }
  }

  /// Permanently deletes the sync backup file from Google Drive `appDataFolder`.
  Future<GoogleSyncOperationResult> deleteCloudBackup() async {
    if (!googleSyncSetting.isSignedIn) {
      return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncNotSignedIn'.tr);
    }
    if (_syncInFlight) {
      return GoogleSyncOperationResult(success: false, errorMessage: 'googleSyncBusy'.tr);
    }

    _syncInFlight = true;
    googleSyncSetting.status.value = GoogleSyncStatus.syncing;
    googleSyncSetting.lastSyncError.value = null;

    try {
      await _withValidAccessToken<void>((String token) async {
        final List<GoogleDriveFileMeta> files = await _driveClient.listSyncFiles(
          accessToken: token,
          fileName: GoogleSyncConfig.syncFileName,
        );
        for (final GoogleDriveFileMeta file in files) {
          await _driveClient.deleteFile(accessToken: token, fileId: file.id);
        }
      });

      googleSyncSetting.remoteFileId = null;
      googleSyncSetting.remoteFileSizeBytes.value = null;
      googleSyncSetting.status.value = GoogleSyncStatus.idle;
      await googleSyncSetting.saveBeanConfig();
      return const GoogleSyncOperationResult(success: true);
    } catch (e, s) {
      return _handleSyncError(e, s);
    } finally {
      _syncInFlight = false;
    }
  }

  /// Collects a full normalized snapshot of all syncable data on this device.
  Future<GoogleSyncPayload> collectLocalSnapshot() async {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    googleSyncSetting.pruneExpiredTombstones(nowMs);

    // 1. App settings (excluding device-local fields)
    final Map<String, SyncTimestampedValue> appSettings = <String, SyncTimestampedValue>{};
    for (final ConfigEnum configEnum in _syncedSingleSettings) {
      final LocalConfig? row = await localConfigService.readWithMeta(configKey: configEnum);
      if (row != null && row.value.isNotEmpty) {
        final String sanitized = GoogleSyncMerger.stripDeviceLocalFields(configEnum.key, row.value);
        appSettings[configEnum.key] = SyncTimestampedValue(
          updatedAtMs: _parseUtimeMs(row.utime, fallback: googleSyncSetting.localUpdatedAtMs[configEnum.key] ?? 0),
          value: sanitized,
        );
      }
    }
    for (final ConfigEnum configEnum in _syncedMultiSubKeySettings) {
      final List<LocalConfig> rows = await localConfigService.readWithAllSubKeys(configKey: configEnum);
      for (final LocalConfig row in rows) {
        if (row.value.isNotEmpty) {
          final String compositeKey = '${configEnum.key}$_subKeySeparator${row.subConfigKey}';
          appSettings[compositeKey] = SyncTimestampedValue(
            updatedAtMs: _parseUtimeMs(row.utime, fallback: googleSyncSetting.localUpdatedAtMs[compositeKey] ?? 0),
            value: row.value,
          );
        }
      }
    }

    // 2. Accounts & cookies
    final LocalConfig? userRow = await localConfigService.readWithMeta(configKey: ConfigEnum.userSetting);
    final LocalConfig? cookieRow = await localConfigService.readWithMeta(configKey: ConfigEnum.ehCookie);
    final int ehUpdatedAtMs = <int>[
      _parseUtimeMs(userRow?.utime),
      _parseUtimeMs(cookieRow?.utime),
      googleSyncSetting.localUpdatedAtMs['ehAccount'] ?? 0,
    ].max;
    final SyncEhAccount ehAccount = SyncEhAccount(
      updatedAtMs: ehUpdatedAtMs,
      userSettingJson: userRow?.value,
      cookiesJson: cookieRow?.value,
    );

    final SyncXlecxAccount xlecxAccount = SyncXlecxAccount(
      updatedAtMs: googleSyncSetting.localUpdatedAtMs['xlecxAccount'] ?? 0,
      phpsessid: xlecxSessionService.phpsessid,
      dleUserId: xlecxSessionService.dleUserId,
      dlePassword: xlecxSessionService.dlePassword,
      username: xlecxSessionService.username,
    );

    // 3. Favorites (local favorites + E-H favorite metadata)
    localFavoriteService.ensureRestored();
    final List<Map<String, dynamic>> localFavJson = localFavoriteService.favorites
        .map((Gallery g) => Map<String, dynamic>.from(jsonDecode(jsonEncode(g.toJson())) as Map))
        .toList();
    final SyncCollectionSection localFavorites = SyncCollectionSection(
      updatedAtMs: googleSyncSetting.localUpdatedAtMs['localFavorites'] ??
          (localFavJson.isNotEmpty ? nowMs : 0),
      items: localFavJson,
      deletedIds: googleSyncSetting.getTombstones(SyncTombstoneCategory.localFavorite),
    );

    final LocalConfig? favMetaRow = await localConfigService.readWithMeta(configKey: ConfigEnum.favoriteSetting);
    final SyncTimestampedValue? ehFavoriteMeta = (favMetaRow != null && favMetaRow.value.isNotEmpty)
        ? SyncTimestampedValue(
            updatedAtMs: _parseUtimeMs(favMetaRow.utime),
            value: favMetaRow.value,
          )
        : null;

    // 4. Already Read
    alreadyReadService.ensureRestored();
    final List<Map<String, dynamic>> alreadyReadJson = alreadyReadService.galleries
        .map((GalleryHistoryModel m) => Map<String, dynamic>.from(jsonDecode(jsonEncode(m.toJson())) as Map))
        .toList();
    final SyncCollectionSection alreadyRead = SyncCollectionSection(
      updatedAtMs: googleSyncSetting.localUpdatedAtMs['alreadyRead'] ??
          (alreadyReadJson.isNotEmpty ? nowMs : 0),
      items: alreadyReadJson,
      deletedIds: googleSyncSetting.getTombstones(SyncTombstoneCategory.alreadyRead),
    );

    // 5. Read Progress
    final List<LocalConfig> readProgressRows =
        await localConfigService.readWithAllSubKeys(configKey: ConfigEnum.readIndexRecord);
    final Map<String, SyncReadProgressEntry> readProgress = <String, SyncReadProgressEntry>{};
    for (final LocalConfig row in readProgressRows) {
      readProgress[row.subConfigKey] = SyncReadProgressEntry(
        value: row.value,
        updatedAtMs: _parseUtimeMs(row.utime),
      );
    }

    // 6. Gallery History
    final List<GalleryHistoryV2Data> historyRows = await historyService.getLatest10000RawHistory();
    final SyncHistorySection history = SyncHistorySection(
      updatedAtMs: googleSyncSetting.localUpdatedAtMs['history'] ??
          (historyRows.isNotEmpty ? _parseUtimeMs(historyRows.first.lastReadTime) : 0),
      items: historyRows
          .map((GalleryHistoryV2Data e) => SyncHistoryEntry(
                gid: e.gid,
                jsonBody: e.jsonBody,
                lastReadTime: e.lastReadTime,
              ))
          .toList(),
      deletedIds: googleSyncSetting.getTombstones(SyncTombstoneCategory.history),
    );

    // 7. Watched Progress
    await watchedProgressService.ensureLoaded();
    final LocalConfig? watchedRow = await localConfigService.readWithMeta(
      configKey: ConfigEnum.watchedProgress,
      subConfigKey: 'state',
    );
    final SyncWatchedSection watchedProgress = SyncWatchedSection(
      updatedAtMs: _parseUtimeMs(
        watchedRow?.utime,
        fallback: googleSyncSetting.localUpdatedAtMs['watchedProgress'] ?? 0,
      ),
      seenGids: watchedProgressService.seenGids.toList(),
      bookmarks: watchedProgressService.bookmarks.map((WatchedBookmark b) => b.toJson()).toList(),
      lastAnchor: watchedProgressService.lastAnchor?.toJson(),
      deletedBookmarkIds: googleSyncSetting.getTombstones(SyncTombstoneCategory.watchedBookmark),
    );

    // 8. Search & Block Rules
    final LocalConfig? quickSearchRow = await localConfigService.readWithMeta(configKey: ConfigEnum.quickSearch);
    Map<String, dynamic> quickSearchEntries = <String, dynamic>{};
    if (quickSearchRow != null && quickSearchRow.value.isNotEmpty) {
      try {
        quickSearchEntries = Map<String, dynamic>.from(jsonDecode(quickSearchRow.value) as Map);
      } catch (_) {}
    }
    final SyncQuickSearchSection quickSearch = SyncQuickSearchSection(
      updatedAtMs: _parseUtimeMs(
        quickSearchRow?.utime,
        fallback: googleSyncSetting.localUpdatedAtMs['quickSearch'] ?? 0,
      ),
      entries: quickSearchEntries,
      deletedNames: googleSyncSetting.getTombstones(SyncTombstoneCategory.quickSearch),
    );

    final LocalConfig? searchHistoryRow = await localConfigService.readWithMeta(configKey: ConfigEnum.searchHistory);
    List<String> searchHistoryItems = <String>[];
    if (searchHistoryRow != null && searchHistoryRow.value.isNotEmpty) {
      try {
        searchHistoryItems = (jsonDecode(searchHistoryRow.value) as List).map((dynamic e) => e.toString()).toList();
      } catch (_) {}
    }
    final SyncStringListSection searchHistory = SyncStringListSection(
      updatedAtMs: _parseUtimeMs(
        searchHistoryRow?.utime,
        fallback: googleSyncSetting.localUpdatedAtMs['searchHistory'] ?? 0,
      ),
      items: searchHistoryItems,
    );

    final List<String> xlecxSearches = xlecxCatalogService.readRecentSearches();
    final SyncStringListSection xlecxRecentSearches = SyncStringListSection(
      updatedAtMs: googleSyncSetting.localUpdatedAtMs['xlecxRecentSearches'] ??
          (xlecxSearches.isNotEmpty ? nowMs : 0),
      items: xlecxSearches,
    );

    final List<LocalBlockRule> allRules = await localBlockRuleService.getBlockRules();
    final Map<String, List<Map<String, dynamic>>> groupedRules = <String, List<Map<String, dynamic>>>{};
    for (final LocalBlockRule rule in allRules) {
      final String groupId = rule.groupId ?? '';
      if (groupId.isEmpty) {
        continue;
      }
      final Map<String, dynamic> ruleJson = rule.toJson()..remove('id');
      (groupedRules[groupId] ??= <Map<String, dynamic>>[]).add(ruleJson);
    }
    final SyncBlockRulesSection blockRules = SyncBlockRulesSection(
      updatedAtMs: googleSyncSetting.localUpdatedAtMs['blockRules'] ??
          (groupedRules.isNotEmpty ? nowMs : 0),
      groups: groupedRules,
      deletedGroupIds: googleSyncSetting.getTombstones(SyncTombstoneCategory.blockRuleGroup),
    );

    final LocalConfig? builtInBlockedRow =
        await localConfigService.readWithMeta(configKey: ConfigEnum.builtInBlockedUser);
    final SyncTimestampedValue? builtInBlockedUser = (builtInBlockedRow != null && builtInBlockedRow.value.isNotEmpty)
        ? SyncTimestampedValue(
            updatedAtMs: _parseUtimeMs(builtInBlockedRow.utime),
            value: builtInBlockedRow.value,
          )
        : null;

    return GoogleSyncPayload(
      schemaVersion: GoogleSyncConfig.payloadSchemaVersion,
      updatedAtMs: nowMs,
      sourceDeviceId: googleSyncSetting.deviceId,
      appSettings: appSettings,
      ehAccount: ehAccount,
      xlecxAccount: xlecxAccount,
      localFavorites: localFavorites,
      ehFavoriteMeta: ehFavoriteMeta,
      alreadyRead: alreadyRead,
      readProgress: readProgress,
      history: history,
      watchedProgress: watchedProgress,
      quickSearch: quickSearch,
      searchHistory: searchHistory,
      xlecxRecentSearches: xlecxRecentSearches,
      blockRules: blockRules,
      builtInBlockedUser: builtInBlockedUser,
    );
  }

  Future<void> _applySnapshotLocally(
    GoogleSyncPayload payload, {
    required GoogleSyncCategories categories,
    required bool overwriteAll,
  }) async {
    _isApplyingRemote = true;
    try {
      // 1. App settings
      if (categories.appSettings) {
        await _applyAppSettings(payload.appSettings);
      }

      // 2. Accounts & Cookies
      if (categories.accountsAndCookies) {
        await _applyAccounts(payload.ehAccount, payload.xlecxAccount);
      }

      // 3. Favorites
      if (categories.favorites) {
        if (payload.localFavorites != null) {
          final List<Gallery> parsed = <Gallery>[];
          for (final Map<String, dynamic> item in payload.localFavorites!.items) {
            try {
              parsed.add(Gallery.fromJson(item));
            } catch (e) {
              log.warning('GoogleSync: skip invalid local favorite entry: $e');
            }
          }
          await localFavoriteService.replaceAll(parsed);
          googleSyncSetting.markLocalSectionUpdated('localFavorites', payload.localFavorites!.updatedAtMs);
          googleSyncSetting.replaceTombstones(
            SyncTombstoneCategory.localFavorite,
            payload.localFavorites!.deletedIds,
          );
        }

        if (payload.ehFavoriteMeta != null && payload.ehFavoriteMeta!.value.isNotEmpty) {
          await localConfigService.write(
            configKey: ConfigEnum.favoriteSetting,
            value: payload.ehFavoriteMeta!.value,
          );
          await favoriteSetting.refreshBean();
        }
      }

      // 4. Already Read
      if (categories.alreadyRead && payload.alreadyRead != null) {
        final List<GalleryHistoryModel> parsed = <GalleryHistoryModel>[];
        for (final Map<String, dynamic> item in payload.alreadyRead!.items) {
          try {
            parsed.add(GalleryHistoryModel.fromJson(item));
          } catch (e) {
            log.warning('GoogleSync: skip invalid already-read entry: $e');
          }
        }
        await alreadyReadService.replaceAll(parsed);
        googleSyncSetting.markLocalSectionUpdated('alreadyRead', payload.alreadyRead!.updatedAtMs);
        googleSyncSetting.replaceTombstones(
          SyncTombstoneCategory.alreadyRead,
          payload.alreadyRead!.deletedIds,
        );
      }

      // 5. Read Progress
      if (categories.readProgress && payload.readProgress.isNotEmpty) {
        final List<LocalConfigCompanion> companions = <LocalConfigCompanion>[];
        final Map<String, int> cacheUpdates = <String, int>{};
        payload.readProgress.forEach((String subKey, SyncReadProgressEntry entry) {
          final String utimeStr = entry.updatedAtMs > 0
              ? DateTime.fromMillisecondsSinceEpoch(entry.updatedAtMs).toString()
              : DateTime.now().toString();
          companions.add(LocalConfigCompanion(
            configKey: Value(ConfigEnum.readIndexRecord.key),
            subConfigKey: Value(subKey),
            value: Value(entry.value),
            utime: Value(utimeStr),
          ));
          final int? parsedIndex = int.tryParse(entry.value);
          if (parsedIndex != null) {
            cacheUpdates[subKey] = parsedIndex;
          }
        });
        await localConfigService.batchWrite(companions);
        readProgressService.applySyncedProgress(cacheUpdates);
      }

      // 6. Gallery History
      if (categories.history && payload.history != null) {
        if (overwriteAll) {
          await GalleryHistoryDao.deleteAllHistory();
        } else {
          for (final String deletedGidStr in payload.history!.deletedIds.keys) {
            final int? gid = int.tryParse(deletedGidStr);
            if (gid != null) {
              await GalleryHistoryDao.deleteHistory(gid);
            }
          }
        }
        final List<GalleryHistoryV2Data> rows = payload.history!.items
            .map((SyncHistoryEntry e) => GalleryHistoryV2Data(
                  gid: e.gid,
                  jsonBody: e.jsonBody,
                  lastReadTime: e.lastReadTime,
                ))
            .toList();
        if (rows.isNotEmpty) {
          await historyService.batchRecord(rows);
        }
        googleSyncSetting.markLocalSectionUpdated('history', payload.history!.updatedAtMs);
        googleSyncSetting.replaceTombstones(SyncTombstoneCategory.history, payload.history!.deletedIds);
      }

      // 7. Watched Progress
      if (categories.watchedProgress && payload.watchedProgress != null) {
        final List<WatchedBookmark> bookmarks = <WatchedBookmark>[];
        for (final Map<String, dynamic> bm in payload.watchedProgress!.bookmarks) {
          try {
            bookmarks.add(WatchedBookmark.fromJson(bm));
          } catch (_) {}
        }
        WatchedBookmark? anchor;
        if (payload.watchedProgress!.lastAnchor != null) {
          try {
            anchor = WatchedBookmark.fromJson(payload.watchedProgress!.lastAnchor!);
          } catch (_) {}
        }
        await watchedProgressService.replaceState(
          seenGids: payload.watchedProgress!.seenGids,
          bookmarks: bookmarks,
          lastAnchor: anchor,
        );
        googleSyncSetting.markLocalSectionUpdated('watchedProgress', payload.watchedProgress!.updatedAtMs);
        googleSyncSetting.replaceTombstones(
          SyncTombstoneCategory.watchedBookmark,
          payload.watchedProgress!.deletedBookmarkIds,
        );
      }

      // 8. Search & Block Rules
      if (categories.searchAndBlockRules) {
        if (payload.quickSearch != null) {
          await localConfigService.write(
            configKey: ConfigEnum.quickSearch,
            value: jsonEncode(payload.quickSearch!.entries),
          );
          await quickSearchService.refreshBean();
          quickSearchService.updateSafely();
          googleSyncSetting.markLocalSectionUpdated('quickSearch', payload.quickSearch!.updatedAtMs);
          googleSyncSetting.replaceTombstones(
            SyncTombstoneCategory.quickSearch,
            payload.quickSearch!.deletedNames,
          );
        }

        if (payload.searchHistory != null) {
          await localConfigService.write(
            configKey: ConfigEnum.searchHistory,
            value: jsonEncode(payload.searchHistory!.items),
          );
          await searchHistoryService.refreshBean();
          googleSyncSetting.markLocalSectionUpdated('searchHistory', payload.searchHistory!.updatedAtMs);
        }

        if (payload.xlecxRecentSearches != null) {
          await xlecxCatalogService.replaceRecentSearches(payload.xlecxRecentSearches!.items);
          googleSyncSetting.markLocalSectionUpdated(
            'xlecxRecentSearches',
            payload.xlecxRecentSearches!.updatedAtMs,
          );
        }

        if (payload.blockRules != null) {
          final Map<String, List<LocalBlockRule>> parsedGroups = <String, List<LocalBlockRule>>{};
          payload.blockRules!.groups.forEach((String groupId, List<Map<String, dynamic>> rawRules) {
            final List<LocalBlockRule> rules = <LocalBlockRule>[];
            for (final Map<String, dynamic> rawRule in rawRules) {
              try {
                final LocalBlockRule rule = LocalBlockRule.fromJson(rawRule);
                rule.id = null;
                rule.groupId = groupId;
                rules.add(rule);
              } catch (e) {
                log.warning('GoogleSync: skip invalid block rule: $e');
              }
            }
            if (rules.isNotEmpty) {
              parsedGroups[groupId] = rules;
            }
          });
          await localBlockRuleService.replaceAllGroups(parsedGroups);
          googleSyncSetting.markLocalSectionUpdated('blockRules', payload.blockRules!.updatedAtMs);
          googleSyncSetting.replaceTombstones(
            SyncTombstoneCategory.blockRuleGroup,
            payload.blockRules!.deletedGroupIds,
          );
        }

        if (payload.builtInBlockedUser != null && payload.builtInBlockedUser!.value.isNotEmpty) {
          await localConfigService.write(
            configKey: ConfigEnum.builtInBlockedUser,
            value: payload.builtInBlockedUser!.value,
          );
          await builtInBlockedUserService.refreshBean();
        }
      }
    } finally {
      _isApplyingRemote = false;
    }
  }

  Future<void> _applyAppSettings(Map<String, SyncTimestampedValue> settings) async {
    final Locale previousLocale = preferenceSetting.locale.value;
    final Color previousLightColor = styleSetting.lightThemeColor.value;
    final Color previousDarkColor = styleSetting.darkThemeColor.value;
    final ThemeMode previousThemeMode = styleSetting.themeMode.value;

    for (final MapEntry<String, SyncTimestampedValue> entry in settings.entries) {
      final String compositeKey = entry.key;
      final String remoteValue = entry.value.value;

      String configKeyStr = compositeKey;
      String subKey = LocalConfigService.defaultSubConfigKey;
      final int sepIdx = compositeKey.indexOf(_subKeySeparator);
      if (sepIdx > 0) {
        configKeyStr = compositeKey.substring(0, sepIdx);
        subKey = compositeKey.substring(sepIdx + _subKeySeparator.length);
      }

      ConfigEnum? configEnum;
      try {
        configEnum = ConfigEnum.from(configKeyStr);
      } catch (_) {
        continue;
      }

      // Guard against accidentally importing excluded keys from future/external payloads.
      if (!_syncedSingleSettings.contains(configEnum) && !_syncedMultiSubKeySettings.contains(configEnum)) {
        continue;
      }

      String finalValue = remoteValue;
      if (subKey == LocalConfigService.defaultSubConfigKey) {
        final String? localRaw = await localConfigService.read(configKey: configEnum);
        finalValue = GoogleSyncMerger.applyRemotePreservingDeviceLocalFields(
          configEnum.key,
          localJson: localRaw,
          remoteJson: remoteValue,
        );
      }

      await localConfigService.write(configKey: configEnum, subConfigKey: subKey, value: finalValue);
      googleSyncSetting.markLocalSectionUpdated(compositeKey, entry.value.updatedAtMs);

      await _refreshSettingBean(configEnum);
    }

    // Never lock out a device that does not support biometrics.
    if (securitySetting.enableBiometricAuth.isTrue && !securitySetting.supportBiometricAuth) {
      securitySetting.enableBiometricAuth.value = false;
      await securitySetting.saveBeanConfig();
    }

    // Apply live theme & locale updates immediately.
    if (styleSetting.themeMode.value != previousThemeMode) {
      Get.changeThemeMode(styleSetting.themeMode.value);
    }
    if (styleSetting.lightThemeColor.value != previousLightColor ||
        styleSetting.darkThemeColor.value != previousDarkColor) {
      Get.rootController.theme = ThemeConfig.theme(styleSetting.lightThemeColor.value, Brightness.light);
      Get.rootController.darkTheme = ThemeConfig.theme(styleSetting.darkThemeColor.value, Brightness.dark);
      Get.rootController.updateSafely();
    }
    if (preferenceSetting.locale.value != previousLocale) {
      await Get.updateLocale(preferenceSetting.locale.value);
    }
  }

  Future<void> _refreshSettingBean(ConfigEnum configEnum) async {
    switch (configEnum) {
      case ConfigEnum.styleSetting:
        await styleSetting.refreshBean();
        break;
      case ConfigEnum.readSetting:
        await readSetting.refreshBean();
        break;
      case ConfigEnum.preferenceSetting:
        await preferenceSetting.refreshBean();
        break;
      case ConfigEnum.networkSetting:
        await networkSetting.refreshBean();
        break;
      case ConfigEnum.EHSetting:
        await ehSetting.refreshBean();
        break;
      case ConfigEnum.siteSetting:
        await siteSetting.refreshBean();
        break;
      case ConfigEnum.mouseSetting:
        await mouseSetting.refreshBean();
        break;
      case ConfigEnum.performanceSetting:
        await performanceSetting.refreshBean();
        break;
      case ConfigEnum.advancedSetting:
        await advancedSetting.refreshBean();
        break;
      case ConfigEnum.downloadSetting:
        await downloadSetting.refreshBean();
        break;
      case ConfigEnum.archiveBotSetting:
        await archiveBotSetting.refreshBean();
        break;
      case ConfigEnum.keyboardShortcutSetting:
        await keyboardShortcutSetting.refreshBean();
        break;
      case ConfigEnum.securitySetting:
        await securitySetting.refreshBean();
        break;
      default:
        break;
    }
  }

  Future<void> _applyAccounts(SyncEhAccount? ehAccount, SyncXlecxAccount? xlecxAccount) async {
    if (ehAccount != null) {
      if (ehAccount.cookiesJson != null && ehAccount.cookiesJson!.isNotEmpty) {
        await localConfigService.write(configKey: ConfigEnum.ehCookie, value: ehAccount.cookiesJson!);
      } else if (!ehAccount.isLoggedIn) {
        await localConfigService.delete(configKey: ConfigEnum.ehCookie);
      }
      await ehRequest.reloadCookiesFromStorage();

      if (ehAccount.userSettingJson != null && ehAccount.userSettingJson!.isNotEmpty) {
        await localConfigService.write(configKey: ConfigEnum.userSetting, value: ehAccount.userSettingJson!);
        await userSetting.refreshBean();
      } else {
        await userSetting.clearBeanConfig();
      }
      googleSyncSetting.markLocalSectionUpdated('ehAccount', ehAccount.updatedAtMs);
    }

    if (xlecxAccount != null) {
      if (xlecxAccount.hasSession) {
        await xlecxSessionService.save(
          phpsessid: xlecxAccount.phpsessid ?? '',
          dleUserId: xlecxAccount.dleUserId ?? '',
          dlePassword: xlecxAccount.dlePassword ?? '',
          username: xlecxAccount.username,
          notify: false,
        );
      } else {
        await xlecxSessionService.clear(notify: false);
      }
      googleSyncSetting.markLocalSectionUpdated('xlecxAccount', xlecxAccount.updatedAtMs);
    }
  }

  GoogleSyncPayload _composeOverwriteUpload({
    required GoogleSyncPayload local,
    required GoogleSyncPayload? remote,
    required GoogleSyncCategories categories,
  }) {
    if (remote == null) {
      return local;
    }
    return GoogleSyncPayload(
      schemaVersion: GoogleSyncConfig.payloadSchemaVersion,
      updatedAtMs: local.updatedAtMs,
      sourceDeviceId: local.sourceDeviceId,
      appSettings: categories.appSettings ? local.appSettings : remote.appSettings,
      ehAccount: categories.accountsAndCookies ? local.ehAccount : remote.ehAccount,
      xlecxAccount: categories.accountsAndCookies ? local.xlecxAccount : remote.xlecxAccount,
      localFavorites: categories.favorites ? local.localFavorites : remote.localFavorites,
      ehFavoriteMeta: categories.favorites ? local.ehFavoriteMeta : remote.ehFavoriteMeta,
      alreadyRead: categories.alreadyRead ? local.alreadyRead : remote.alreadyRead,
      readProgress: categories.readProgress ? local.readProgress : remote.readProgress,
      history: categories.history ? local.history : remote.history,
      watchedProgress: categories.watchedProgress ? local.watchedProgress : remote.watchedProgress,
      quickSearch: categories.searchAndBlockRules ? local.quickSearch : remote.quickSearch,
      searchHistory: categories.searchAndBlockRules ? local.searchHistory : remote.searchHistory,
      xlecxRecentSearches: categories.searchAndBlockRules ? local.xlecxRecentSearches : remote.xlecxRecentSearches,
      blockRules: categories.searchAndBlockRules ? local.blockRules : remote.blockRules,
      builtInBlockedUser: categories.searchAndBlockRules ? local.builtInBlockedUser : remote.builtInBlockedUser,
    );
  }

  Future<({GoogleDriveFileMeta? meta, GoogleSyncPayload? payload})> _fetchRemoteSnapshot() async {
    return _withValidAccessToken<({GoogleDriveFileMeta? meta, GoogleSyncPayload? payload})>((String token) async {
      final List<GoogleDriveFileMeta> files = await _driveClient.listSyncFiles(
        accessToken: token,
        fileName: GoogleSyncConfig.syncFileName,
      );
      if (files.isEmpty) {
        return (meta: null, payload: null);
      }

      final GoogleDriveFileMeta newest = files.first;
      // Clean up any stale duplicate files left by concurrent initial uploads.
      if (files.length > 1) {
        for (final GoogleDriveFileMeta extra in files.skip(1)) {
          unawaited(_driveClient.deleteFile(accessToken: token, fileId: extra.id).catchError((_) {}));
        }
      }

      final Uint8List bytes = await _driveClient.downloadFileBytes(accessToken: token, fileId: newest.id);
      if (bytes.isEmpty) {
        return (meta: newest, payload: null);
      }
      final GoogleSyncPayload payload = GoogleSyncPayload.fromBytes(bytes);
      return (meta: newest, payload: payload);
    });
  }

  Future<GoogleDriveFileMeta> _uploadSnapshot(GoogleSyncPayload payload, {String? existingFileId}) async {
    final Uint8List gzipBytes = payload.toGzipBytes();
    return _withValidAccessToken<GoogleDriveFileMeta>((String token) async {
      final GoogleDriveFileMeta meta = await _driveClient.uploadFileBytes(
        accessToken: token,
        existingFileId: existingFileId ?? googleSyncSetting.remoteFileId,
        fileName: GoogleSyncConfig.syncFileName,
        bytes: gzipBytes,
      );
      return GoogleDriveFileMeta(
        id: meta.id,
        name: meta.name,
        modifiedTime: meta.modifiedTime,
        sizeBytes: meta.sizeBytes ?? gzipBytes.length,
      );
    });
  }

  Future<T> _withValidAccessToken<T>(Future<T> Function(String accessToken) action) async {
    String token = await _ensureFreshAccessToken();
    try {
      return await action(token);
    } on GoogleDriveException catch (e) {
      if (!e.isUnauthorized) {
        rethrow;
      }
      // Force refresh once on HTTP 401 and retry.
      token = await _ensureFreshAccessToken(forceRefresh: true);
      return await action(token);
    }
  }

  Future<String> _ensureFreshAccessToken({bool forceRefresh = false}) async {
    final String? current = googleSyncSetting.accessToken;
    final DateTime? expiry = googleSyncSetting.accessTokenExpiry;
    final bool isValid = !forceRefresh &&
        current != null &&
        current.isNotEmpty &&
        expiry != null &&
        expiry.isAfter(DateTime.now().add(const Duration(minutes: 2)));
    if (isValid) {
      return current;
    }

    final String? refresh = googleSyncSetting.refreshToken;
    if (refresh == null || refresh.isEmpty) {
      throw const GoogleAuthException('token_revoked', 'No refresh token stored');
    }

    final GoogleTokenRefreshResult refreshed = await _authClient.refreshAccessToken(
      clientId: googleSyncSetting.effectiveClientId,
      clientSecret: googleSyncSetting.effectiveClientSecret,
      refreshToken: refresh,
    );

    await googleSyncSetting.updateAccessToken(
      accessToken: refreshed.accessToken,
      accessTokenExpiry: refreshed.accessTokenExpiry,
      refreshToken: refreshed.refreshToken,
    );
    return refreshed.accessToken;
  }

  void _recordSyncSuccess(GoogleDriveFileMeta meta) {
    googleSyncSetting.remoteFileId = meta.id;
    googleSyncSetting.remoteFileSizeBytes.value = meta.sizeBytes;
    googleSyncSetting.lastSyncTime.value = DateTime.now();
    googleSyncSetting.lastSyncError.value = null;
    googleSyncSetting.status.value = GoogleSyncStatus.success;
  }

  /// Turns OAuth failures into messages that tell the user exactly what to fix.
  String _describeAuthError(GoogleAuthException e) {
    if (e.isMissingClientSecret) {
      return 'googleSyncClientSecretRequired'.tr;
    }
    if (e.isInvalidClient) {
      return 'googleSyncInvalidClient'.tr;
    }
    if (e.isRedirectUriMismatch) {
      return 'googleSyncRedirectUriMismatch'.tr;
    }
    return e.message;
  }

  GoogleSyncOperationResult _handleSyncError(Object e, StackTrace s) {
    log.error('GoogleSync failed', e, s);
    final String message;
    if (e is GoogleAuthException && e.isTokenRevoked) {
      message = 'googleSyncSessionExpired'.tr;
    } else if (e is GoogleAuthException) {
      message = _describeAuthError(e);
    } else if (e is GoogleDriveException) {
      message = e.message;
    } else {
      message = e.toString();
    }
    googleSyncSetting.lastSyncError.value = message;
    googleSyncSetting.status.value = GoogleSyncStatus.error;
    return GoogleSyncOperationResult(success: false, errorMessage: message);
  }

  void _attachLocalChangeListeners() {
    localConfigService.onConfigMutated = (ConfigEnum configKey, String subConfigKey) {
      if (_isApplyingRemote || configKey == ConfigEnum.googleSyncSetting) {
        return;
      }
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      if (_syncedSingleSettings.contains(configKey)) {
        googleSyncSetting.markLocalSectionUpdated(configKey.key, nowMs);
        _markDirtyAndSchedule();
      } else if (_syncedMultiSubKeySettings.contains(configKey)) {
        googleSyncSetting.markLocalSectionUpdated('${configKey.key}$_subKeySeparator$subConfigKey', nowMs);
        _markDirtyAndSchedule();
      } else if (configKey == ConfigEnum.userSetting || configKey == ConfigEnum.ehCookie) {
        googleSyncSetting.markLocalSectionUpdated('ehAccount', nowMs);
        _markDirtyAndSchedule();
      } else if (configKey == ConfigEnum.favoriteSetting ||
          configKey == ConfigEnum.readIndexRecord ||
          configKey == ConfigEnum.watchedProgress ||
          configKey == ConfigEnum.quickSearch ||
          configKey == ConfigEnum.searchHistory ||
          configKey == ConfigEnum.builtInBlockedUser) {
        googleSyncSetting.markLocalSectionUpdated(configKey.key, nowMs);
        _markDirtyAndSchedule();
      }
    };

    localFavoriteService.onChanged = ({int? addedGid, int? removedGid, List<int>? clearedGids}) {
      if (_isApplyingRemote) {
        return;
      }
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      googleSyncSetting.markLocalSectionUpdated('localFavorites', nowMs);
      if (addedGid != null) {
        googleSyncSetting.clearTombstone(SyncTombstoneCategory.localFavorite, addedGid.toString());
      }
      if (removedGid != null) {
        googleSyncSetting.recordTombstone(SyncTombstoneCategory.localFavorite, removedGid.toString(), nowMs);
      }
      if (clearedGids != null) {
        for (final int gid in clearedGids) {
          googleSyncSetting.recordTombstone(SyncTombstoneCategory.localFavorite, gid.toString(), nowMs);
        }
      }
      unawaited(googleSyncSetting.saveBeanConfig());
      _markDirtyAndSchedule();
    };

    alreadyReadService.onChanged = ({int? addedGid, int? removedGid, List<int>? clearedGids}) {
      if (_isApplyingRemote) {
        return;
      }
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      googleSyncSetting.markLocalSectionUpdated('alreadyRead', nowMs);
      if (addedGid != null) {
        googleSyncSetting.clearTombstone(SyncTombstoneCategory.alreadyRead, addedGid.toString());
      }
      if (removedGid != null) {
        googleSyncSetting.recordTombstone(SyncTombstoneCategory.alreadyRead, removedGid.toString(), nowMs);
      }
      if (clearedGids != null) {
        for (final int gid in clearedGids) {
          googleSyncSetting.recordTombstone(SyncTombstoneCategory.alreadyRead, gid.toString(), nowMs);
        }
      }
      unawaited(googleSyncSetting.saveBeanConfig());
      _markDirtyAndSchedule();
    };

    historyService.onChanged = ({int? recordedGid, int? deletedGid, List<int>? clearedGids}) {
      if (_isApplyingRemote) {
        return;
      }
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      googleSyncSetting.markLocalSectionUpdated('history', nowMs);
      if (recordedGid != null) {
        googleSyncSetting.clearTombstone(SyncTombstoneCategory.history, recordedGid.toString());
      }
      if (deletedGid != null) {
        googleSyncSetting.recordTombstone(SyncTombstoneCategory.history, deletedGid.toString(), nowMs);
      }
      if (clearedGids != null) {
        for (final int gid in clearedGids) {
          googleSyncSetting.recordTombstone(SyncTombstoneCategory.history, gid.toString(), nowMs);
        }
      }
      unawaited(googleSyncSetting.saveBeanConfig());
      _markDirtyAndSchedule();
    };

    watchedProgressService.onBookmarkChanged = ({int? addedGid, int? removedGid, List<int>? clearedGids}) {
      if (_isApplyingRemote) {
        return;
      }
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      googleSyncSetting.markLocalSectionUpdated('watchedProgress', nowMs);
      if (addedGid != null) {
        googleSyncSetting.clearTombstone(SyncTombstoneCategory.watchedBookmark, addedGid.toString());
      }
      if (removedGid != null) {
        googleSyncSetting.recordTombstone(SyncTombstoneCategory.watchedBookmark, removedGid.toString(), nowMs);
      }
      if (clearedGids != null) {
        for (final int gid in clearedGids) {
          googleSyncSetting.recordTombstone(SyncTombstoneCategory.watchedBookmark, gid.toString(), nowMs);
        }
      }
      unawaited(googleSyncSetting.saveBeanConfig());
      _markDirtyAndSchedule();
    };

    quickSearchService.onChanged = ({String? addedName, String? removedName}) {
      if (_isApplyingRemote) {
        return;
      }
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      googleSyncSetting.markLocalSectionUpdated('quickSearch', nowMs);
      if (addedName != null) {
        googleSyncSetting.clearTombstone(SyncTombstoneCategory.quickSearch, addedName);
      }
      if (removedName != null) {
        googleSyncSetting.recordTombstone(SyncTombstoneCategory.quickSearch, removedName, nowMs);
      }
      unawaited(googleSyncSetting.saveBeanConfig());
      _markDirtyAndSchedule();
    };

    localBlockRuleService.onChanged = ({String? upsertedGroupId, String? deletedGroupId}) {
      if (_isApplyingRemote) {
        return;
      }
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      googleSyncSetting.markLocalSectionUpdated('blockRules', nowMs);
      if (upsertedGroupId != null) {
        googleSyncSetting.clearTombstone(SyncTombstoneCategory.blockRuleGroup, upsertedGroupId);
      }
      if (deletedGroupId != null) {
        googleSyncSetting.recordTombstone(SyncTombstoneCategory.blockRuleGroup, deletedGroupId, nowMs);
      }
      unawaited(googleSyncSetting.saveBeanConfig());
      _markDirtyAndSchedule();
    };

    xlecxSessionService.onChanged = () {
      if (_isApplyingRemote) {
        return;
      }
      googleSyncSetting.markLocalSectionUpdated('xlecxAccount');
      unawaited(googleSyncSetting.saveBeanConfig());
      _markDirtyAndSchedule();
    };

    xlecxCatalogService.onRecentSearchesChanged = () {
      if (_isApplyingRemote) {
        return;
      }
      googleSyncSetting.markLocalSectionUpdated('xlecxRecentSearches');
      unawaited(googleSyncSetting.saveBeanConfig());
      _markDirtyAndSchedule();
    };
  }

  void _markDirtyAndSchedule() {
    _hasUnsyncedLocalChanges = true;
    _scheduleDebouncedSync();
  }

  void _scheduleDebouncedSync() {
    if (!googleSyncSetting.isSignedIn || googleSyncSetting.autoSyncEnabled.isFalse) {
      return;
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceDelay, () {
      if (googleSyncSetting.isSignedIn && googleSyncSetting.autoSyncEnabled.isTrue) {
        unawaited(syncNow(silent: true));
      }
    });
  }

  void _reschedulePeriodicTimer() {
    _periodicTimer?.cancel();
    _periodicTimer = null;
    if (!googleSyncSetting.isSignedIn || googleSyncSetting.autoSyncEnabled.isFalse) {
      return;
    }
    final Duration interval = Duration(minutes: googleSyncSetting.autoSyncIntervalMinutes.value);
    _periodicTimer = Timer.periodic(interval, (_) {
      if (googleSyncSetting.isSignedIn && googleSyncSetting.autoSyncEnabled.isTrue) {
        unawaited(syncNow(silent: true));
      }
    });
  }

  void _onAppLifecycleStateChanged(AppLifecycleState state) {
    if (!googleSyncSetting.isSignedIn || googleSyncSetting.autoSyncEnabled.isFalse) {
      return;
    }
    if (state == AppLifecycleState.resumed) {
      final DateTime? last = googleSyncSetting.lastSyncTime.value;
      if (last == null || DateTime.now().difference(last) >= _resumeMinGap) {
        unawaited(syncNow(silent: true));
      }
    } else if (state == AppLifecycleState.paused && _hasUnsyncedLocalChanges) {
      unawaited(syncNow(silent: true));
    }
  }

  static int _parseUtimeMs(String? utime, {int fallback = 0}) {
    if (utime == null || utime.isEmpty) {
      return fallback;
    }
    return DateTime.tryParse(utime)?.millisecondsSinceEpoch ?? fallback;
  }
}
