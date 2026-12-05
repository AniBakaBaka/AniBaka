import 'dart:typed_data';

import 'package:baka/core/app_storage.dart';
import 'package:baka/models/download_task.dart';
import 'package:baka/services/download/download_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

void main() {
  test('removing a completed group publishes one list change', () async {
    await Hive.openBox<List>(
      AppStorage.downloadTasksBoxName,
      bytes: Uint8List(0),
    );
    addTearDown(Hive.close);
    final service = DownloadService();
    addTearDown(service.dispose);
    await service.init();
    service.addTasks(
      List.generate(
        102,
        (i) => DownloadTask(
          id: '$i',
          url: '',
          filename: '$i.mp4',
          title: i == 101 ? 'Other' : 'Series',
          status: i == 100 ? DownloadStatus.paused : DownloadStatus.completed,
        ),
      ),
    );
    var notifications = 0;
    service.tasksListenable.addListener(() => notifications++);
    service.deleteWhere(
      (task) =>
          task.title == 'Series' && task.status == DownloadStatus.completed,
    );
    expect(notifications, 1);
    expect(service.tasks.map((task) => task.id), ['100', '101']);
  });
}
