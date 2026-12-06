import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:acervo_hc/src/config/google_sync_config.dart';
import 'package:acervo_hc/src/enum/config_enum.dart';
import 'package:acervo_hc/src/model/gallery_url.dart';
import 'package:acervo_hc/src/model/google_sync_payload.dart';

/// Pure, deterministic merge engine for Google Drive sync snapshots.
///
/// Keeping all conflict-resolution and field-sanitization logic here (with zero
/// database/UI/network dependencies) allows exhaustive unit testing.
class GoogleSyncMerger {
  static const int maxHistoryEntries = 10000;
  static const int maxSeenWatchedGids = 2000;
  static const int maxSearchHistoryEntries = 50;
  static const int maxXlecxRecentSearches = 20;

  /// Keys stripped from specific settings before uploading (and preserved from
  /// local storage when applying remote settings) because they are device-local.
  static final Map<String, Set<String>> deviceLocalSettingFields = <String, Set<String>>{
    ConfigEnum.downloadSetting.key: <String>{
      'downloadPath',
      'extraGalleryScanPath',
      'singleImageSavePath',
    },
    ConfigEnum.readSetting.key: <String>{
      'thirdPartyViewerPath',
      'thirdPartyViewerName',
      'useThirdPartyViewer',
    },
    ConfigEnum.styleSetting.key: <String>{
      'layout',
    },
  };

  /// Strips device-local fields from a setting JSON before uploading to Drive.
  static String stripDeviceLocalFields(String configKey, String rawJson) {
    final Set<String>? excluded = deviceLocalSettingFields[configKey];
    if (excluded == null || excluded.isEmpty) {
      return rawJson;
    }
    try {
      final dynamic decoded = jsonDecode(rawJson);
      if (decoded is! Map) {
        return rawJson;
      }
      final Map<String, dynamic> copy = Map<String, dynamic>.from(decoded);
      for (final String field in excluded) {
        copy.remove(field);
      }
      return jsonEncode(copy);
    } catch (_) {
      return rawJson;
    }
  }

  /// Merges a remote setting JSON onto a local setting JSON while preserving
  /// this device's local-only fields (filesystem paths, layout mode, etc.).
  static String applyRemotePreservingDeviceLocalFields(
    String configKey, {
    required String? localJson,
    required String remoteJson,
  }) {
    final Set<String>? excluded = deviceLocalSettingFields[configKey];
    if (excluded == null || excluded.isEmpty) {
      return remoteJson;
    }
    try {
      final dynamic remoteDecoded = jsonDecode(remoteJson);
      if (remoteDecoded is! Map) {
        return remoteJson;
      }
      final Map<String, dynamic> merged = Map<String, dynamic>.from(remoteDecoded);
      for (final String field in excluded) {
        merged.remove(field);
      }

      if (localJson != null && localJson.isNotEmpty) {
        final dynamic localDecoded = jsonDecode(localJson);
        if (localDecoded is Map) {
          for (final String field in excluded) {
            if (localDecoded.containsKey(field)) {
              merged[field] = localDecoded[field];
            }
          }
        }
      }
      return jsonEncode(merged);
    } catch (_) {
      return remoteJson;
    }
  }

