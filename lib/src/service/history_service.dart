import 'dart:convert';

import 'package:acervo_hc/src/database/dao/gallery_history_dao.dart';
import 'package:acervo_hc/src/database/database.dart';
import 'package:acervo_hc/src/extension/list_extension.dart';
import 'package:acervo_hc/src/model/gallery_history_model.dart';
import 'jh_service.dart';
import 'log.dart';

HistoryService historyService = HistoryService();

class HistoryService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String historyUpdateId = 'historyUpdateId';

  static const int pageSize = 100;

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<int> getPageCount() async {
    int totalCount = await GalleryHistoryDao.selectTotalCount();
    return totalCount == 0 ? 0 : (totalCount - 1) ~/ pageSize + 1;
  }

  Future<List<GalleryHistoryModel>> getByPageIndex(int pageIndex) async {
    List<GalleryHistoryV2Data> historys = await GalleryHistoryDao.selectByPageIndex(pageIndex, pageSize);
    final List<GalleryHistoryModel> parsed = <GalleryHistoryModel>[];
    for (final GalleryHistoryV2Data h in historys) {
      try {
        parsed.add(GalleryHistoryModel.fromJson(jsonDecode(h.jsonBody)));
      } catch (e) {
        log.warning('Skip unreadable history record gid=${h.gid}: $e');
      }
    }
    return parsed;
  }

  Future<List<GalleryHistoryV2Data>> getLatest10000RawHistory() async {
    return appDb.managers.galleryHistoryV2.orderBy((o) => o.lastReadTime.desc() & o.gid.desc()).limit(10000).get();
  }

  /// Optional sync listener notified when history records are added or deleted by the user.
  void Function({int? recordedGid, int? deletedGid, List<int>? clearedGids})? onChanged;

  Future<void> record(GalleryHistoryModel gallery) async {
    log.trace('Record history: ${gallery.galleryUrl.gid}');

    try {
      await GalleryHistoryDao.replaceHistory(
        GalleryHistoryV2Data(
          gid: gallery.galleryUrl.gid,
          jsonBody: jsonEncode(gallery),
          lastReadTime: DateTime.now().toString(),
        ),
      );
      onChanged?.call(recordedGid: gallery.galleryUrl.gid);
    } on Exception catch (e) {
      log.error('Record history failed!', e);
    }
  }

  Future<void> batchRecord(List<GalleryHistoryV2Data> galleries) async {
    log.trace('Batch record history, size: ${galleries.length}');

    try {
      for (List<GalleryHistoryV2Data> partition in galleries.partition(2000)) {
        await GalleryHistoryDao.batchReplaceHistory(partition);
        await Future.delayed(const Duration(milliseconds: 200));
      }
    } on Exception catch (e) {
      log.error('Record history failed!', e);
    }
  }

  Future<bool> delete(int gid) async {
    log.info('Delete history: $gid');

    final bool deleted = await GalleryHistoryDao.deleteHistory(gid) > 0;
    if (deleted) {
      onChanged?.call(deletedGid: gid);
    }
    return deleted;
  }

  Future<bool> deleteAll() async {
    log.info('Delete all historys');
    final List<int> existingGids = onChanged != null
        ? (await getLatest10000RawHistory()).map((GalleryHistoryV2Data e) => e.gid).toList()
        : const <int>[];
    final bool deleted = await GalleryHistoryDao.deleteAllHistory() > 0;
    if (deleted && existingGids.isNotEmpty) {
      onChanged?.call(clearedGids: existingGids);
    }
    return deleted;
  }
}
