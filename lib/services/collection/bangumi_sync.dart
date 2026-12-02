import 'package:baka/api/bangumi_account_api.dart';
import 'dart:convert';
import 'package:baka/models/collection.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/services/collection/collection_repository.dart';

class BangumiSyncReport {
  const BangumiSyncReport({
    required this.imported,
    required this.exported,
    required this.unchanged,
    required this.skippedDeletions,
    required this.conflicts,
    required this.failed,
  });

  final int imported;
  final int exported;
  final int unchanged;
  final int skippedDeletions;
  final int conflicts;
  final int failed;

  int get total => imported + exported + unchanged + skippedDeletions + failed;

  String get summary {
    final parts = <String>[
      if (imported > 0) '导入 $imported',
      if (exported > 0) '上传 $exported',
      if (unchanged > 0) '无需更新 $unchanged',
      if (skippedDeletions > 0) '保留单端删除 $skippedDeletions',
      if (conflicts > 0) '冲突 $conflicts（以 Bangumi 为准）',
      if (failed > 0) '失败 $failed',
    ];
    return parts.isEmpty ? '没有可同步的追番记录' : parts.join('，');
  }
}

late BangumiSyncService bangumiSync;

class BangumiSyncService {
  BangumiSyncService(this.session, this.collections);
  final BangumiSession session;
  final CollectionRepository collections;

  Future<BangumiSyncReport>? _running;
  Future<BangumiSyncReport> sync({void Function(String)? onProgress}) =>
      _running ??= _sync(onProgress: onProgress).whenComplete(() {
        _running = null;
      });
  Future<BangumiSyncReport> _sync({void Function(String)? onProgress}) async {
    final revision = session.generation;
    final accountRevision = collections.session.generation;
    void checkAccount() {
      session.ensureCurrent(revision);
      if (accountRevision != collections.session.generation) {
        throw const BangumiSyncException('AniBaka 账号已变更');
      }
    }

    final token = await session.accessToken();
    if (token.isEmpty) {
      throw const BangumiSyncException('请先连接 Bangumi 账号');
    }
    onProgress?.call('正在读取 Bangumi 追番记录…');
    var user = session.account;
    if (user == null) {
      user = await session.api.getMe(token);
      checkAccount();
      await session.preferences.setString(
        BangumiSession.accountKey,
        jsonEncode(user.toJson()),
      );
    }
    await collections.syncPending();
    checkAccount();
    final remote = await session.api.getAnimeCollections(token, user.username);
    checkAccount();
    onProgress?.call(
      collections.isLocalMode ? '正在读取本机追番记录…' : '正在读取 AniBaka 追番记录…',
    );
    final local = await collections.getAll(refreshBangumi: false);
    checkAccount();

    final items = <int, ({AnimeCollection? remote, AnimeCollection? local})>{
      for (final item in remote) item.bgmId!: (remote: item, local: null),
    };
    for (final item in local) {
      final id = item.bgmId;
      if (id == null || id <= 0) continue;
      if (collections.isLocalMode &&
          item.bgmSyncOwner != null &&
          item.bgmSyncOwner != user.username) {
        continue;
      }
      items[id] = (remote: items[id]?.remote, local: item);
    }
    final ids = items.keys.toList()..sort();
    final imports = <AnimeCollection>[];
    var importedToServer = false;
    final snapshots = session.loadSnapshots();
    final pendingPush = session.loadPendingPush();
    var imported = 0;
    var exported = 0;
    var unchanged = 0;
    var skippedDeletions = 0;
    var conflicts = 0;
    var failed = 0;
    Object? firstError;

    for (var index = 0; index < ids.length; index++) {
      checkAccount();
      final id = ids[index];
      if (collections.hasPendingSync(id)) {
        failed++;
        continue;
      }
      final pair = items[id]!;
      final remoteItem = pair.remote;
      final localItem = pair.local;
      onProgress?.call('正在同步 ${index + 1}/${ids.length}…');

      final remoteFingerprint = remoteItem == null
          ? null
          : localCollectionFingerprint(remoteItem);
      final localFingerprint = localItem == null
          ? null
          : localCollectionFingerprint(localItem);
      final previous = snapshots['$id'];

      if (previous != null &&
          ((remoteItem == null && localFingerprint == previous) ||
              (localItem == null && remoteFingerprint == previous))) {
        pendingPush.remove(id);
        skippedDeletions++;
        continue;
      }

      if (remoteFingerprint == localFingerprint && remoteFingerprint != null) {
        if (collections.isLocalMode &&
            localItem != null &&
            localItem.bgmSyncOwner != user.username) {
          imports.add(localItem);
        }
        snapshots['$id'] = remoteFingerprint;
        pendingPush.remove(id);
        unchanged++;
        continue;
      }

      final preferLocal =
          pendingPush.contains(id) ||
          (previous != null &&
              localFingerprint != null &&
              localFingerprint != previous &&
              remoteFingerprint == previous);

      try {
        if (remoteItem == null || (localItem != null && preferLocal)) {
          if (localItem == null) continue;
          await session.api.putCollection(token, localItem);
          checkAccount();
          if (localItem.epWatched != null &&
              localItem.epWatched != remoteItem?.epWatched) {
            await session.api.putEpisodeProgress(
              token,
              id,
              localItem.epWatched!,
            );
          }
          snapshots['$id'] = localFingerprint!;
          checkAccount();
          await collections.markSynced(id);
          pendingPush.remove(id);
          exported++;
        } else {
          final localChanged = previous != null && localFingerprint != previous;
          final remoteChanged =
              previous != null && remoteFingerprint != previous;
          if (localChanged && remoteChanged) conflicts++;
          final collection = remoteItem;
          if (collections.isLocalMode) {
            imports.add(collection);
          } else {
            await collections.importRemote([collection], notify: false);
            importedToServer = true;
          }
          snapshots['$id'] = remoteFingerprint!;
          pendingPush.remove(id);
          imported++;
        }
      } catch (error) {
        firstError ??= error;
        if (preferLocal || remoteItem == null) pendingPush.add(id);
        failed++;
      }
    }

    checkAccount();
    if (imports.isNotEmpty) await collections.importRemote(imports);
    checkAccount();
    if (importedToServer) collections.notifyChanged();
    final snapshotKey = session.snapshotKey;
    final pendingKey = session.pendingPushKey;
    final lastSyncKey = session.lastSyncKey;
    await session.preferences.setString(snapshotKey, jsonEncode(snapshots));
    await session.preferences.setString(
      pendingKey,
      jsonEncode(pendingPush.toList()),
    );
    if (failed > 0 &&
        imported == 0 &&
        exported == 0 &&
        unchanged == 0 &&
        skippedDeletions == 0) {
      if (firstError is BangumiSyncException) throw firstError;
      throw const BangumiSyncException('同步失败，请稍后重试');
    }
    final syncedAt = DateTime.now().toUtc();
    await session.preferences.setString(
      lastSyncKey,
      syncedAt.toIso8601String(),
    );
    return BangumiSyncReport(
      imported: imported,
      exported: exported,
      unchanged: unchanged,
      skippedDeletions: skippedDeletions,
      conflicts: conflicts,
      failed: failed,
    );
  }
}