  /// Smart two-way merge of [local] and [remote] according to [enabled] categories.
  ///
  /// For any disabled category, the remote snapshot's section is preserved intact
  /// (so disabling a category on one device never wipes cloud data for other devices).
  static GoogleSyncPayload merge({
    required GoogleSyncPayload local,
    required GoogleSyncPayload remote,
    required GoogleSyncCategories enabled,
    required String deviceId,
    int? nowMs,
  }) {
    final int timestamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final int tombstoneCutoff = timestamp - GoogleSyncConfig.tombstoneRetention.inMilliseconds;

    final Map<String, SyncTimestampedValue> mergedSettings = enabled.appSettings
        ? _mergeTimestampedMap(local.appSettings, remote.appSettings)
        : remote.appSettings;

    final SyncEhAccount? mergedEhAccount = enabled.accountsAndCookies
        ? _pickNewerEhAccount(local.ehAccount, remote.ehAccount)
        : remote.ehAccount;

    final SyncXlecxAccount? mergedXlecxAccount = enabled.accountsAndCookies
        ? _pickNewerXlecxAccount(local.xlecxAccount, remote.xlecxAccount)
        : remote.xlecxAccount;

    final SyncCollectionSection? mergedLocalFavorites = enabled.favorites
        ? _mergeGidCollection(
            local: local.localFavorites,
            remote: remote.localFavorites,
            extractGid: _extractGalleryGid,
            tombstoneCutoff: tombstoneCutoff,
          )
        : remote.localFavorites;

    final SyncTimestampedValue? mergedEhFavoriteMeta = enabled.favorites
        ? _pickNewerValue(local.ehFavoriteMeta, remote.ehFavoriteMeta)
        : remote.ehFavoriteMeta;

    final SyncCollectionSection? mergedAlreadyRead = enabled.alreadyRead
        ? _mergeGidCollection(
            local: local.alreadyRead,
            remote: remote.alreadyRead,
            extractGid: _extractHistoryModelGid,
            preferItem: _preferAlreadyReadEntry,
            tombstoneCutoff: tombstoneCutoff,
          )
        : remote.alreadyRead;

    final Map<String, SyncReadProgressEntry> mergedReadProgress = enabled.readProgress
        ? _mergeReadProgress(local.readProgress, remote.readProgress)
        : remote.readProgress;

    final SyncHistorySection? mergedHistory = enabled.history
        ? _mergeHistory(local.history, remote.history, tombstoneCutoff: tombstoneCutoff)
        : remote.history;

    final SyncWatchedSection? mergedWatched = enabled.watchedProgress
        ? _mergeWatched(local.watchedProgress, remote.watchedProgress, tombstoneCutoff: tombstoneCutoff)
        : remote.watchedProgress;

    final SyncQuickSearchSection? mergedQuickSearch = enabled.searchAndBlockRules
        ? _mergeQuickSearch(local.quickSearch, remote.quickSearch, tombstoneCutoff: tombstoneCutoff)
        : remote.quickSearch;

    final SyncStringListSection? mergedSearchHistory = enabled.searchAndBlockRules
        ? _mergeStringList(local.searchHistory, remote.searchHistory, maxLength: maxSearchHistoryEntries)
        : remote.searchHistory;

    final SyncStringListSection? mergedXlecxRecentSearches = enabled.searchAndBlockRules
        ? _mergeStringList(local.xlecxRecentSearches, remote.xlecxRecentSearches, maxLength: maxXlecxRecentSearches)
        : remote.xlecxRecentSearches;

    final SyncBlockRulesSection? mergedBlockRules = enabled.searchAndBlockRules
        ? _mergeBlockRules(local.blockRules, remote.blockRules, tombstoneCutoff: tombstoneCutoff)
        : remote.blockRules;

    final SyncTimestampedValue? mergedBuiltInBlockedUser = enabled.searchAndBlockRules
        ? _pickNewerValue(local.builtInBlockedUser, remote.builtInBlockedUser)
        : remote.builtInBlockedUser;

    return GoogleSyncPayload(
      schemaVersion: GoogleSyncConfig.payloadSchemaVersion,
      updatedAtMs: timestamp,
      sourceDeviceId: deviceId,
      appSettings: mergedSettings,
      ehAccount: mergedEhAccount,
      xlecxAccount: mergedXlecxAccount,
      localFavorites: mergedLocalFavorites,
      ehFavoriteMeta: mergedEhFavoriteMeta,
      alreadyRead: mergedAlreadyRead,
      readProgress: mergedReadProgress,
      history: mergedHistory,
      watchedProgress: mergedWatched,
      quickSearch: mergedQuickSearch,
      searchHistory: mergedSearchHistory,
      xlecxRecentSearches: mergedXlecxRecentSearches,
      blockRules: mergedBlockRules,
      builtInBlockedUser: mergedBuiltInBlockedUser,
    );
  }

