import 'dart:math' as math;

import 'package:baka/app/app_scope.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:flutter/material.dart';

class CollectionPoster extends StatelessWidget {
  const CollectionPoster({required this.collection, this.heroTag, super.key});

  final AnimeCollection collection;
  final String? heroTag;

  @override
  Widget build(BuildContext context) {
    final history = AppScope.of(context).history;
    final colors = Theme.of(context).colorScheme;
    final image = buildNetworkImage(
      collection.displayCover,
      double.infinity,
      double.infinity,
    );
    final status = CollectionStatus.fromValue(collection.status);
    final total = collection.epTotal ?? 0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final corner = (constraints.maxWidth * 0.29).clamp(30.0, 38.0);
        final diameter = (constraints.maxWidth * 0.18).clamp(19.0, 24.0);
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            fit: StackFit.expand,
            children: [
              heroTag == null ? image : Hero(tag: heroTag!, child: image),
              if (total > 0)
                Positioned(
                  top: 5,
                  right: 5,
                  child: ValueListenableBuilder<int>(
                    valueListenable: history.revision,
                    builder: (context, _, _) {
                      final id = collection.bgmId;
                      final local = id == null
                          ? 0
                          : history.watchedCountForBgm(id);
                      final watched = math.max(
                        local,
                        collection.epWatched ?? 0,
                      );
                      return _RemainingEpisodes(
                        total: total,
                        remaining: (total - watched).clamp(0, total),
                        diameter: diameter,
                      );
                    },
                  ),
                ),
              if (status != null)
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: ClipPath(
                    clipper: const _StatusCorner(),
                    child: Container(
                      width: corner,
                      height: corner,
                      color: colors.primaryContainer,
                      padding: EdgeInsets.only(
                        left: corner / 3,
                        top: corner / 3,
                      ),
                      child: Transform.rotate(
                        angle: -math.pi / 4,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            status.label,
                            style: TextStyle(
                              color: colors.onPrimaryContainer,
                              fontSize: (corner * 0.28).clamp(9.0, 10.5),
                              height: 1,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _RemainingEpisodes extends StatelessWidget {
  const _RemainingEpisodes({
    required this.total,
    required this.remaining,
    required this.diameter,
  });

  final int total, remaining;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      label: '剩余 $remaining 集，共 $total 集',
      excludeSemantics: true,
      child: Container(
        width: diameter,
        height: diameter,
        padding: const EdgeInsets.all(1.5),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: colors.surface,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            CircularProgressIndicator(
              value: remaining / total,
              strokeWidth: 1.5,
              strokeCap: StrokeCap.round,
              color: colors.primary,
              backgroundColor: colors.primary.withValues(alpha: 0.18),
            ),
            Padding(
              padding: const EdgeInsets.all(1.5),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '$remaining',
                  style: TextStyle(
                    color: colors.primary,
                    fontSize: diameter * 0.5,
                    height: 1,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusCorner extends CustomClipper<Path> {
  const _StatusCorner();

  @override
  Path getClip(Size size) => Path()
    ..moveTo(size.width, 0)
    ..lineTo(size.width, size.height)
    ..lineTo(0, size.height)
    ..close();

  @override
  bool shouldReclip(_StatusCorner oldClipper) => false;
}
