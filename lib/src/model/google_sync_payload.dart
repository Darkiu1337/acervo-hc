import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:acervo_hc/src/config/google_sync_config.dart';

class GoogleSyncCategories {
  final bool appSettings;
  final bool accountsAndCookies;
  final bool favorites;
  final bool alreadyRead;
  final bool readProgress;
  final bool history;
  final bool watchedProgress;
  final bool searchAndBlockRules;

  const GoogleSyncCategories({
    this.appSettings = true,
    this.accountsAndCookies = true,
    this.favorites = true,
    this.alreadyRead = true,
    this.readProgress = true,
    this.history = true,
    this.watchedProgress = true,
    this.searchAndBlockRules = true,
  });

  bool get hasAnyEnabled =>
      appSettings ||
      accountsAndCookies ||
      favorites ||
      alreadyRead ||
      readProgress ||
      history ||
      watchedProgress ||
      searchAndBlockRules;
}

class SyncTimestampedValue {
  final int updatedAtMs;
  final String value;

  const SyncTimestampedValue({
    required this.updatedAtMs,
    required this.value,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'value': value,
      };

  factory SyncTimestampedValue.fromJson(Map<String, dynamic> json) => SyncTimestampedValue(
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        value: (json['value'] ?? '').toString(),
      );
}

class SyncEhAccount {
  final int updatedAtMs;
  final String? userSettingJson;
  final String? cookiesJson;

  const SyncEhAccount({
    required this.updatedAtMs,
    this.userSettingJson,
    this.cookiesJson,
  });

  bool get isLoggedIn => userSettingJson != null && userSettingJson!.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'userSettingJson': userSettingJson,
        'cookiesJson': cookiesJson,
      };

  factory SyncEhAccount.fromJson(Map<String, dynamic> json) => SyncEhAccount(
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        userSettingJson: json['userSettingJson'] as String?,
        cookiesJson: json['cookiesJson'] as String?,
      );
}

class SyncXlecxAccount {
  final int updatedAtMs;
  final String? phpsessid;
  final String? dleUserId;
  final String? dlePassword;
  final String? username;

  const SyncXlecxAccount({
    required this.updatedAtMs,
    this.phpsessid,
    this.dleUserId,
    this.dlePassword,
    this.username,
  });

  bool get hasSession =>
      (phpsessid != null && phpsessid!.isNotEmpty) ||
      (dleUserId != null && dleUserId!.isNotEmpty) ||
      (dlePassword != null && dlePassword!.isNotEmpty);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'phpsessid': phpsessid,
        'dleUserId': dleUserId,
        'dlePassword': dlePassword,
        'username': username,
      };

  factory SyncXlecxAccount.fromJson(Map<String, dynamic> json) => SyncXlecxAccount(
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        phpsessid: json['phpsessid'] as String?,
        dleUserId: json['dleUserId'] as String?,
        dlePassword: json['dlePassword'] as String?,
        username: json['username'] as String?,
      );
}

class SyncCollectionSection {
  final int updatedAtMs;
  final List<Map<String, dynamic>> items;
  final Map<String, int> deletedIds;

  const SyncCollectionSection({
    required this.updatedAtMs,
    required this.items,
    this.deletedIds = const <String, int>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'items': items,
        'deletedIds': deletedIds,
      };

  factory SyncCollectionSection.fromJson(Map<String, dynamic> json) => SyncCollectionSection(
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        items: _readMapList(json['items']),
        deletedIds: _readIntMap(json['deletedIds']),
      );
}

class SyncReadProgressEntry {
  final String value;
  final int updatedAtMs;

  const SyncReadProgressEntry({
    required this.value,
    required this.updatedAtMs,
  });

  int get pageIndex => int.tryParse(value) ?? 0;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'value': value,
        'updatedAtMs': updatedAtMs,
      };

  factory SyncReadProgressEntry.fromJson(Map<String, dynamic> json) => SyncReadProgressEntry(
        value: (json['value'] ?? '0').toString(),
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      );
}

class SyncHistoryEntry {
  final int gid;
  final String jsonBody;
  final String lastReadTime;

  const SyncHistoryEntry({
    required this.gid,
    required this.jsonBody,
    required this.lastReadTime,
  });