  /// Compares two payloads by their canonical content (ignoring envelope metadata).
  static bool contentEquals(GoogleSyncPayload a, GoogleSyncPayload b) {
    return jsonEncode(_canonicalize(a.toContentJson())) == jsonEncode(_canonicalize(b.toContentJson()));
  }

  static dynamic _canonicalize(dynamic node) {
    if (node is Map) {
      final List<String> sortedKeys = node.keys.map((dynamic k) => k.toString()).toList()..sort();
      return <String, dynamic>{
        for (final String k in sortedKeys) k: _canonicalize(node[k]),
      };
    }
    if (node is List) {
      return node.map(_canonicalize).toList();
    }
    return node;
  }

  static Map<String, SyncTimestampedValue> _mergeTimestampedMap(
    Map<String, SyncTimestampedValue> local,
    Map<String, SyncTimestampedValue> remote,
  ) {
    final Map<String, SyncTimestampedValue> result = <String, SyncTimestampedValue>{};
    final Set<String> allKeys = <String>{...local.keys, ...remote.keys};
    for (final String key in allKeys) {
      final SyncTimestampedValue? chosen = _pickNewerValue(local[key], remote[key]);
      if (chosen != null) {
        result[key] = chosen;
      }
    }
    return result;
  }

  static SyncTimestampedValue? _pickNewerValue(SyncTimestampedValue? local, SyncTimestampedValue? remote) {
    if (local == null) {
      return remote;
    }
    if (remote == null) {
      return local;
    }
    return local.updatedAtMs >= remote.updatedAtMs ? local : remote;
  }

  static SyncEhAccount? _pickNewerEhAccount(SyncEhAccount? local, SyncEhAccount? remote) {
    if (local == null) {
      return remote;
    }
    if (remote == null) {
      return local;
    }
    // If one side has never been touched (updatedAtMs == 0) and is logged out while the other is logged in, prefer logged in.
    if (local.updatedAtMs == 0 && !local.isLoggedIn && remote.isLoggedIn) {
      return remote;
    }
    if (remote.updatedAtMs == 0 && !remote.isLoggedIn && local.isLoggedIn) {
      return local;
    }
    return local.updatedAtMs >= remote.updatedAtMs ? local : remote;
  }

  static SyncXlecxAccount? _pickNewerXlecxAccount(SyncXlecxAccount? local, SyncXlecxAccount? remote) {
    if (local == null) {
      return remote;
    }
    if (remote == null) {
      return local;
    }
    if (local.updatedAtMs == 0 && !local.hasSession && remote.hasSession) {
      return remote;
    }
    if (remote.updatedAtMs == 0 && !remote.hasSession && local.hasSession) {
      return local;
    }
    return local.updatedAtMs >= remote.updatedAtMs ? local : remote;
  }

  static Map<String, int> _mergeTombstones(
    Map<String, int> a,
    Map<String, int> b, {
    required int cutoff,
  }) {
    final Map<String, int> merged = <String, int>{};
    for (final MapEntry<String, int> e in a.entries) {
      if (e.value >= cutoff) {
        merged[e.key] = e.value;
      }
    }
    for (final MapEntry<String, int> e in b.entries) {
      if (e.value >= cutoff) {
        final int? existing = merged[e.key];
        if (existing == null || e.value > existing) {
          merged[e.key] = e.value;
        }
      }
    }
    return merged;
  }

