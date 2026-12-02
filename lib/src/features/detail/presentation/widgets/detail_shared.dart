import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../../core/haptics/app_haptics.dart';
import '../../../../core/config/app_config.dart';
import '../../../../core/theme/glass.dart';

/// Shared widgets for the movie + TV detail screens: rounded glass
/// chips, accent tabs, meta table and portrait cast grid.

class DetailCircleBtn extends StatelessWidget {
  const DetailCircleBtn({
    super.key,
    required this.icon,
    this.onTap,
    this.tooltip,
    this.size = 42,
    this.iconSize = 20,
    this.dim = false,
  });
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double size;
  final double iconSize;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.black.withValues(alpha: dim ? 0.45 : 0.55),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
      ),
      child: IconButton(
        tooltip: tooltip,
        icon: Icon(
          icon,
          color: dim ? Glass.inkDim : Glass.ink,
          size: iconSize,
        ),
        onPressed: onTap,
        padding: EdgeInsets.zero,
      ),
    );
  }
}

class DetailPosterBox extends StatelessWidget {
  const DetailPosterBox({super.key, required this.posterPath, this.width = 118});
  final String? posterPath;
  final double width;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.5),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: AspectRatio(
          aspectRatio: 2 / 3,
          child: posterPath == null || posterPath!.isEmpty
              ? Container(
                  color: Glass.surface,
                  child:
                      const Icon(Icons.movie, color: Glass.inkFaint),
                )
              : CachedNetworkImage(
                  imageUrl: AppConfig.posterUrl(posterPath),
                  fit: BoxFit.cover,
                  fadeInDuration: const Duration(milliseconds: 250),
                  errorWidget: (_, _, _) => const ColoredBox(
                    color: Glass.surface,
                    child: Icon(Icons.movie, color: Glass.inkFaint),
                  ),
                ),
        ),
      ),
    );
  }
}

class RatingChip extends StatelessWidget {
  const RatingChip({super.key, required this.rating});
  final double rating;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: Glass.accent.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: Glass.accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.star_rounded,
              color: Glass.accentBright, size: 15),
          const SizedBox(width: 4),
          Text(
            rating.toStringAsFixed(1),
            style: const TextStyle(
                color: Glass.accentBright,
                fontSize: 12.5,
                fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }
}

class MetaChip extends StatelessWidget {
  const MetaChip({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding:
          const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Glass.hairline),
      ),
      child: Text(text,
          style: const TextStyle(
              color: Glass.ink, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}

class GenrePill extends StatelessWidget {
  const GenrePill({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding:
          const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: Glass.surface,
        border: Border.all(color: Glass.hairline),
      ),
      child: Text(label,
          style: const TextStyle(
              color: Glass.inkDim, fontSize: 11.5, fontWeight: FontWeight.w600)),
    );
  }
}

class DetailTab extends StatelessWidget {
  const DetailTab(
      {super.key,
      required this.label,
      required this.selected,
      required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        decoration: const BoxDecoration(
          border: Border(
            bottom: BorderSide(color: Colors.transparent, width: 2.5),
          ),
        ),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? Glass.accent.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected
                  ? Glass.accent.withValues(alpha: 0.4)
                  : Colors.transparent,
            ),
          ),
          child: Text(label,
              style: TextStyle(
                  color: selected ? Glass.accentBright : Glass.inkFaint,
                  fontWeight:
                      selected ? FontWeight.w800 : FontWeight.w500,
                  fontSize: 13)),
        ),
      ),
    );
  }
}

class DetailRow extends StatelessWidget {
  const DetailRow({super.key, required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(label,
                style: const TextStyle(
                    color: Glass.inkFaint, fontSize: 12)),
          ),
          Expanded(
            child: Text(value,
                style: const TextStyle(
                    color: Glass.ink, fontSize: 13)),
          ),
        ],
      ),
    );
  }
}

class CastGrid extends StatelessWidget {
  const CastGrid({super.key, required this.cast});
  final List cast;

  @override
  Widget build(BuildContext context) {
    if (cast.isEmpty) {
      return Center(
        child: Text('Cast info unavailable.',
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: Glass.inkFaint)),
      );
    }
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate:
          const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              childAspectRatio: 0.62,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12),
      itemCount: cast.length,
      itemBuilder: (_, i) {
        final c = cast[i] as Map;
        final photo = c['profile_path'] as String?;
        final name = (c['name'] ?? '') as String;
        final character = (c['character'] ?? '') as String;
        return Column(
          children: [
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.4),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: SizedBox(
                  width: 92,
                  height: 108,
                  child: photo == null
                      ? Container(
                          color: Glass.surface,
                          child: const Icon(Icons.person,
                              color: Glass.inkFaint),
                        )
                      : CachedNetworkImage(
                          imageUrl: AppConfig.posterUrl(photo),
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => const ColoredBox(
                            color: Glass.surface,
                            child: Icon(Icons.person,
                                color: Glass.inkFaint),
                          ),
                        ),
                ),
              ),
            ),
            const SizedBox(height: 5),
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Glass.ink, fontSize: 11)),
            Text(character,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Glass.inkFaint, fontSize: 10)),
          ],
        );
      },
    );
  }
}

/// Cinematic backdrop used by both detail screens' app bars: full-bleed
/// image with a charcoal fade into the page canvas.
class DetailBackdrop extends StatelessWidget {
  const DetailBackdrop({super.key, required this.backdrop});
  final String? backdrop;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (backdrop != null && backdrop!.isNotEmpty)
          CachedNetworkImage(
            imageUrl: AppConfig.backdropUrl(backdrop),
            fit: BoxFit.cover,
            fadeInDuration: const Duration(milliseconds: 300),
            errorWidget: (_, _, _) => const ColoredBox(color: Glass.surface),
          )
        else
          const ColoredBox(color: Glass.surface),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0.0, 0.45, 0.8, 1.0],
              colors: [
                Color(0x80000000),
                Colors.transparent,
                Color(0x80000000),
                Glass.bgBottom,
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Shared detail action-bar watch button (mint).
class WatchButton extends StatelessWidget {
  const WatchButton({super.key, this.label = 'Watch', required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: Glass.accent,
        foregroundColor: Glass.onAccent,
        minimumSize: const Size(0, 48),
        elevation: 0,
        shadowColor: Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: 13),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14)),
      ),
      onPressed: () {
        AppHaptics.medium();
        onTap();
      },
      icon: Icon(Icons.play_arrow_rounded,
          size: 22, color: Glass.onAccent),
      label: Text(label,
          style: const TextStyle(
              color: Glass.onAccent,
              fontSize: 15,
              fontWeight: FontWeight.w800)),
    );
  }
}

/// Shared watchlist toggle button (quiet ghost).
class WatchlistGhostButton extends StatelessWidget {
  const WatchlistGhostButton({
    super.key,
    required this.onTap,
    this.label = 'Watchlist',
  });
  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: Glass.ink,
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(vertical: 13),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide(
            color: Colors.white.withValues(alpha: 0.22)),
      ),
      onPressed: onTap,
      icon: const Icon(Icons.add_rounded, color: Glass.ink, size: 19),
      label: Text(label,
          style: const TextStyle(
              color: Glass.ink,
              fontSize: 12.5,
              fontWeight: FontWeight.w600)),
    );
  }
}
