import 'dart:io';

import 'package:baka/utils/gallery_permission.dart';
import 'package:baka/utils/url_utils.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:cached_network_image/cached_network_image.dart'
    show CachedNetworkImageProvider;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:saver_gallery/saver_gallery.dart';

final _invalidFileCharsRe = RegExp(r'[<>:"/\\|?*]');

/// 全屏预览图片（本地路径或网络地址），支持缩放。
Future<void> previewImage(BuildContext context, String imagePath) async {
  final backgroundColor = Colors.black.withValues(alpha: 0.92);
  const errorImage = Icon(
    Icons.broken_image_outlined,
    color: Colors.white70,
    size: 48,
  );
  final image = hasHttpScheme(imagePath)
      ? AppNetworkImage(
          imageUrl: imagePath,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
          placeholder: const Center(child: CircularProgressIndicator()),
          errorWidget: errorImage,
        )
      : Image.file(
          File(imagePath),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => errorImage,
        );

  await showDialog<void>(
    context: context,
    barrierColor: backgroundColor,
    builder: (dialogContext) {
      final size = MediaQuery.sizeOf(dialogContext);
      return Material(
        color: Colors.transparent,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: () => Navigator.of(dialogContext).pop(),
                child: ColoredBox(color: backgroundColor),
              ),
            ),
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: size.width - 24,
                  maxHeight: size.height - 24,
                ),
                child: InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 4,
                  child: image,
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: SafeArea(
                child: IconButton(
                  icon: const Icon(Icons.close_rounded, color: Colors.white),
                  onPressed: () => Navigator.of(dialogContext).pop(),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// 保存图片：移动端进相册，桌面端弹出保存对话框。
/// 返回保存后的文件名/路径，用户取消时返回 null。
Future<String?> saveImage(String imagePath) async {
  final gallery = Platform.isAndroid || Platform.isIOS;
  if (gallery && !await requestGalleryWritePermission()) {
    throw StateError('没有写入相册的权限');
  }

  final network = hasHttpScheme(imagePath);
  final source = network
      ? await CachedNetworkImageProvider.defaultCacheManager.getSingleFile(
          imagePath,
        )
      : File(imagePath);
  final sourceName = source.uri.pathSegments.last;
  final dot = sourceName.lastIndexOf('.');
  final suffix = dot < 0 ? '' : sourceName.substring(dot);
  final hasFormat = suffix.isNotEmpty && suffix != '.bin';
  var fileName = sourceName;
  if (network) {
    final segment = Uri.parse(imagePath).pathSegments.lastOrNull ?? '';
    final name = segment.replaceAll(_invalidFileCharsRe, '_').trim();
    if (name.isNotEmpty && name != '.' && name != '..') {
      final nameDot = name.lastIndexOf('.');
      fileName = hasFormat
          ? (nameDot > 0 ? name.substring(0, nameDot) : name) + suffix
          : name;
    }
  }

  if (gallery) {
    // The native file API infers media type from the source path. The image
    // API also handles untyped cache files and preserves the filename on iOS.
    final result = Platform.isIOS || !hasFormat
        ? await SaverGallery.saveImage(
            await source.readAsBytes(),
            fileName: fileName,
            androidRelativePath: 'Pictures/Baka',
            skipIfExists: false,
          )
        : await SaverGallery.saveFile(
            filePath: source.path,
            fileName: fileName,
            androidRelativePath: 'Pictures/Baka',
            skipIfExists: false,
          );
    if (!result.isSuccess) throw StateError(result.errorMessage ?? '保存图片失败');
    return fileName;
  }

  final nameDot = fileName.lastIndexOf('.');
  final extension = nameDot >= 0 ? fileName.substring(nameDot + 1) : '';
  final path = await FilePicker.saveFile(
    dialogTitle: '保存图片',
    fileName: fileName,
    type: extension.isEmpty ? FileType.any : FileType.custom,
    allowedExtensions: extension.isEmpty ? null : [extension],
  );
  if (path == null) return null;
  if (!await File(path).exists() ||
      !await FileSystemEntity.identical(source.path, path)) {
    await source.copy(path);
  }
  return path;
}
