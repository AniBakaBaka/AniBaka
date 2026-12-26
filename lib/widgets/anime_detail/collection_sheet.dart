import 'package:flutter/material.dart';
import 'package:baka/instance.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/models/collection.dart';

const collectionStatusVisuals = <CollectionStatus, (Color, IconData, String)>{
  CollectionStatus.doing: (
    Color(0xFF007AFF),
    Icons.play_arrow_rounded,
    '正在追番中',
  ),
  CollectionStatus.wish: (Color(0xFF34C759), Icons.bookmark_rounded, '标记为想看'),
  CollectionStatus.collect: (
    Color(0xFFAF52DE),
    Icons.done_all_rounded,
    '已经看完了',
  ),
  CollectionStatus.onHold: (Color(0xFFFF9500), Icons.pause_rounded, '暂时搁置中'),
  CollectionStatus.dropped: (Color(0xFFFF3B30), Icons.close_rounded, '不再追了'),
};

typedef CollectionChoice = ({CollectionStatus? status});

class CollectionStatusSheet extends StatelessWidget {
  const CollectionStatusSheet._(this.current, this.canRemove);

  final CollectionStatus? current;
  final bool canRemove;

  static Future<CollectionChoice?> show(
    BuildContext context, {
    required CollectionStatus? currentStatus,
    required bool canRemove,
    BoxConstraints? constraints,
  }) {
    final choices = CollectionStatusSheet._(
      currentStatus,
      canRemove && currentStatus != null,
    );
    if (Instances.isTV || MediaQuery.sizeOf(context).width >= 700) {
      return showDialog<CollectionChoice>(
        context: context,
        builder: (_) => Dialog(
          constraints: const BoxConstraints(maxWidth: 420),
          child: choices,
        ),
      );
    }
    return showModalBottomSheet<CollectionChoice>(
      context: context,
      constraints: constraints,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SafeArea(top: false, child: choices),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tv = Instances.isTV;
    Widget choice(CollectionStatus? status) {
      final selected = status != null && current == status;
      final (color, icon, description) =
          collectionStatusVisuals[status] ??
          (theme.colorScheme.error, Icons.delete_outline_rounded, '取消收藏');
      void pick() => Navigator.pop<CollectionChoice>(context, (status: status));
      final tile = ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        tileColor: selected ? color.withValues(alpha: .12) : null,
        leading: Icon(icon, color: color),
        title: Text(
          status?.label ?? description,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: tv ? 19 : 16,
            color: status == null ? color : null,
          ),
        ),
        trailing: selected ? Icon(Icons.check_rounded, color: color) : null,
        onTap: tv ? null : pick,
      );
      return tv
          ? TvFocusable(
              autofocus:
                  selected ||
                  (current == null && status == CollectionStatus.doing),
              focusScale: 1.02,
              onPressed: pick,
              child: tile,
            )
          : tile;
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text('收藏状态', style: theme.textTheme.titleLarge),
            trailing: tv ? null : const CloseButton(),
          ),
          for (final status in CollectionStatus.filterOrder) choice(status),
          if (canRemove) ...[const Divider(), choice(null)],
        ],
      ),
    );
  }
}