  static SyncCollectionSection? _mergeGidCollection({
    required SyncCollectionSection? local,
    required SyncCollectionSection? remote,
    required String? Function(Map<String, dynamic> item) extractGid,
    Map<String, dynamic> Function(Map<String, dynamic> primary, Map<String, dynamic> secondary)? preferItem,
    required int tombstoneCutoff,
  }) {
    if (local == null && remote == null) {
      return null;
    }
    final SyncCollectionSection l = local ?? const SyncCollectionSection(updatedAtMs: 0, items: <Map<String, dynamic>>[]);
    final SyncCollectionSection r = remote ?? const SyncCollectionSection(updatedAtMs: 0, items: <Map<String, dynamic>>[]);

    final Map<String, int> mergedTombstones = _mergeTombstones(l.deletedIds, r.deletedIds, cutoff: tombstoneCutoff);
    final bool localIsNewer = l.updatedAtMs >= r.updatedAtMs;
    final SyncCollectionSection primary = localIsNewer ? l : r;
    final SyncCollectionSection secondary = localIsNewer ? r : l;

    final LinkedHashMap<String, Map<String, dynamic>> byGid = LinkedHashMap<String, Map<String, dynamic>>();

    void addFrom(SyncCollectionSection source, {required bool isPrimary}) {
      for (final Map<String, dynamic> item in source.items) {
        final String? gid = extractGid(item);
        if (gid == null || gid.isEmpty) {
          continue;
        }
        final int? deletedAt = mergedTombstones[gid];
        if (deletedAt != null && deletedAt >= source.updatedAtMs) {
          continue;
        }
        final Map<String, dynamic>? existing = byGid[gid];
        if (existing == null) {
          byGid[gid] = item;
        } else if (preferItem != null) {
          byGid[gid] = isPrimary ? preferItem(item, existing) : preferItem(existing, item);
        }
      }
    }

    addFrom(primary, isPrimary: true);
    addFrom(secondary, isPrimary: false);

    // Clear tombstones for items that survived (re-added more recently than deletion).
    for (final String survivingGid in byGid.keys) {
      mergedTombstones.remove(survivingGid);
    }

    return SyncCollectionSection(
      updatedAtMs: max(l.updatedAtMs, r.updatedAtMs),
      items: byGid.values.toList(),
      deletedIds: mergedTombstones,
    );
  }

  static Map<String, SyncReadProgressEntry> _mergeReadProgress(
    Map<String, SyncReadProgressEntry> local,
    Map<String, SyncReadProgressEntry> remote,
  ) {
    final Map<String, SyncReadProgressEntry> result = <String, SyncReadProgressEntry>{};
    final Set<String> allKeys = <String>{...local.keys, ...remote.keys};
    for (final String key in allKeys) {
      final SyncReadProgressEntry? l = local[key];
      final SyncReadProgressEntry? r = remote[key];
      if (l == null) {
        result[key] = r!;
      } else if (r == null) {
        result[key] = l;
      } else if (l.updatedAtMs != r.updatedAtMs) {
        result[key] = l.updatedAtMs > r.updatedAtMs ? l : r;
      } else {
        result[key] = l.pageIndex >= r.pageIndex ? l : r;
      }
    }
    return result;
  }

