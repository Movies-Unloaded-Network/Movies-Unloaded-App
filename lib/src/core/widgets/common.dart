import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/config/app_config.dart';
import '../haptics/app_haptics.dart';
import '../theme/glass.dart';

class PosterCard extends StatelessWidget {
  const PosterCard({
    super.key,
    required this.title,
    this.posterPath,
    this.subtitle,
    this.onTap,
    this.progress,
    this.width = 120,
    this.badge,
  });

  final String title;
  final String? posterPath;
  final String? subtitle;
  final VoidCallback? onTap;
  final double? progress;
  final double width;

  /// Small match-score pill (e.g. "92%") pinned top-left of the poster.
  final String? badge;

  static const _r = 14.0;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return GestureDetector(
      onTap: onTap == null
          ? null
          : () {
              AppHaptics.tap();
              onTap!();
            },
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_r),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.45),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(_r),
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: posterPath == null || posterPath!.isEmpty
                          ? Container(
                              color: Glass.surface,
                              child: const Icon(
                                Icons.movie_creation_outlined,
                                size: 36,
                                color: Glass.inkFaint,
                              ),
                            )
                          : CachedNetworkImage(
                              imageUrl: AppConfig.posterUrl(posterPath),
                              fit: BoxFit.cover,
                              fadeInDuration: reduceMotion
                                  ? Duration.zero
                                  : const Duration(milliseconds: 300),
                              placeholder: (_, _) => const DecoratedBox(
                                    decoration:
                                        BoxDecoration(color: Glass.surface),
                                  ),
                              errorWidget: (_, _, _) => DecoratedBox(
                                decoration:
                                    const BoxDecoration(color: Glass.surface),
                                child: Icon(
                                  Icons.broken_image_outlined,
                                  color: Glass.inkFaint,
                                ),
                              ),
                            ),
                    ),
                  ),
                  if (progress != null && progress! > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.only(
                          bottomLeft: Radius.circular(_r),
                          bottomRight: Radius.circular(_r),
                        ),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 3.5,
                          backgroundColor: Colors.black.withValues(alpha: 0.55),
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            Glass.accent,
                          ),
                        ),
                      ),
                    ),
                  if (badge != null && badge!.isNotEmpty)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.star_rounded,
                              size: 11,
                              color: Glass.accentBright,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              badge!,
                              style: const TextStyle(
                                color: Glass.accentBright,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 7),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Glass.ink,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
            ),
            if (subtitle != null)
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Glass.inkFaint,
                      fontSize: 11,
                    ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Section heading: bold title + mint "See All" affordance. Optional
/// [caption] shows a quiet legend under the heading.
class SectionRow extends StatelessWidget {
  const SectionRow({
    super.key,
    required this.title,
    required this.children,
    this.onSeeAll,
    this.caption,
  });
  final String title;
  final List<Widget> children;
  final VoidCallback? onSeeAll;

  /// Weightage legend under the title (e.g. "Genre 35 • Keywords 25").
  final String? caption;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: Glass.ink,
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                        letterSpacing: -0.2,
                      ),
                ),
              ),
              if (onSeeAll != null)
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      AppHaptics.selection();
                      onSeeAll?.call();
                    },
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'See all',
                            style: TextStyle(
                              color: Glass.accent,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                          Icon(Icons.arrow_forward_rounded, size: 15, color: Glass.accent),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (caption != null && caption!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              caption!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Glass.accent.withValues(alpha: 0.75),
                    fontSize: 11,
                    letterSpacing: 0.3,
                  ),
            ),
          ),
        SizedBox(
          height: 232,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            scrollCacheExtent: ScrollCacheExtent.pixels(600),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: children.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, i) => FadeSlideIn(
              delayMs: (i * 60).clamp(0, 400),
              child: children[i],
            ),
          ),
        ),
      ],
    );
  }
}

