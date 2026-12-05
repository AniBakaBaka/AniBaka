part of 'collection_repository.dart';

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

extension BangumiCollectionSync on CollectionRepository {
  Future<BangumiSyncReport> syncWithBangumi({
    void Function(String)? onProgress,
  }) => _syncRequests.get(_accounts, () => _sync(onProgress));

  Future<BangumiSyncReport> _sync(void Function(String)? onProgress) async {
    final accounts = _accounts;
    void checkAccount() {
      if (accounts != _accounts) throw const BangumiSyncException('同步期间账号已变更');
    }

    onProgress?.call('正在读取 Bangumi 追番记录…');
    final token = await bangumi.accessToken();
    checkAccount();
    final user = await bangumi.resolveAccount(token);
    checkAccount();
    await syncPending();
    checkAccount();
    final localIndex = isLocalMode ? await _local : null;
    checkAccount();
    final version = localIndex?.version ?? revision.value;
    void checkSource() {
      checkAccount();
      if (version != (localIndex?.version ?? revision.value)) {
        throw const BangumiSyncException('收藏已变更，请重新同步');
      }
    }

    final remoteById = await bangumi.api.getAnimeCollections(
      token,
      user.username,
    );
    checkAccount();
    onProgress?.call(isLocalMode ? '正在读取本机追番记录…' : '正在读取 AniBaka 追番记录…');
    final local = localIndex ?? _CollectionIndex(await getAll());
    checkSource();
    final localOnly = local.bgm.keys.where((id) => !remoteById.containsKey(id));
    late final total = remoteById.length + localOnly.length;
    bool absent(int id) =>
        !remoteById.containsKey(id) && !local.bgm.containsKey(id);

    final changes = <AnimeCollection>[];
    final snapshots = bangumi.loadSnapshots()
      ..removeWhere((id, _) => absent(int.parse(id)));
    final pendingPush = bangumi.loadPendingPush()..removeWhere(absent);
    var imported = 0;
    var exported = 0;
    var unchanged = 0;
    var skippedDeletions = 0;
    var conflicts = 0;
    var failed = 0;
    Object? firstError;

    var index = 0;
    for (final id in remoteById.keys.followedBy(localOnly)) {
      checkSource();
      index++;
      if (_pending.containsKey(id)) {
        failed++;
        continue;
      }
      final remoteItem = remoteById[id];
      var localItem = local.byBgm(id);
      if (isLocalMode &&
          localItem?.bgmSyncOwner != null &&
          localItem!.bgmSyncOwner != user.username) {
        if (remoteItem == null) continue;
        localItem = null;
      }

      final remoteFingerprint = remoteItem?.syncFingerprint();
      final localFingerprint = localItem?.syncFingerprint();
      final previous = snapshots['$id'];
      final legacy = previous != null && !previous.startsWith('[');
      final localMatches =
          previous != null &&
          previous ==
              (legacy
                  ? localItem?.syncFingerprint(legacy: true)
                  : localFingerprint);
      final remoteMatches =
          previous != null &&
          previous ==
              (legacy
                  ? remoteItem?.syncFingerprint(legacy: true)
                  : remoteFingerprint);

      if ((remoteItem == null && localMatches) ||
          (localItem == null && remoteMatches)) {
        snapshots['$id'] = (localFingerprint ?? remoteFingerprint)!;
        pendingPush.remove(id);
        skippedDeletions++;
        continue;
      }

      if (remoteFingerprint == localFingerprint && remoteFingerprint != null) {
        if (isLocalMode &&
            localItem != null &&
            localItem.bgmSyncOwner != user.username) {
          changes.add(localItem.copyWith(bgmSyncOwner: user.username));
        }
        snapshots['$id'] = remoteFingerprint;
        pendingPush.remove(id);
        unchanged++;
        continue;
      }

      final preferLocal =
          pendingPush.contains(id) ||
          (localItem != null && !localMatches && remoteMatches);

      try {
        if (remoteItem == null || (localItem != null && preferLocal)) {
          if (localItem == null) continue;
          onProgress?.call('正在同步 $index/$total…');
          await bangumi.api.putCollection(token, localItem);
          checkSource();
          if (localItem.epWatched != null &&
              localItem.epWatched != remoteItem?.epWatched) {
            await bangumi.api.putEpisodeProgress(
              token,
              id,
              localItem.epWatched!,
            );
          }
          checkAccount();
          if (isLocalMode && localItem.bgmSyncOwner != user.username) {
            changes.add(localItem.copyWith(bgmSyncOwner: user.username));
          }
          snapshots['$id'] = localFingerprint!;
          pendingPush.remove(id);
          exported++;
        } else {
          if (previous != null && !localMatches && !remoteMatches) conflicts++;
          var merged = _mergeRemote(remoteItem, localItem);
          if (!isLocalMode) {
            onProgress?.call('正在同步 $index/$total…');
            merged = await AniBakaApi.saveCollection(merged);
          }
          changes.add(merged);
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

    checkSource();
    if (changes.isNotEmpty) {
      if (isLocalMode) {
        await _writeLocal(local, changes);
      } else {
        await _cacheCloudPage(changes);
      }
      checkAccount();
      notifyChanged();
    }
    final snapshotKey = bangumi.snapshotKey;
    final pendingKey = bangumi.pendingPushKey;
    final lastSyncKey = bangumi.lastSyncKey;
    await Future.wait([
      bangumi.preferences.setString(snapshotKey, jsonEncode(snapshots)),
      bangumi.preferences.setString(
        pendingKey,
        jsonEncode(pendingPush.toList()),
      ),
    ]);
    checkAccount();
    if (failed > 0 &&
        imported == 0 &&
        exported == 0 &&
        unchanged == 0 &&
        skippedDeletions == 0) {
      if (firstError is BangumiSyncException) throw firstError;
      throw const BangumiSyncException('同步失败，请稍后重试');
    }
    final syncedAt = DateTime.now().toUtc();
    await bangumi.preferences.setString(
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
