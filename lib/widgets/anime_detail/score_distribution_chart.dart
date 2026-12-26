import 'package:flutter/material.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';

/// Bangumi 1–10 分人数分布，下标 0 = 1 分。
class ScoreDistributionChart extends StatelessWidget {
  const ScoreDistributionChart({
    required this.counts,
    this.barHeight = 72,
    super.key,
  });

  final List<int> counts;
  final double barHeight;

  @override
  Widget build(BuildContext context) {
    assert(counts.length == 10);
    var maxCount = 0;
    for (final count in counts) {
      if (count > maxCount) maxCount = count;
    }
    if (maxCount == 0) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: .2);
    final labelStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: theme.colorScheme.onSurfaceVariant,
      height: 1,
    );

    return Semantics(
      label: '评分分布柱形图',
      child: Row(
        spacing: 4,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 10; i++) ...[
            Expanded(
              child: PlatformTooltip(
                message: '${i + 1} 分 · ${counts[i]} 人',
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: barHeight,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          width: double.infinity,
                          height: counts[i] * barHeight / maxCount,
                          decoration: BoxDecoration(
                            color: i >= 7 ? theme.colorScheme.primary : muted,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('${i + 1}', style: labelStyle),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
