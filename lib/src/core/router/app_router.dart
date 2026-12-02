import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../features/detail/presentation/movie_detail_screen.dart';
import '../../features/detail/presentation/tv_detail_screen.dart';
import '../../features/downloads/presentation/download_detail_screen.dart';
import '../../features/downloads/presentation/downloads_screen.dart';
import '../../features/downloads/presentation/local_player_screen.dart';
import '../../features/home/presentation/home_screen.dart';
import '../../features/home/presentation/see_all_screen.dart';
import '../../features/library/presentation/library_screens.dart';
import '../../features/live_tv/presentation/live_player_screen.dart';
import '../../features/live_tv/presentation/live_tv_screen.dart';
import '../../features/player/presentation/player_screen.dart';
import '../../features/profile/presentation/profile_settings.dart';
import '../../core/analytics/analytics_service.dart';
import '../haptics/app_haptics.dart';
import '../../features/requests/presentation/requests_screens.dart';
import '../../features/search/presentation/search_screen.dart';
import '../../features/splash/presentation/splash_screen.dart';
import '../../features/telegram/presentation/channel_verify_screen.dart';
import '../../features/telegram/presentation/telegram_login_screen.dart';
import '../theme/glass.dart';
import '../pip/pip.dart';

/// Root navigator key for the router. Kept top-level so non-widget code
/// (notifications, PiP) can push routes without a BuildContext.
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

/// Shared fade+scale page transition for detail/player routes.
/// [name] feeds Firebase Analytics screen titles (unnamed pages log
/// `screen_view` with a null name → "(not set)" in GA4 reports).
CustomTransitionPage<void> _animatedPage(Widget child, {String? name}) =>
    CustomTransitionPage(
      child: child,
      name: name,
      transitionsBuilder: (context, animation, secondary, child) {
        final fade = FadeTransition(opacity: animation, child: child);
        final scale = ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          ),
          child: fade,
        );
        return scale;
      },
      transitionDuration: const Duration(milliseconds: 280),
    );