  static SyncHistorySection? _mergeHistory(
    SyncHistorySection? local,
    SyncHistorySection? remote, {
    required int tombstoneCutoff,
  }) {
    if (local == null && remote == null) {
      return null;
    }
    final SyncHistorySection l = local ?? const SyncHistorySection(updatedAtMs: 0, items: <SyncHistoryEntry>[]);
    final SyncHistorySection r = remote ?? const SyncHistorySection(updatedAtMs: 0, items: <SyncHistoryEntry>[]);

    final Map<String, int> mergedTombstones = _mergeTombstones(l.deletedIds, r.deletedIds, cutoff: tombstoneCutoff);
    final Map<int, SyncHistoryEntry> byGid = <int, SyncHistoryEntry>{};

    void ingest(List<SyncHistoryEntry> list) {
      for (final SyncHistoryEntry entry in list) {
        final int? deletedAt = mergedTombstones[entry.gid.toString()];
        if (deletedAt != null && deletedAt >= entry.lastReadTimeMs) {
          continue;
        }
        final SyncHistoryEntry? existing = byGid[entry.gid];
        if (existing == null || entry.lastReadTimeMs > existing.lastReadTimeMs) {
          byGid[entry.gid] = entry;
        }
      }
    }

    ingest(l.items);
    ingest(r.items);

    for (final int survivingGid in byGid.keys) {
      mergedTombstones.remove(survivingGid.toString());
    }

    final List<SyncHistoryEntry> sorted = byGid.values.toList()
      ..sort((SyncHistoryEntry a, SyncHistoryEntry b) {
        final int cmp = b.lastReadTimeMs.compareTo(a.lastReadTimeMs);
        return cmp != 0 ? cmp : b.gid.compareTo(a.gid);
      });

    final List<SyncHistoryEntry> capped =
        sorted.length > maxHistoryEntries ? sorted.sublist(0, maxHistoryEntries) : sorted;

    return SyncHistorySection(
      updatedAtMs: max(l.updatedAtMs, r.updatedAtMs),
      items: capped,
      deletedIds: mergedTombstones,
    );
  }

  static SyncWatchedSection? _mergeWatched(
    SyncWatchedSection? local,
    SyncWatchedSection? remote, {
    required int tombstoneCutoff,
  }) {
    if (local == null && remote == null) {
      return null;
    }
    final SyncWatchedSection l = local ??
        const SyncWatchedSection(
          updatedAtMs: 0,
          seenGids: <int>[],
          bookmarks: <Map<String, dynamic>>[],
        );
    final SyncWatchedSection r = remote ??
        const SyncWatchedSection(
          updatedAtMs: 0,
          seenGids: <int>[],
          bookmarks: <Map<String, dynamic>>[],
        );

    // Union seenGids keeping order (older first, newer last) and cap at maxSeenWatchedGids.
    final LinkedHashSet<int> mergedSeen = LinkedHashSet<int>();
    if (l.updatedAtMs >= r.updatedAtMs) {
      mergedSeen.addAll(r.seenGids);
      mergedSeen.addAll(l.seenGids);
    } else {
      mergedSeen.addAll(l.seenGids);
      mergedSeen.addAll(r.seenGids);
    }
    final List<int> seenList = mergedSeen.toList();
    final List<int> cappedSeen =
        seenList.length > maxSeenWatchedGids ? seenList.sublist(seenList.length - maxSeenWatchedGids) : seenList;

    // Merge bookmarks by gid respecting tombstones and createdAtMs.
    final Map<String, int> mergedTombstones =
        _mergeTombstones(l.deletedBookmarkIds, r.deletedBookmarkIds, cutoff: tombstoneCutoff);
    final Map<int, Map<String, dynamic>> bookmarksByGid = <int, Map<String, dynamic>>{};

    void ingestBookmarks(List<Map<String, dynamic>> list) {
      for (final Map<String, dynamic> bm in list) {
        final int? gid = (bm['gid'] as num?)?.toInt();
        if (gid == null) {
          continue;
        }
        final int createdAt = (bm['createdAtMs'] as num?)?.toInt() ?? 0;
        final int? deletedAt = mergedTombstones[gid.toString()];
        if (deletedAt != null && deletedAt >= createdAt) {
          continue;
        }
        final Map<String, dynamic>? existing = bookmarksByGid[gid];
        final int existingCreated = (existing?['createdAtMs'] as num?)?.toInt() ?? -1;
        if (existing == null || createdAt > existingCreated) {
          bookmarksByGid[gid] = bm;
        }
      }
    }

    ingestBookmarks(l.bookmarks);
    ingestBookmarks(r.bookmarks);

    for (final int survivingGid in bookmarksByGid.keys) {
      mergedTombstones.remove(survivingGid.toString());
    }

    final List<Map<String, dynamic>> sortedBookmarks = bookmarksByGid.values.toList()
      ..sort((Map<String, dynamic> a, Map<String, dynamic> b) {
        final int aMs = (a['createdAtMs'] as num?)?.toInt() ?? 0;
        final int bMs = (b['createdAtMs'] as num?)?.toInt() ?? 0;
        return bMs.compareTo(aMs);
      });

    // Pick newest lastAnchor by createdAtMs.
    Map<String, dynamic>? mergedAnchor;
    if (l.lastAnchor == null) {
      mergedAnchor = r.lastAnchor;
    } else if (r.lastAnchor == null) {
      mergedAnchor = l.lastAnchor;
    } else {
      final int lMs = (l.lastAnchor!['createdAtMs'] as num?)?.toInt() ?? 0;
      final int rMs = (r.lastAnchor!['createdAtMs'] as num?)?.toInt() ?? 0;
      mergedAnchor = lMs >= rMs ? l.lastAnchor : r.lastAnchor;
    }

    return SyncWatchedSection(
      updatedAtMs: max(l.updatedAtMs, r.updatedAtMs),
      seenGids: cappedSeen,
      bookmarks: sortedBookmarks,
      lastAnchor: mergedAnchor,
      deletedBookmarkIds: mergedTombstones,
    );
  }