  int get lastReadTimeMs => DateTime.tryParse(lastReadTime)?.millisecondsSinceEpoch ?? 0;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'gid': gid,
        'jsonBody': jsonBody,
        'lastReadTime': lastReadTime,
      };

  factory SyncHistoryEntry.fromJson(Map<String, dynamic> json) => SyncHistoryEntry(
        gid: (json['gid'] as num).toInt(),
        jsonBody: (json['jsonBody'] ?? '').toString(),
        lastReadTime: (json['lastReadTime'] ?? '').toString(),
      );
}

class SyncHistorySection {
  final int updatedAtMs;
  final List<SyncHistoryEntry> items;
  final Map<String, int> deletedIds;

  const SyncHistorySection({
    required this.updatedAtMs,
    required this.items,
    this.deletedIds = const <String, int>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'items': items.map((SyncHistoryEntry e) => e.toJson()).toList(),
        'deletedIds': deletedIds,
      };

  factory SyncHistorySection.fromJson(Map<String, dynamic> json) {
    final List<SyncHistoryEntry> entries = <SyncHistoryEntry>[];
    final dynamic raw = json['items'];
    if (raw is List) {
      for (final dynamic item in raw) {
        if (item is Map) {
          try {
            entries.add(SyncHistoryEntry.fromJson(Map<String, dynamic>.from(item)));
          } catch (_) {}
        }
      }
    }
    return SyncHistorySection(
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      items: entries,
      deletedIds: _readIntMap(json['deletedIds']),
    );
  }
}

class SyncWatchedSection {
  final int updatedAtMs;
  final List<int> seenGids;
  final List<Map<String, dynamic>> bookmarks;
  final Map<String, dynamic>? lastAnchor;
  final Map<String, int> deletedBookmarkIds;

  const SyncWatchedSection({
    required this.updatedAtMs,
    required this.seenGids,
    required this.bookmarks,
    this.lastAnchor,
    this.deletedBookmarkIds = const <String, int>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'seenGids': seenGids,
        'bookmarks': bookmarks,
        'lastAnchor': lastAnchor,
        'deletedBookmarkIds': deletedBookmarkIds,
      };

  factory SyncWatchedSection.fromJson(Map<String, dynamic> json) {
    final List<int> seen = <int>[];
    if (json['seenGids'] is List) {
      for (final dynamic item in json['seenGids'] as List) {
        if (item is num) {
          seen.add(item.toInt());
        }
      }
    }
    return SyncWatchedSection(
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      seenGids: seen,
      bookmarks: _readMapList(json['bookmarks']),
      lastAnchor: json['lastAnchor'] is Map ? Map<String, dynamic>.from(json['lastAnchor'] as Map) : null,
      deletedBookmarkIds: _readIntMap(json['deletedBookmarkIds']),
    );
  }
}

class SyncQuickSearchSection {
  final int updatedAtMs;
  final Map<String, dynamic> entries;
  final Map<String, int> deletedNames;

  const SyncQuickSearchSection({
    required this.updatedAtMs,
    required this.entries,
    this.deletedNames = const <String, int>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'entries': entries,
        'deletedNames': deletedNames,
      };

  factory SyncQuickSearchSection.fromJson(Map<String, dynamic> json) => SyncQuickSearchSection(
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        entries: json['entries'] is Map ? Map<String, dynamic>.from(json['entries'] as Map) : <String, dynamic>{},
        deletedNames: _readIntMap(json['deletedNames']),
      );
}

class SyncStringListSection {
  final int updatedAtMs;
  final List<String> items;

  const SyncStringListSection({
    required this.updatedAtMs,
    required this.items,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'items': items,
      };

  factory SyncStringListSection.fromJson(Map<String, dynamic> json) {
    final List<String> list = <String>[];
    if (json['items'] is List) {
      for (final dynamic item in json['items'] as List) {
        if (item != null) {
          list.add(item.toString());
        }
      }
    }
    return SyncStringListSection(
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      items: list,
    );
  }
}

class SyncBlockRulesSection {
  final int updatedAtMs;
  final Map<String, List<Map<String, dynamic>>> groups;
  final Map<String, int> deletedGroupIds;

