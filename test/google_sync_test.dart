import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:acervo_hc/src/enum/config_enum.dart';
import 'package:acervo_hc/src/model/google_sync_payload.dart';
import 'package:acervo_hc/src/network/google_drive_client.dart';
import 'package:acervo_hc/src/service/google_sync_merger.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('GoogleSyncPayload serialization', () {
    test('round-trips through gzip bytes and supports plain UTF-8 JSON', () {
      const GoogleSyncPayload original = GoogleSyncPayload(
        updatedAtMs: 1700000000000,
        sourceDeviceId: 'device-a',
        appSettings: <String, SyncTimestampedValue>{
          'styleSetting': SyncTimestampedValue(updatedAtMs: 1000, value: '{"themeMode":2}'),
        },
        ehAccount: SyncEhAccount(
          updatedAtMs: 2000,
          userSettingJson: '{"userName":"tester","ipbMemberId":42}',
          cookiesJson: '["ipb_member_id=42"]',
        ),
        xlecxAccount: SyncXlecxAccount(
          updatedAtMs: 2100,
          phpsessid: 'sess',
          dleUserId: '7',
          dlePassword: 'hash',
          username: 'tester',
        ),
        readProgress: <String, SyncReadProgressEntry>{
          '12345': SyncReadProgressEntry(value: '18', updatedAtMs: 3000),
        },
      );

      final Uint8List gzipBytes = original.toGzipBytes();
      expect(gzipBytes[0], 0x1f);
      expect(gzipBytes[1], 0x8b);

      final GoogleSyncPayload fromGzip = GoogleSyncPayload.fromBytes(gzipBytes);
      expect(GoogleSyncMerger.contentEquals(original, fromGzip), isTrue);
      expect(fromGzip.ehAccount?.userSettingJson, original.ehAccount?.userSettingJson);
      expect(fromGzip.xlecxAccount?.username, 'tester');
      expect(fromGzip.readProgress['12345']?.pageIndex, 18);

      final Uint8List plainBytes = Uint8List.fromList(utf8.encode(jsonEncode(original.toJson())));
      final GoogleSyncPayload fromPlain = GoogleSyncPayload.fromBytes(plainBytes);
      expect(GoogleSyncMerger.contentEquals(original, fromPlain), isTrue);
    });
  });

  group('Device-local setting field sanitization', () {
    test('strips local paths from downloadSetting before upload and preserves them on apply', () {
      final String localJson = jsonEncode(<String, dynamic>{
        'downloadPath': 'C:\\Users\\Alice\\Downloads',
        'extraGalleryScanPath': <String>['C:\\Local'],
        'singleImageSavePath': 'C:\\Saved',
        'downloadOriginalImageByDefault': false,
        'downloadTaskConcurrency': 6,
      });

      final String stripped = GoogleSyncMerger.stripDeviceLocalFields(ConfigEnum.downloadSetting.key, localJson);
      final Map<String, dynamic> strippedMap = Map<String, dynamic>.from(jsonDecode(stripped) as Map);
      expect(strippedMap.containsKey('downloadPath'), isFalse);
      expect(strippedMap.containsKey('extraGalleryScanPath'), isFalse);
      expect(strippedMap.containsKey('singleImageSavePath'), isFalse);
      expect(strippedMap['downloadTaskConcurrency'], 6);

      final String remoteJson = jsonEncode(<String, dynamic>{
        'downloadPath': '/home/bob/downloads',
        'downloadOriginalImageByDefault': true,
        'downloadTaskConcurrency': 10,
      });

      final String applied = GoogleSyncMerger.applyRemotePreservingDeviceLocalFields(
        ConfigEnum.downloadSetting.key,
        localJson: localJson,
        remoteJson: remoteJson,
      );
      final Map<String, dynamic> appliedMap = Map<String, dynamic>.from(jsonDecode(applied) as Map);
      expect(appliedMap['downloadPath'], 'C:\\Users\\Alice\\Downloads');
      expect(appliedMap['singleImageSavePath'], 'C:\\Saved');
      expect(appliedMap['downloadOriginalImageByDefault'], isTrue);
      expect(appliedMap['downloadTaskConcurrency'], 10);
    });

    test('preserves local layout in styleSetting and external viewer path in readSetting', () {
      final String localStyle = jsonEncode(<String, dynamic>{'themeMode': 1, 'layout': 3});
      final String remoteStyle = jsonEncode(<String, dynamic>{'themeMode': 2, 'layout': 1});
      final Map<String, dynamic> mergedStyle = Map<String, dynamic>.from(
        jsonDecode(GoogleSyncMerger.applyRemotePreservingDeviceLocalFields(
          ConfigEnum.styleSetting.key,
          localJson: localStyle,
          remoteJson: remoteStyle,
        )) as Map,
      );
      expect(mergedStyle['themeMode'], 2);
      expect(mergedStyle['layout'], 3);

      final String localRead = jsonEncode(<String, dynamic>{
        'thirdPartyViewerPath': '/usr/bin/qimgv',
        'useThirdPartyViewer': true,
        'enableNeuralUpscale': false,
      });
      final String remoteRead = jsonEncode(<String, dynamic>{
        'thirdPartyViewerPath': 'C:\\viewer.exe',
        'useThirdPartyViewer': false,
        'enableNeuralUpscale': true,
      });
      final Map<String, dynamic> mergedRead = Map<String, dynamic>.from(
        jsonDecode(GoogleSyncMerger.applyRemotePreservingDeviceLocalFields(
          ConfigEnum.readSetting.key,
          localJson: localRead,
          remoteJson: remoteRead,
        )) as Map,
      );
      expect(mergedRead['thirdPartyViewerPath'], '/usr/bin/qimgv');
      expect(mergedRead['useThirdPartyViewer'], isTrue);
      expect(mergedRead['enableNeuralUpscale'], isTrue);
    });
  });

  group('GoogleSyncMerger.merge', () {
    const int nowMs = 1700000000000;

    test('merges settings by newest timestamp and accounts safely for fresh device', () {
      const GoogleSyncPayload freshLocal = GoogleSyncPayload(
        updatedAtMs: nowMs,
        sourceDeviceId: 'new-device',
        appSettings: <String, SyncTimestampedValue>{
          'styleSetting': SyncTimestampedValue(updatedAtMs: 100, value: '{"themeMode":1}'),
          'mouseSetting': SyncTimestampedValue(updatedAtMs: 500, value: '{"wheelScrollSpeed":5}'),
        },
        ehAccount: SyncEhAccount(updatedAtMs: 0),
        xlecxAccount: SyncXlecxAccount(updatedAtMs: 0),
      );

      const GoogleSyncPayload remote = GoogleSyncPayload(
        updatedAtMs: nowMs - 1000,
        sourceDeviceId: 'old-device',
        appSettings: <String, SyncTimestampedValue>{
          'styleSetting': SyncTimestampedValue(updatedAtMs: 400, value: '{"themeMode":2}'),
          'mouseSetting': SyncTimestampedValue(updatedAtMs: 200, value: '{"wheelScrollSpeed":2}'),
        },
        ehAccount: SyncEhAccount(
          updatedAtMs: 300,
          userSettingJson: '{"ipbMemberId":99}',
          cookiesJson: '["ipb_member_id=99"]',
        ),
        xlecxAccount: SyncXlecxAccount(
          updatedAtMs: 300,
          phpsessid: 'abc',
          username: 'alice',
        ),
      );

      final GoogleSyncPayload merged = GoogleSyncMerger.merge(
        local: freshLocal,
        remote: remote,
        enabled: const GoogleSyncCategories(),
        deviceId: 'new-device',
        nowMs: nowMs,
      );

      expect(merged.appSettings['styleSetting']?.value, '{"themeMode":2}');
      expect(merged.appSettings['mouseSetting']?.value, '{"wheelScrollSpeed":5}');
      expect(merged.ehAccount?.isLoggedIn, isTrue);
      expect(merged.xlecxAccount?.username, 'alice');
    });

    test('merges local favorites with tombstones and supports re-adding', () {
      final GoogleSyncPayload local = GoogleSyncPayload(
        updatedAtMs: nowMs,
        sourceDeviceId: 'dev-1',
        localFavorites: SyncCollectionSection(
          updatedAtMs: nowMs - 100,
          items: <Map<String, dynamic>>[
            <String, dynamic>{'gid': 1, 'title': 'A'},
            <String, dynamic>{'gid': 3, 'title': 'C-readded'},
          ],
          deletedIds: <String, int>{'2': nowMs - 50},
        ),
      );

      final GoogleSyncPayload remote = GoogleSyncPayload(
        updatedAtMs: nowMs - 500,
        sourceDeviceId: 'dev-2',
        localFavorites: SyncCollectionSection(
          updatedAtMs: nowMs - 500,
          items: <Map<String, dynamic>>[
            <String, dynamic>{'gid': 2, 'title': 'B-deleted'},
            <String, dynamic>{'gid': 4, 'title': 'D'},
          ],
          deletedIds: <String, int>{'3': nowMs - 600},
        ),
      );

      final GoogleSyncPayload merged = GoogleSyncMerger.merge(
        local: local,
        remote: remote,
        enabled: const GoogleSyncCategories(),
        deviceId: 'dev-1',
        nowMs: nowMs,
      );

      final List<int> gids = merged.localFavorites!.items.map((Map<String, dynamic> e) => e['gid'] as int).toList();
      expect(gids, containsAll(<int>[1, 3, 4]));
      expect(gids, isNot(contains(2)));
      expect(merged.localFavorites!.deletedIds.containsKey('2'), isTrue);
      expect(merged.localFavorites!.deletedIds.containsKey('3'), isFalse);
    });

    test('merges already-read across E-Hentai, Xlecx, and nhentai and preserves coverHash', () {
      final GoogleSyncPayload local = GoogleSyncPayload(
        updatedAtMs: nowMs,
        sourceDeviceId: 'dev-1',
        alreadyRead: SyncCollectionSection(
          updatedAtMs: nowMs - 100,
          items: <Map<String, dynamic>>[
            <String, dynamic>{
              'galleryUrl': 'https://e-hentai.org/g/1001/abcdef1234/',
              'title': 'EH Work',
            },
            <String, dynamic>{
              'galleryUrl': 'https://xlecx.one/555-comic.html',
              'title': 'Xlecx Work',
            },
          ],
        ),
      );

      final GoogleSyncPayload remote = GoogleSyncPayload(
        updatedAtMs: nowMs - 200,
        sourceDeviceId: 'dev-2',
        alreadyRead: SyncCollectionSection(
          updatedAtMs: nowMs - 200,
          items: <Map<String, dynamic>>[
            <String, dynamic>{
              'galleryUrl': 'https://e-hentai.org/g/1001/abcdef1234/',
              'title': 'EH Work',
              'coverHash': '0123456789abcdef0123456789abcdef',
            },
            <String, dynamic>{
              'galleryUrl': 'https://nhentai.net/g/77777/',
              'title': 'NH Work',
            },
          ],
        ),
      );

      final GoogleSyncPayload merged = GoogleSyncMerger.merge(
        local: local,
        remote: remote,
        enabled: const GoogleSyncCategories(),
        deviceId: 'dev-1',
        nowMs: nowMs,
      );

      expect(merged.alreadyRead!.items.length, 3);
      final Map<String, dynamic> ehEntry = merged.alreadyRead!.items.firstWhere(
        (Map<String, dynamic> e) => (e['galleryUrl'] as String).contains('1001'),
      );
      expect(ehEntry['coverHash'], '0123456789abcdef0123456789abcdef');
    });

    test('merges read progress, history, watched, quick search, and block rules', () {
      final GoogleSyncPayload local = GoogleSyncPayload(
        updatedAtMs: nowMs,
        sourceDeviceId: 'dev-1',
        readProgress: const <String, SyncReadProgressEntry>{
          '100': SyncReadProgressEntry(value: '12', updatedAtMs: 500),
          '200': SyncReadProgressEntry(value: '8', updatedAtMs: 500),
        },
        history: SyncHistorySection(
          updatedAtMs: nowMs,
          items: const <SyncHistoryEntry>[
            SyncHistoryEntry(gid: 10, jsonBody: '{}', lastReadTime: '2026-01-02 10:00:00.000'),
          ],
          deletedIds: <String, int>{'20': DateTime.parse('2026-01-03 00:00:00.000').millisecondsSinceEpoch},
        ),
        watchedProgress: SyncWatchedSection(
          updatedAtMs: nowMs,
          seenGids: const <int>[1, 2],
          bookmarks: const <Map<String, dynamic>>[
            <String, dynamic>{'gid': 50, 'title': 'BM1', 'createdAtMs': 1000},
          ],
          lastAnchor: const <String, dynamic>{'gid': 2, 'title': 'A2', 'createdAtMs': 2000},
        ),
        quickSearch: SyncQuickSearchSection(
          updatedAtMs: nowMs,
          entries: const <String, dynamic>{'qs1': <String, dynamic>{'keyword': 'a'}},
          deletedNames: <String, int>{'qsRemoved': nowMs - 10},
        ),
        searchHistory: SyncStringListSection(updatedAtMs: nowMs, items: const <String>['new', 'shared']),
        blockRules: SyncBlockRulesSection(
          updatedAtMs: nowMs,
          groups: const <String, List<Map<String, dynamic>>>{
            'g1': <Map<String, dynamic>>[<String, dynamic>{'expression': 'spam'}],
          },
          deletedGroupIds: <String, int>{'gDeleted': nowMs - 10},
        ),
      );

      final GoogleSyncPayload remote = GoogleSyncPayload(
        updatedAtMs: nowMs - 1000,
        sourceDeviceId: 'dev-2',
        readProgress: const <String, SyncReadProgressEntry>{
          '100': SyncReadProgressEntry(value: '25', updatedAtMs: 600),
          '200': SyncReadProgressEntry(value: '15', updatedAtMs: 500),
        },
        history: const SyncHistorySection(
          updatedAtMs: nowMs - 1000,
          items: <SyncHistoryEntry>[
            SyncHistoryEntry(gid: 10, jsonBody: '{"old":true}', lastReadTime: '2026-01-01 10:00:00.000'),
            SyncHistoryEntry(gid: 20, jsonBody: '{}', lastReadTime: '2026-01-02 10:00:00.000'),
            SyncHistoryEntry(gid: 30, jsonBody: '{}', lastReadTime: '2026-01-02 12:00:00.000'),
          ],
        ),
        watchedProgress: const SyncWatchedSection(
          updatedAtMs: nowMs - 1000,
          seenGids: <int>[2, 3],
          bookmarks: <Map<String, dynamic>>[
            <String, dynamic>{'gid': 60, 'title': 'BM2', 'createdAtMs': 1500},
          ],
          lastAnchor: <String, dynamic>{'gid': 3, 'title': 'A3', 'createdAtMs': 3000},
        ),
        quickSearch: const SyncQuickSearchSection(
          updatedAtMs: nowMs - 1000,
          entries: <String, dynamic>{
            'qsRemoved': <String, dynamic>{'keyword': 'old'},
            'qs2': <String, dynamic>{'keyword': 'b'},
          },
        ),
        searchHistory: const SyncStringListSection(updatedAtMs: nowMs - 1000, items: <String>['shared', 'older']),
        blockRules: const SyncBlockRulesSection(
          updatedAtMs: nowMs - 1000,
          groups: <String, List<Map<String, dynamic>>>{
            'gDeleted': <Map<String, dynamic>>[<String, dynamic>{'expression': 'old'}],
            'g2': <Map<String, dynamic>>[<String, dynamic>{'expression': 'ads'}],
          },
        ),
      );

      final GoogleSyncPayload merged = GoogleSyncMerger.merge(
        local: local,
        remote: remote,
        enabled: const GoogleSyncCategories(),
        deviceId: 'dev-1',
        nowMs: nowMs,
      );

      expect(merged.readProgress['100']?.value, '25');
      expect(merged.readProgress['200']?.value, '15');

      expect(merged.history!.items.map((SyncHistoryEntry e) => e.gid).toList(), <int>[30, 10]);

      expect(merged.watchedProgress!.seenGids, <int>[2, 3, 1]);
      expect(merged.watchedProgress!.bookmarks.map((Map<String, dynamic> b) => b['gid']).toList(), <int>[60, 50]);
      expect(merged.watchedProgress!.lastAnchor?['gid'], 3);

      expect(merged.quickSearch!.entries.keys.toList(), <String>['qs1', 'qs2']);
      expect(merged.searchHistory!.items, <String>['new', 'shared', 'older']);
      expect(merged.blockRules!.groups.keys.toSet(), <String>{'g1', 'g2'});
    });

    test('preserves remote sections intact when category is disabled locally', () {
      const GoogleSyncPayload local = GoogleSyncPayload(
        updatedAtMs: nowMs,
        sourceDeviceId: 'dev-1',
        ehAccount: SyncEhAccount(updatedAtMs: nowMs),
      );
      const GoogleSyncPayload remote = GoogleSyncPayload(
        updatedAtMs: nowMs - 100,
        sourceDeviceId: 'dev-2',
        ehAccount: SyncEhAccount(updatedAtMs: nowMs - 100, userSettingJson: '{"ipbMemberId":7}'),
      );

      final GoogleSyncPayload merged = GoogleSyncMerger.merge(
        local: local,
        remote: remote,
        enabled: const GoogleSyncCategories(accountsAndCookies: false),
        deviceId: 'dev-1',
        nowMs: nowMs,
      );

      expect(merged.ehAccount?.userSettingJson, '{"ipbMemberId":7}');
    });
  });

  group('GoogleDriveClient', () {
    test('lists, downloads, creates, updates, and handles 404 fallback on patch', () async {
      final List<String> seenRequests = <String>[];
      final Dio dio = Dio()
        ..httpClientAdapter = _StubAdapter((RequestOptions options) async {
          seenRequests.add('${options.method} ${options.uri.path}?${options.uri.query}');
          if (options.method == 'GET' && options.uri.path.endsWith('/files')) {
            return ResponseBody.fromString(
              jsonEncode(<String, dynamic>{
                'files': <Map<String, dynamic>>[
                  <String, dynamic>{'id': 'file-1', 'name': 'acervo_hc_sync_v1.json.gz', 'size': '128'},
                ],
              }),
              200,
              headers: <String, List<String>>{
                Headers.contentTypeHeader: <String>[Headers.jsonContentType],
              },
            );
          }
          if (options.method == 'GET' && options.uri.path.endsWith('/files/file-1')) {
            return ResponseBody.fromBytes(Uint8List.fromList(<int>[1, 2, 3]), 200);
          }
          if (options.method == 'PATCH' && options.uri.path.endsWith('/files/missing-id')) {
            return ResponseBody.fromString(
              jsonEncode(<String, dynamic>{
                'error': <String, dynamic>{'message': 'File not found'},
              }),
              404,
              headers: <String, List<String>>{
                Headers.contentTypeHeader: <String>[Headers.jsonContentType],
              },
            );
          }
          if (options.method == 'POST' && options.uri.path.endsWith('/files')) {
            return ResponseBody.fromString(
              jsonEncode(<String, dynamic>{'id': 'file-new', 'name': 'acervo_hc_sync_v1.json.gz', 'size': '5'}),
              200,
              headers: <String, List<String>>{
                Headers.contentTypeHeader: <String>[Headers.jsonContentType],
              },
            );
          }
          return ResponseBody.fromString('', 204);
        });

      final GoogleDriveClient client = GoogleDriveClient(dio: dio);

      final List<GoogleDriveFileMeta> files = await client.listSyncFiles(
        accessToken: 'tok',
        fileName: 'acervo_hc_sync_v1.json.gz',
      );
      expect(files.length, 1);
      expect(files.first.id, 'file-1');
      expect(files.first.sizeBytes, 128);

      final Uint8List bytes = await client.downloadFileBytes(accessToken: 'tok', fileId: 'file-1');
      expect(bytes, <int>[1, 2, 3]);

      final GoogleDriveFileMeta recreated = await client.uploadFileBytes(
        accessToken: 'tok',
        existingFileId: 'missing-id',
        fileName: 'acervo_hc_sync_v1.json.gz',
        bytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
      );
      expect(recreated.id, 'file-new');
      expect(seenRequests.any((String r) => r.startsWith('PATCH ')), isTrue);
      expect(seenRequests.any((String r) => r.startsWith('POST ')), isTrue);
    });
  });
}