  static SyncQuickSearchSection? _mergeQuickSearch(
    SyncQuickSearchSection? local,
    SyncQuickSearchSection? remote, {
    required int tombstoneCutoff,
  }) {
    if (local == null && remote == null) {
      return null;
    }
    final SyncQuickSearchSection l = local ?? const SyncQuickSearchSection(updatedAtMs: 0, entries: <String, dynamic>{});
    final SyncQuickSearchSection r = remote ?? const SyncQuickSearchSection(updatedAtMs: 0, entries: <String, dynamic>{});

    final Map<String, int> mergedTombstones = _mergeTombstones(l.deletedNames, r.deletedNames, cutoff: tombstoneCutoff);
    final bool localIsNewer = l.updatedAtMs >= r.updatedAtMs;
    final SyncQuickSearchSection primary = localIsNewer ? l : r;
    final SyncQuickSearchSection secondary = localIsNewer ? r : l;

    final LinkedHashMap<String, dynamic> merged = LinkedHashMap<String, dynamic>();
    for (final MapEntry<String, dynamic> entry in primary.entries.entries) {
      final int? deletedAt = mergedTombstones[entry.key];
      if (deletedAt != null && deletedAt >= primary.updatedAtMs) {
        continue;
      }
      merged[entry.key] = entry.value;
    }
    for (final MapEntry<String, dynamic> entry in secondary.entries.entries) {
      if (merged.containsKey(entry.key)) {
        continue;
      }
      final int? deletedAt = mergedTombstones[entry.key];
      if (deletedAt != null && deletedAt >= secondary.updatedAtMs) {
        continue;
      }
      merged[entry.key] = entry.value;
    }
    for (final String surviving in merged.keys) {
      mergedTombstones.remove(surviving);
    }

    return SyncQuickSearchSection(
      updatedAtMs: max(l.updatedAtMs, r.updatedAtMs),
      entries: merged,
      deletedNames: mergedTombstones,
    );
  }

  static SyncStringListSection? _mergeStringList(
    SyncStringListSection? local,
    SyncStringListSection? remote, {
    required int maxLength,
  }) {
    if (local == null && remote == null) {
      return null;
    }
    final SyncStringListSection l = local ?? const SyncStringListSection(updatedAtMs: 0, items: <String>[]);
    final SyncStringListSection r = remote ?? const SyncStringListSection(updatedAtMs: 0, items: <String>[]);

    final bool localIsNewer = l.updatedAtMs >= r.updatedAtMs;
    final List<String> primary = localIsNewer ? l.items : r.items;
    final List<String> secondary = localIsNewer ? r.items : l.items;

    final LinkedHashSet<String> merged = LinkedHashSet<String>();
    merged.addAll(primary);
    merged.addAll(secondary);

    final List<String> list = merged.toList();
    return SyncStringListSection(
      updatedAtMs: max(l.updatedAtMs, r.updatedAtMs),
      items: list.length > maxLength ? list.sublist(0, maxLength) : list,
    );
  }

