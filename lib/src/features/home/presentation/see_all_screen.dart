import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/glass.dart';
import '../../../core/widgets/common.dart';
import '../../../data/remote/tmdb_models.dart';

/// Full-list view behind every home row's See All button. Items arrive
/// via GoRouter `extra` (no refetch), so the grid always matches the
/// row that opened it.
class SeeAllScreen extends StatelessWidget {
  const SeeAllScreen({super.key, required this.title, required this.items});

  final String title;
  final List<MediaItem> items;

  factory SeeAllScreen.fromExtra(Object? extra) {
    if (extra is Map) {
      final items = <MediaItem>[];
      for (final e in (extra['items'] as List? ?? [])) {
        if (e is MediaItem) items.add(e);
      }
      return SeeAllScreen(title: '${extra['title'] ?? 'All'}', items: items);
    }
    return const SeeAllScreen(title: 'All', items: []);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: Text(
          '$title (${items.length})',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.pop(),
        ),
      ),
      body: Container(
        decoration: Glass.page,
        child: items.isEmpty
            ? Center(
                child: Glass.panel(
                  child: const Text(
                    'Nothing here yet.',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              )
            : GridView.builder(
                padding: const EdgeInsets.all(12),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 150,
                  mainAxisSpacing: 14,
                  crossAxisSpacing: 10,
                  mainAxisExtent: 232,
                ),
                itemCount: items.length,
                itemBuilder: (_, i) {
                  final m = items[i];
                  return PosterCard(
                    title: m.title,
                    posterPath: m.posterPath,
                    subtitle: '★ ${m.voteAverage.toStringAsFixed(1)}',
                    onTap: () => context.push(
                      m.mediaType == 'tv' ? '/tv/${m.id}' : '/movie/${m.id}',
                    ),
                  );
                },
              ),
      ),
    );
  }
}

/// Push the full-list view for [title] with the row's current items.
void pushSeeAll(BuildContext context, String title, List<MediaItem> items) {
  context.push('/see-all', extra: {'title': title, 'items': items});
}