/// Keeps PiP auto-enter tied to what is actually on screen: the top
/// route must be a player. Navigating to Settings/Profile, opening a
/// subtitle sheet or any dialog closes the gate, so those screens can
/// never be captured into a PiP window.
class PipRouteObserver extends NavigatorObserver {
  void _sync(Route<dynamic>? route) {
    // ignore: discarded_futures
    Pip.routeChanged(route?.settings.name);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _sync(newRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(previousRoute);
}

final appRouter = GoRouter(
  initialLocation: '/splash',
  navigatorKey: rootNavigatorKey,
  // Auto screen_view logging once Analytics is ready (null on first
  // cold start before Firebase init; manual logScreen still works).
  observers: [
    PipRouteObserver(),
    if (AnalyticsService.observer != null) AnalyticsService.observer!,
  ],
  routes: [
    GoRoute(
      path: '/splash',
      name: 'splash',
      builder: (_, _) => const SplashScreen(),
    ),
    StatefulShellRoute.indexedStack(
      // System back on any tab other than Home returns to Home instead
      // of exiting the app. Home itself keeps the default (exit).
      builder: (ctx, state, shell) => _ShellChrome(shell: shell),
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/home',
              name: 'home',
              builder: (_, _) => const HomeScreen(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/search',
              name: 'search',
              builder: (_, _) => const SearchScreen(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/live-tv',
              name: 'live-tv',
              builder: (_, _) => const LiveTvScreen(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/watchlist',
              name: 'watchlist',
              builder: (_, _) => const WatchlistScreen(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/history',
              name: 'history',
              builder: (_, _) => const HistoryScreen(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/profile',
              name: 'profile',
              builder: (_, _) => const ProfileScreen(),
            ),
          ],
        ),
      ],
    ),
    GoRoute(
      path: '/movie/:id',
      name: 'movie-details',
      pageBuilder: (_, s) => _animatedPage(
        MovieDetailScreen(id: int.tryParse(s.pathParameters['id'] ?? '') ?? 0),
        name: 'movie-details',
      ),
    ),
    GoRoute(
      path: '/tv/:id',
      name: 'tv-details',
      pageBuilder: (_, s) => _animatedPage(
        TvDetailScreen(id: int.tryParse(s.pathParameters['id'] ?? '') ?? 0),
        name: 'tv-details',
      ),
    ),
    // Episode deep link: /tv/:id/season/:s/episode/:e -> player
    GoRoute(
      path: '/tv/:id/season/:s/episode/:e',
      name: 'tv-episode',
      pageBuilder: (_, s) => _animatedPage(
        PlayerScreen(
          tmdbId: int.tryParse(s.pathParameters['id'] ?? '') ?? 0,
          mediaType: 'tv',
          season: int.tryParse(s.pathParameters['s'] ?? ''),
          episode: int.tryParse(s.pathParameters['e'] ?? ''),
        ),
        name: 'tv-episode',
      ),
    ),
    GoRoute(
      path: '/player',
      name: 'player',
      pageBuilder: (_, s) {
        final q = s.uri.queryParameters;
        final extra = s.extra;
        String? extraText(String key) {
          if (extra is! Map) return null;
          final v = extra[key]?.toString().trim() ?? '';
          return v.isEmpty ? null : v;
        }

        return _animatedPage(
          PlayerScreen(
            tmdbId: int.tryParse(q['tmdbId'] ?? '') ?? 0,
            mediaType: q['type'] ?? 'movie',
            season: int.tryParse(q['season'] ?? ''),
            episode: int.tryParse(q['episode'] ?? ''),
            youtubeId: q['youtube'],
            serverId: q['server'],
            initialTitle: extraText('title'),
            initialPoster: extraText('poster'),
          ),
          name: 'player',
        );
      },
    ),
    GoRoute(
      path: '/downloads',
      name: 'downloads',
      builder: (_, _) => const DownloadsScreen(),
    ),
    GoRoute(
      path: '/live-player',
      name: 'live-player',
      builder: (_, s) {
        final args = s.extra;
        if (args is LivePlayerArgs) return LivePlayerScreen(args: args);
        return const SizedBox.shrink();
      },
    ),
    GoRoute(
      path: '/download-details',
      name: 'download-details',
      builder: (_, s) => DownloadDetailScreen(
        filePath: s.uri.queryParameters['filePath'] ?? '',
      ),
    ),
    GoRoute(
      path: '/local-player',
      name: 'local-player',
      builder: (_, s) => LocalFilePlayerScreen(
        filePath: s.uri.queryParameters['filePath'] ?? '',
      ),
    ),
    GoRoute(
      path: '/favorites',
      name: 'favorites',
      builder: (_, _) => const FavoritesScreen(),
    ),
    GoRoute(
      path: '/settings',
      name: 'settings',
      builder: (_, _) => const SettingsScreen(),
    ),
    GoRoute(
      path: '/about',
      name: 'about',
      builder: (_, _) => const AboutScreen(),
    ),
    GoRoute(
      path: '/notifications',
      name: 'notifications',
      builder: (_, _) => const NotificationsScreen(),
    ),
    GoRoute(
      path: '/telegram-login',
      name: 'telegram-login',
      builder: (_, _) => const TelegramLoginScreen(),
    ),
    GoRoute(
      path: '/channel-verify',
      name: 'channel-verify',
      builder: (_, _) => const ChannelVerifyScreen(),
    ),
    GoRoute(
      path: '/request',
      name: 'request',
      builder: (_, s) {
        final q = s.uri.queryParameters;
        return RequestScreen2(
          title: q['title'],
          tmdbId: int.tryParse(q['tmdbId'] ?? ''),
          mediaType: q['type'] ?? 'movie',
          season: int.tryParse(q['season'] ?? ''),
          episode: int.tryParse(q['episode'] ?? ''),
        );
      },
    ),
    GoRoute(
      path: '/my-requests',
      name: 'my-requests',
      builder: (_, _) => const MyRequestsScreen(),
    ),
    GoRoute(
      path: '/see-all',
      name: 'see-all',
      builder: (_, s) => SeeAllScreen.fromExtra(s.extra),
    ),
  ],
);

/// Shell scaffold around the six tabs. The floating nav slides away
/// while the page is scrolled down (content stays readable underneath)
/// and returns on scroll-up, at either scroll end, or on tab switch.
class _ShellChrome extends StatefulWidget {
  const _ShellChrome({required this.shell});

  final StatefulNavigationShell shell;

  @override
  State<_ShellChrome> createState() => _ShellChromeState();
}

class _ShellChromeState extends State<_ShellChrome> {
  bool _navHidden = false;
  int _lastIndex = 0;

  void _setHidden(bool v) {
    if (v == _navHidden || !mounted) return;
    setState(() => _navHidden = v);
  }

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollUpdateNotification) {
      final d = n.scrollDelta ?? 0;
      if (d > 6) {
        _setHidden(true);
      } else if (d < -6) {
        _setHidden(false);
      }
    } else if (n is ScrollEndNotification ||
        n is ScrollMetricsNotification ||
        n is OverscrollNotification) {
      final m = n.metrics;
      if (m.extentAfter < 4 || m.extentBefore < 4) _setHidden(false);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    if (shell.currentIndex != _lastIndex) {
      _lastIndex = shell.currentIndex;
      _navHidden = false;
    }
    return PopScope(
      canPop: shell.currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          shell.goBranch(0);
          _setHidden(false);
        }
      },
      child: Scaffold(
        extendBody: true,
        backgroundColor: Glass.bgBottom,
        body: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: shell,
        ),
        // Floating translucent pill nav — blurred glass, mint
        // selection, detached above the system gesture area.
        bottomNavigationBar: AnimatedSlide(
          offset: _navHidden ? const Offset(0, 1.4) : Offset.zero,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          child: _FloatingNavBar(
            index: shell.currentIndex,
            onTap: (i) {
              AppHaptics.selection();
              shell.goBranch(i);
              _setHidden(false);
            },
          ),
        ),
      ),
    );
  }
}