  const SyncBlockRulesSection({
    required this.updatedAtMs,
    required this.groups,
    this.deletedGroupIds = const <String, int>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'updatedAtMs': updatedAtMs,
        'groups': groups,
        'deletedGroupIds': deletedGroupIds,
      };

  factory SyncBlockRulesSection.fromJson(Map<String, dynamic> json) {
    final Map<String, List<Map<String, dynamic>>> parsedGroups = <String, List<Map<String, dynamic>>>{};
    if (json['groups'] is Map) {
      (json['groups'] as Map).forEach((dynamic k, dynamic v) {
        parsedGroups[k.toString()] = _readMapList(v);
      });
    }
    return SyncBlockRulesSection(
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      groups: parsedGroups,
      deletedGroupIds: _readIntMap(json['deletedGroupIds']),
    );
  }
}

/// Complete sync snapshot persisted as gzipped JSON in Google Drive `appDataFolder`.
class GoogleSyncPayload {
  final int schemaVersion;
  final int updatedAtMs;
  final String sourceDeviceId;

  final Map<String, SyncTimestampedValue> appSettings;
  final SyncEhAccount? ehAccount;
  final SyncXlecxAccount? xlecxAccount;
  final SyncCollectionSection? localFavorites;
  final SyncTimestampedValue? ehFavoriteMeta;
  final SyncCollectionSection? alreadyRead;
  final Map<String, SyncReadProgressEntry> readProgress;
  final SyncHistorySection? history;
  final SyncWatchedSection? watchedProgress;
  final SyncQuickSearchSection? quickSearch;
  final SyncStringListSection? searchHistory;
  final SyncStringListSection? xlecxRecentSearches;
  final SyncBlockRulesSection? blockRules;
  final SyncTimestampedValue? builtInBlockedUser;

  const GoogleSyncPayload({
    this.schemaVersion = GoogleSyncConfig.payloadSchemaVersion,
    required this.updatedAtMs,
    required this.sourceDeviceId,
    this.appSettings = const <String, SyncTimestampedValue>{},
    this.ehAccount,
    this.xlecxAccount,
    this.localFavorites,
    this.ehFavoriteMeta,
    this.alreadyRead,
    this.readProgress = const <String, SyncReadProgressEntry>{},
    this.history,
    this.watchedProgress,
    this.quickSearch,
    this.searchHistory,
    this.xlecxRecentSearches,
    this.blockRules,
    this.builtInBlockedUser,
  });

  Map<String, dynamic> toContentJson() => <String, dynamic>{
        'appSettings': appSettings.map((String k, SyncTimestampedValue v) => MapEntry<String, dynamic>(k, v.toJson())),
        if (ehAccount != null) 'ehAccount': ehAccount!.toJson(),
        if (xlecxAccount != null) 'xlecxAccount': xlecxAccount!.toJson(),
        if (localFavorites != null) 'localFavorites': localFavorites!.toJson(),
        if (ehFavoriteMeta != null) 'ehFavoriteMeta': ehFavoriteMeta!.toJson(),
        if (alreadyRead != null) 'alreadyRead': alreadyRead!.toJson(),
        'readProgress': readProgress.map((String k, SyncReadProgressEntry v) => MapEntry<String, dynamic>(k, v.toJson())),
        if (history != null) 'history': history!.toJson(),
        if (watchedProgress != null) 'watchedProgress': watchedProgress!.toJson(),
        if (quickSearch != null) 'quickSearch': quickSearch!.toJson(),
        if (searchHistory != null) 'searchHistory': searchHistory!.toJson(),
        if (xlecxRecentSearches != null) 'xlecxRecentSearches': xlecxRecentSearches!.toJson(),
        if (blockRules != null) 'blockRules': blockRules!.toJson(),
        if (builtInBlockedUser != null) 'builtInBlockedUser': builtInBlockedUser!.toJson(),
      };

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schemaVersion': schemaVersion,
        'updatedAtMs': updatedAtMs,
        'sourceDeviceId': sourceDeviceId,
        ...toContentJson(),
      };

