import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import 'package:baka/core/network_service.dart';

/// A fixed upstream artifact. Hash the bytes as they are written to staging.
class RuntimePackage {
  const RuntimePackage(this.name, this.url, this.bytes, this.sha256sum);

  final String name, url, sha256sum;
  final int bytes;

  Future<bool> isInstalled(File file, CancelToken cancel) async {
    final before = await file.stat();
    if (cancel.isCancelled) throw cancel.cancelError!;
    if (before.type != FileSystemEntityType.file || before.size != bytes) {
      return false;
    }
    final chunks = file.openRead().map((chunk) {
      if (cancel.isCancelled) throw cancel.cancelError!;
      return chunk;
    });
    final digest = await sha256.bind(chunks).first;
    if (digest.toString() != sha256sum) return false;
    final after = await file.stat();
    if (after.size != bytes ||
        after.modified != before.modified ||
        after.changed != before.changed) {
      return false;
    }
    return true;
  }

  static Dio createClient() => NetworkService.createDio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 60),
      headers: {
        'User-Agent': 'AniBaka-Runtime-Setup',
        'Accept': 'application/octet-stream',
      },
    ),
  );

  Future<void> download(
    Dio dio,
    File file,
    CancelToken cancel,
    void Function(int) onPercent,
  ) async {
    var received = 0, lastPercent = -1;
    final output = await file.open(mode: FileMode.write);
    try {
      final response = await dio.get<ResponseBody>(
        url,
        cancelToken: cancel,
        options: Options(responseType: ResponseType.stream),
      );
      final digest = await sha256
          .bind(
            response.data!.stream.asyncMap((chunk) async {
              if (cancel.isCancelled) throw cancel.cancelError!;
              received += chunk.length;
              if (received > bytes) throw StateError('$name 超出固定版本大小');
              await output.writeFrom(chunk);
              final percent = received * 100 ~/ bytes;
              if (percent != lastPercent) {
                lastPercent = percent;
                onPercent(percent);
              }
              return chunk;
            }),
          )
          .first;
      if (cancel.isCancelled) throw cancel.cancelError!;
      if (received != bytes || digest.toString() != sha256sum) {
        throw StateError('$name 大小或 SHA-256 校验失败，请重试');
      }
    } catch (e) {
      if (!cancel.isCancelled) cancel.cancel(e);
      rethrow;
    } finally {
      await output.close();
    }
  }
}