  static SyncBlockRulesSection? _mergeBlockRules(
    SyncBlockRulesSection? local,
    SyncBlockRulesSection? remote, {
    required int tombstoneCutoff,
  }) {
    if (local == null && remote == null) {
      return null;
    }
    final SyncBlockRulesSection l =
        local ?? const SyncBlockRulesSection(updatedAtMs: 0, groups: <String, List<Map<String, dynamic>>>{});
    final SyncBlockRulesSection r =
        remote ?? const SyncBlockRulesSection(updatedAtMs: 0, groups: <String, List<Map<String, dynamic>>>{});

    final Map<String, int> mergedTombstones =
        _mergeTombstones(l.deletedGroupIds, r.deletedGroupIds, cutoff: tombstoneCutoff);
    final bool localIsNewer = l.updatedAtMs >= r.updatedAtMs;
    final SyncBlockRulesSection primary = localIsNewer ? l : r;
    final SyncBlockRulesSection secondary = localIsNewer ? r : l;

    final Map<String, List<Map<String, dynamic>>> mergedGroups = <String, List<Map<String, dynamic>>>{};

    for (final MapEntry<String, List<Map<String, dynamic>>> entry in primary.groups.entries) {
      final int? deletedAt = mergedTombstones[entry.key];
      if (deletedAt != null && deletedAt >= primary.updatedAtMs) {
        continue;
      }
      mergedGroups[entry.key] = entry.value;
    }
    for (final MapEntry<String, List<Map<String, dynamic>>> entry in secondary.groups.entries) {
      if (mergedGroups.containsKey(entry.key)) {
        continue;
      }
      final int? deletedAt = mergedTombstones[entry.key];
      if (deletedAt != null && deletedAt >= secondary.updatedAtMs) {
        continue;
      }
      mergedGroups[entry.key] = entry.value;
    }
    for (final String surviving in mergedGroups.keys) {
      mergedTombstones.remove(surviving);
    }

    return SyncBlockRulesSection(
      updatedAtMs: max(l.updatedAtMs, r.updatedAtMs),
      groups: mergedGroups,
      deletedGroupIds: mergedTombstones,
    );
  }

  static String? _extractGalleryGid(Map<String, dynamic> item) {
    final dynamic gid = item['gid'];
    if (gid != null) {
      return gid.toString();
    }
    return _extractHistoryModelGid(item);
  }

  static String? _extractHistoryModelGid(Map<String, dynamic> item) {
    final dynamic galleryUrl = item['galleryUrl'];
    if (galleryUrl is String && galleryUrl.isNotEmpty) {
      final GalleryUrl? parsed = GalleryUrl.tryParse(galleryUrl);
      if (parsed != null) {
        return parsed.gid.toString();
      }
      return galleryUrl;
    }
    if (galleryUrl is Map && galleryUrl['gid'] != null) {
      return galleryUrl['gid'].toString();
    }
    return null;
  }

  /// Prefer whichever already-read entry has a computed `coverHash` (so visual
  /// deduplication work done on one device is reused on all devices).
  static Map<String, dynamic> _preferAlreadyReadEntry(
    Map<String, dynamic> primary,
    Map<String, dynamic> secondary,
  ) {
    final bool primaryHasHash = primary['coverHash'] != null && primary['coverHash'].toString().isNotEmpty;
    final bool secondaryHasHash = secondary['coverHash'] != null && secondary['coverHash'].toString().isNotEmpty;
    if (!primaryHasHash && secondaryHasHash) {
      return <String, dynamic>{...primary, 'coverHash': secondary['coverHash']};
    }
    return primary;
  }
}