  factory GoogleSyncPayload.fromJson(Map<String, dynamic> json) {
    final Map<String, SyncTimestampedValue> settingsMap = <String, SyncTimestampedValue>{};
    if (json['appSettings'] is Map) {
      (json['appSettings'] as Map).forEach((dynamic k, dynamic v) {
        if (v is Map) {
          settingsMap[k.toString()] = SyncTimestampedValue.fromJson(Map<String, dynamic>.from(v));
        }
      });
    }

    final Map<String, SyncReadProgressEntry> readProgressMap = <String, SyncReadProgressEntry>{};
    if (json['readProgress'] is Map) {
      (json['readProgress'] as Map).forEach((dynamic k, dynamic v) {
        if (v is Map) {
          readProgressMap[k.toString()] = SyncReadProgressEntry.fromJson(Map<String, dynamic>.from(v));
        }
      });
    }

    return GoogleSyncPayload(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      sourceDeviceId: (json['sourceDeviceId'] ?? '').toString(),
      appSettings: settingsMap,
      ehAccount: json['ehAccount'] is Map ? SyncEhAccount.fromJson(Map<String, dynamic>.from(json['ehAccount'] as Map)) : null,
      xlecxAccount: json['xlecxAccount'] is Map ? SyncXlecxAccount.fromJson(Map<String, dynamic>.from(json['xlecxAccount'] as Map)) : null,
      localFavorites:
          json['localFavorites'] is Map ? SyncCollectionSection.fromJson(Map<String, dynamic>.from(json['localFavorites'] as Map)) : null,
      ehFavoriteMeta:
          json['ehFavoriteMeta'] is Map ? SyncTimestampedValue.fromJson(Map<String, dynamic>.from(json['ehFavoriteMeta'] as Map)) : null,
      alreadyRead: json['alreadyRead'] is Map ? SyncCollectionSection.fromJson(Map<String, dynamic>.from(json['alreadyRead'] as Map)) : null,
      readProgress: readProgressMap,
      history: json['history'] is Map ? SyncHistorySection.fromJson(Map<String, dynamic>.from(json['history'] as Map)) : null,
      watchedProgress:
          json['watchedProgress'] is Map ? SyncWatchedSection.fromJson(Map<String, dynamic>.from(json['watchedProgress'] as Map)) : null,
      quickSearch:
          json['quickSearch'] is Map ? SyncQuickSearchSection.fromJson(Map<String, dynamic>.from(json['quickSearch'] as Map)) : null,
      searchHistory:
          json['searchHistory'] is Map ? SyncStringListSection.fromJson(Map<String, dynamic>.from(json['searchHistory'] as Map)) : null,
      xlecxRecentSearches: json['xlecxRecentSearches'] is Map
          ? SyncStringListSection.fromJson(Map<String, dynamic>.from(json['xlecxRecentSearches'] as Map))
          : null,
      blockRules: json['blockRules'] is Map ? SyncBlockRulesSection.fromJson(Map<String, dynamic>.from(json['blockRules'] as Map)) : null,
      builtInBlockedUser: json['builtInBlockedUser'] is Map
          ? SyncTimestampedValue.fromJson(Map<String, dynamic>.from(json['builtInBlockedUser'] as Map))
          : null,
    );
  }

  /// Encodes this payload to gzip-compressed UTF-8 JSON bytes.
  Uint8List toGzipBytes() {
    final List<int> utf8Bytes = utf8.encode(jsonEncode(toJson()));
    final List<int>? compressed = GZipEncoder().encode(utf8Bytes);
    return Uint8List.fromList(compressed ?? utf8Bytes);
  }

  /// Decodes either gzip-compressed or plain UTF-8 JSON bytes into a payload.
  static GoogleSyncPayload fromBytes(Uint8List bytes) {
    List<int> rawBytes = bytes;
    if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
      rawBytes = GZipDecoder().decodeBytes(bytes);
    }
    final String jsonStr = utf8.decode(rawBytes);
    final Map<String, dynamic> map = Map<String, dynamic>.from(jsonDecode(jsonStr) as Map);
    return GoogleSyncPayload.fromJson(map);
  }
}

List<Map<String, dynamic>> _readMapList(dynamic raw) {
  final List<Map<String, dynamic>> result = <Map<String, dynamic>>[];
  if (raw is List) {
    for (final dynamic item in raw) {
      if (item is Map) {
        result.add(Map<String, dynamic>.from(item));
      }
    }
  }
  return result;
}

Map<String, int> _readIntMap(dynamic raw) {
  final Map<String, int> result = <String, int>{};
  if (raw is Map) {
    raw.forEach((dynamic k, dynamic v) {
      if (v is num) {
        result[k.toString()] = v.toInt();
      }
    });
  }
  return result;
}
