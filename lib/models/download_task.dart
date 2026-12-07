import 'package:flutter/foundation.dart';

enum DownloadStatus {
  waiting('等待中'),
  downloading('下载中'),
  paused('已暂停'),
  completed('已完成'),
  failed('下载失败');

  const DownloadStatus(this.label);
  final String label;
}

enum DownloadTaskKind { file, hls }

typedef DownloadProgress = ({int bytes, int total, double fraction});

class DownloadTask {
  static final _kinds = DownloadTaskKind.values.asNameMap();
  final String id;
  final String url;
  final String filename;
  final String title;
  final String? subtitle;
  final String? thumbnail;
  final int? bgmId;
  final int? episodeIndex;
  final int? episodeNumber;
  final DownloadTaskKind kind;
  String? danmakuPath;
  String? filePath;

  final ValueNotifier<DownloadStatus> statusNotifier;
  final ValueNotifier<DownloadProgress> progress;
  final DateTime createdAt;
  DateTime? completedAt;

  DownloadTask({
    required this.id,
    required this.url,
    required this.filename,
    required this.title,
    this.subtitle,
    this.thumbnail,
    this.bgmId,
    this.episodeIndex,
    this.episodeNumber,
    DownloadTaskKind? kind,
    this.danmakuPath,
    DownloadStatus status = DownloadStatus.waiting,
    DownloadProgress progress = (bytes: 0, total: 0, fraction: 0),
    this.filePath,
    DateTime? createdAt,
    this.completedAt,
  }) : statusNotifier = ValueNotifier(status),
       progress = ValueNotifier(progress),
       kind = kind ?? inferKind(url),
       createdAt = createdAt ?? DateTime.now();

  DownloadStatus get status => statusNotifier.value;
  set status(DownloadStatus s) => statusNotifier.value = s;

  void dispose() {
    statusNotifier.dispose();
    progress.dispose();
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'url': url,
    'filename': filename,
    'title': title,
    'subtitle': subtitle,
    'thumbnail': thumbnail,
    'bgmId': bgmId,
    'episodeIndex': episodeIndex,
    'episodeNumber': episodeNumber,
    'kind': kind.name,
    'danmakuPath': danmakuPath,
    'status': status.index,
    'progress': progress.value.fraction,
    'downloadedBytes': progress.value.bytes,
    'totalBytes': progress.value.total,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'completedAt': completedAt?.millisecondsSinceEpoch,
    'filePath': filePath,
  };

  factory DownloadTask.fromJson(Map json) => DownloadTask(
    id: json['id'],
    url: json['url'],
    filename: json['filename'],
    title: json['title'],
    subtitle: json['subtitle'],
    thumbnail: json['thumbnail'],
    bgmId: json['bgmId'],
    episodeIndex: json['episodeIndex'],
    episodeNumber: json.containsKey('episodeNumber')
        ? json['episodeNumber']
        : json['episodeIndex'],
    kind: _kinds[json['kind']],
    danmakuPath: json['danmakuPath'],
    status: DownloadStatus.values[json['status'] ?? 0],
    progress: (
      fraction: (json['progress'] as num?)?.toDouble() ?? 0,
      bytes: json['downloadedBytes'] as int? ?? 0,
      total: json['totalBytes'] as int? ?? 0,
    ),
    createdAt: json['createdAt'] != null
        ? DateTime.fromMillisecondsSinceEpoch(json['createdAt'])
        : null,
    completedAt: json['completedAt'] != null
        ? DateTime.fromMillisecondsSinceEpoch(json['completedAt'])
        : null,
    filePath: json['filePath'],
  );

  static DownloadTaskKind inferKind(String url) =>
      url.toLowerCase().contains('m3u8')
      ? DownloadTaskKind.hls
      : DownloadTaskKind.file;
}