class ErrorView extends StatelessWidget {
  const ErrorView({super.key, required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Glass.panel(
          radius: 18,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Glass.accent.withValues(alpha: 0.14),
                ),
                child: const Icon(Icons.wifi_off_rounded,
                    color: Glass.accentBright, size: 22),
              ),
              const SizedBox(height: 12),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: () {
                  AppHaptics.light();
                  onRetry();
                },
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class LoadingView extends StatelessWidget {
  const LoadingView({super.key});
  @override
  Widget build(BuildContext context) =>
      const Center(child: CircularProgressIndicator(color: Glass.accent));
}

// ---------------------------------------------------------------------------
// Shimmer skeletons
// ---------------------------------------------------------------------------

/// Rounded shimmer block used by every skeleton.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({
    super.key,
    this.width,
    this.height,
    this.radius = 10,
  });
  final double? width;
  final double? height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Glass.surface,
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }
}

/// Poster-shaped skeleton with a title + subtitle bar beneath,
/// matching [PosterCard]'s silhouette.
class PosterSkeleton extends StatelessWidget {
  const PosterSkeleton({super.key, this.width = 120});
  final double width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SkeletonBox(width: width, height: width * 3 / 2, radius: 14),
          const SizedBox(height: 7),
          SkeletonBox(width: width * 0.8, height: 10),
        ],
      ),
    );
  }
}

/// Full section-row skeleton: heading bar + horizontal poster strip.
class RowSkeleton extends StatelessWidget {
  const RowSkeleton({super.key, this.count = 4, this.heading = true});
  final int count;
  final bool heading;

  @override
  Widget build(BuildContext context) {
    const w = 120.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (heading)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SkeletonBox(width: 160, height: 14, radius: 7),
            ),
          SizedBox(
            height: w * 1.62,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: count,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (_, _) => const PosterSkeleton(),
            ),
          ),
        ],
      ),
    );
  }
}

/// Wide 16:9 backdrop skeleton for hero / continue-watching loads.
class BackdropSkeleton extends StatelessWidget {
  const BackdropSkeleton({super.key, this.height = 300, this.radius = 16});
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: SkeletonBox(width: double.infinity, height: height, radius: radius),
    );
  }
}

/// Lazy horizontal row: paginates as the user scrolls right.
/// [loadMore] fires when the scroll nears the trailing edge.
class LazyRow extends StatefulWidget {
  const LazyRow({
    super.key,
    required this.title,
    required this.children,
    required this.hasMore,
    required this.loadMore,
    this.onSeeAll,
  });
  final String title;
  final List<Widget> children;
  final bool hasMore;
  final VoidCallback loadMore;
  final VoidCallback? onSeeAll;

  @override
  State<LazyRow> createState() => _LazyRowState();
}

class _LazyRowState extends State<LazyRow> {
  late final ScrollController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = ScrollController()..addListener(_onScroll);
  }

  void _onScroll() {
    if (!_ctrl.hasClients) return;
    final max = _ctrl.position.maxScrollExtent;
    if (_ctrl.offset >= max - 400) widget.loadMore();
  }

  @override
  void didUpdateWidget(covariant LazyRow old) {
    super.didUpdateWidget(old);
    // Re-check after new items land — keeps pagination flowing.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: Glass.ink,
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                        letterSpacing: -0.2,
                      ),
                ),
              ),
              if (widget.onSeeAll != null)
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      AppHaptics.selection();
                      widget.onSeeAll?.call();
                    },
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'See all',
                            style: TextStyle(
                              color: Glass.accent,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                          Icon(Icons.arrow_forward_rounded, size: 15, color: Glass.accent),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        SizedBox(
          height: 232,
          child: ListView.separated(
            controller: _ctrl,
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            scrollCacheExtent: ScrollCacheExtent.pixels(600),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: widget.children.length + (widget.hasMore ? 1 : 0),
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, i) {
              if (i >= widget.children.length) {
                return const SizedBox(
                  width: 120,
                  child: Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                );
              }
              return FadeSlideIn(
                delayMs: (i % 10 * 40).clamp(0, 300),
                child: widget.children[i],
              );
            },
          ),
        ),
      ],
    );
  }
}
