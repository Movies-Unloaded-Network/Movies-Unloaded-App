import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/haptics/app_haptics.dart';
import '../../data/local/local_database.dart';
import '../../data/recommendations/recommendation_repository.dart';

class WatchlistButton extends ConsumerStatefulWidget {
  const WatchlistButton(
      {super.key,
      required this.id,
      required this.type,
      required this.title,
      this.poster});
  final int id;
  final String type;
  final String title;
  final String? poster;

  @override
  ConsumerState<WatchlistButton> createState() =>
      _WatchlistButtonState();
}

class _WatchlistButtonState
    extends ConsumerState<WatchlistButton> {
  bool? _inList;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    try {
      final db = await ref.read(localDbProvider.future);
      final v = await db.isInWatchlist(widget.id, widget.type);
      if (mounted) setState(() => _inList = v);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final inList = _inList ?? false;
    return OutlinedButton.icon(
      onPressed: () async {
        final messenger = ScaffoldMessenger.of(context);
        await AppHaptics.medium();
        final db = await ref.read(localDbProvider.future);
        await db.toggleWatchlist(
            widget.id, widget.type, widget.title, widget.poster);
        ref.read(watchlistVersionProvider.notifier).state++;
        bumpRecoTick(ref);
        if (!mounted) return;
        setState(() => _inList = !inList);
        if (!inList) {
          await AppHaptics.success();
        } else {
          await AppHaptics.warning();
        }
        messenger.showSnackBar(SnackBar(
            content: Text(inList
                ? 'Removed from watchlist'
                : 'Added to watchlist')));
      },
      icon: Icon(_inList == null
          ? Icons.add
          : (inList ? Icons.check : Icons.add)),
      label: const Text('Watchlist'),
    );
  }
}

/// Bumped whenever the watchlist mutates so grids refresh.
final watchlistVersionProvider = StateProvider<int>((_) => 0);

class FavButton extends ConsumerWidget {
  const FavButton(
      {super.key,
      required this.id,
      required this.type,
      required this.title,
      this.poster});
  final int id;
  final String type;
  final String title;
  final String? poster;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dbFuture = ref.watch(localDbProvider);
    return dbFuture.when(
      data: (db) => FutureBuilder<bool>(
        future: db.isFavorite(id, type),
        builder: (_, snap) {
          final fav = snap.data ?? false;
          return IconButton(
            tooltip: fav ? 'Remove from favorites' : 'Add to favorites',
            icon: Icon(fav ? Icons.favorite : Icons.favorite_border,
                color: fav ? Colors.red : null),
            onPressed: () async {
              await AppHaptics.light();
              await db.toggleFavorite(id, type, title, poster);
              bumpRecoTick(ref);
              if (!fav) {
                AppHaptics.success();
              } else {
                AppHaptics.warning();
              }
              // ignore: unused_result
              ref.refresh(localDbProvider);
            },
          );
        },
      ),
      loading: () =>
          const IconButton(onPressed: null, icon: Icon(Icons.favorite_border)),
      error: (_, _) => const SizedBox.shrink(),
    );
  }
}