/// Floating translucent bottom navigation: rounded charcoal glass pill,
/// blurred over the content, mint selection pill with compact labels.
/// Injects [MediaQuery.viewPadding.bottom] into its bottom margin itself
/// because Scaffold(`extendBody: true`) lays it flush to the edge.
class _FloatingNavBar extends StatelessWidget {
  const _FloatingNavBar({required this.index, this.onTap});

  final int index;
  final ValueChanged<int>? onTap;

  static const _items = <(IconData, IconData, String)>[
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.search_rounded, Icons.search_rounded, 'Search'),
    (Icons.live_tv_outlined, Icons.live_tv_rounded, 'Live TV'),
    (Icons.bookmark_outline_rounded, Icons.bookmark_rounded, 'Watchlist'),
    (Icons.history_rounded, Icons.history_rounded, 'History'),
    (Icons.person_outline_rounded, Icons.person_rounded, 'Profile'),
  ];

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 6, 14, 10 + mq.viewPadding.bottom),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(28),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 22,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xCC10131A),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: Glass.hairline),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 7, 6, 5),
                  child: Row(
                    children: [
                      for (var i = 0; i < _items.length; i++)
                        Expanded(
                          child: _GlassNavItem(
                            icon: _items[i].$1,
                            activeIcon: _items[i].$2,
                            label: _items[i].$3,
                            active: index == i,
                            onTap: onTap == null ? null : () => onTap!(i),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One destination: a soft mint selection pill grows around the active
/// glyph, label beneath in compact 10.5px type.
class _GlassNavItem extends StatelessWidget {
  const _GlassNavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.active,
    this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: active ? 40 : 38,
                height: 30,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(15),
                  color: active
                      ? Glass.accent.withValues(alpha: 0.20)
                      : Colors.transparent,
                  border: Border.all(
                    color: active
                        ? Glass.accent.withValues(alpha: 0.55)
                        : Colors.transparent,
                  ),
                ),
                child: Icon(
                  active ? activeIcon : icon,
                  size: 21,
                  color: active ? Glass.accentBright : Glass.inkFaint,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  letterSpacing: 0.1,
                  height: 1.1,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? Glass.ink : Glass.inkFaint,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
