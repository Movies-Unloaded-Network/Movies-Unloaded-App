import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/haptics/app_haptics.dart';
import '../../../core/theme/glass.dart';
import '../../../core/widgets/common.dart';
import '../../../data/live_tv/live_tv_repo.dart';
import 'live_player_screen.dart';

const _accent = Glass.accent;
const _sheetBg = Glass.surface;

/// A filter chip backed by the iptv-org group keywords it matches. The
/// selected-country playlist is filtered in memory — no extra requests.
class _Category {
  const _Category(this.id, this.label, this.keys, this.icon);

  final String id;
  final String label;
  final List<String> keys;
  final IconData icon;

  bool matches(String? group) {
    if (group == null || group.isEmpty) return false;
    final g = group.toLowerCase();
    return keys.any(g.contains);
  }
}

const _categories = <_Category>[
  _Category('all', 'All', [], Icons.grid_view_rounded),
  _Category('news', 'News', ['news'], Icons.newspaper_rounded),
  _Category('sports', 'Sports', ['sport'], Icons.sports_soccer_rounded),
  _Category('movies', 'Movies', ['movie'], Icons.movie_rounded),
  _Category(
    'kids',
    'Kids',
    ['kid', 'child', 'cartoon', 'animation'],
    Icons.child_care_rounded,
  ),
  _Category(
    'entertainment',
    'Entertainment',
    ['entertainment'],
    Icons.celebration_rounded,
  ),
  _Category('music', 'Music', ['music'], Icons.music_note_rounded),
  _Category(
    'documentary',
    'Documentary',
    ['documentary'],
    Icons.public_rounded,
  ),
  _Category(
    'comedy',
    'Comedy',
    ['comedy'],
    Icons.sentiment_very_satisfied_rounded,
  ),
  _Category('series', 'Series', ['series'], Icons.theaters_rounded),
  _Category('science', 'Science', ['science'], Icons.science_rounded),
  _Category(
    'travel',
    'Travel',
    ['travel'],
    Icons.travel_explore_rounded,
  ),
  _Category(
    'cooking',
    'Cooking',
    ['cook', 'food'],
    Icons.restaurant_rounded,
  ),
  _Category('education', 'Education', ['education'], Icons.school_rounded),
  _Category(
    'business',
    'Business',
    ['business'],
    Icons.trending_up_rounded,
  ),
  _Category('culture', 'Culture', ['culture'], Icons.palette_rounded),
  _Category(
    'lifestyle',
    'Lifestyle',
    ['lifestyle'],
    Icons.self_improvement_rounded,
  ),
  _Category('weather', 'Weather', ['weather'], Icons.cloud_rounded),
  _Category(
    'religious',
    'Religious',
    ['religious', 'religion'],
    Icons.church_rounded,
  ),
  _Category(
    'family',
    'Family',
    ['family'],
    Icons.family_restroom_rounded,
  ),
  _Category('general', 'General', ['general'], Icons.tv_rounded),
];

/// Colored tag for the group a channel belongs to (mock palette).
Color _tagColor(String group) {
  final g = group.toLowerCase();
  if (g.contains('news')) return const Color(0xFF8B8BF6);
  if (g.contains('sport')) return const Color(0xFF55A6F6);
  if (g.contains('movie')) return const Color(0xFF5CC5F2);
  if (g.contains('entertainment')) return const Color(0xFFF06EB1);
  if (g.contains('kid') || g.contains('child') || g.contains('cartoon')) {
    return const Color(0xFFFFC94D);
  }
  if (g.contains('music')) return const Color(0xFF7BE0C3);
  if (g.contains('comedy')) return const Color(0xFFF2A25C);
  if (g.contains('documentary') || g.contains('culture')) {
    return const Color(0xFF83D3B6);
  }
  if (g.contains('religious')) return const Color(0xFFD9A96B);
  if (g.contains('weather')) return const Color(0xFF9CC4FA);
  return const Color(0xFF9BA7B4);
}

/// Browse free live TV channels from the iptv-org project with a
/// country-first experience: pick a country from the glowing selector
/// card, filter with category chips, flip the hero carousel, then tap a
/// glassy channel card to stream it in the built-in player.
class LiveTvScreen extends ConsumerStatefulWidget {
  const LiveTvScreen({super.key});

  @override
  ConsumerState<LiveTvScreen> createState() => _LiveTvScreenState();
}

class _LiveTvScreenState extends ConsumerState<LiveTvScreen> {
  // Start on India for the primary audience; easy to change from the card.
  String _selKey = 'c:IN';
  String _selName = 'India';
  String _selFlag = '🇮🇳';

  _Category _chip = _categories.first;
  bool _searchOpen = false;
  bool _sortDesc = false;
  String _query = '';
  int _page = 0;

  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _pageCtrl = PageController();
  Timer? _auto;

  @override
  void initState() {
    super.initState();
    // Hero carousel slowly auto-advances until the user swipes it.
    _auto = Timer.periodic(const Duration(seconds: 5), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (!_pageCtrl.hasClients) return;
      final next = _page < 2 ? _page + 1 : 0;
      if (next == 0) {
        _pageCtrl.jumpToPage(0);
      } else {
        _pageCtrl.animateToPage(
          next,
          duration: const Duration(milliseconds: 550),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    _auto?.cancel();
    _pageCtrl.dispose();
    _scrollCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  // India first for the primary audience, then alphabetical.
  List<IptvCountry> _sortedCountries(List<IptvCountry> list) {
    final out = <IptvCountry>[...list]..sort((a, b) {
        if (a.code == 'IN' && b.code != 'IN') return -1;
        if (b.code == 'IN' && a.code != 'IN') return 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    return out;
  }

  void _pickChip(_Category cat) {
    AppHaptics.selection();
    setState(() => _chip = cat);
    if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
  }

  void _closeSearch() {
    AppHaptics.light();
    _searchCtrl.clear();
    setState(() {
      _searchOpen = false;
      _query = '';
    });
  }

  void _pickCountry(IptvCountry c) {
    AppHaptics.selection();
    setState(() {
      _selKey = 'c:${c.code}';
      _selName = c.name;
      _selFlag = c.flag ?? '🏳️';
      _chip = _categories.first;
      _query = '';
      _searchCtrl.clear();
    });
    if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
  }

  List<LiveChannel> _filter(List<LiveChannel> src) {
    final q = _query.trim().toLowerCase();
    final all = _chip.id == 'all';
    return [
      for (final ch in src)
        if ((all || _chip.matches(ch.group)) &&
            (q.isEmpty || ch.name.toLowerCase().contains(q)))
          ch,
    ]..sort((a, b) => _sortDesc
        ? b.name.toLowerCase().compareTo(a.name.toLowerCase())
        : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  Future<void> _showCountrySheet(List<IptvCountry> countries) async {
    AppHaptics.selection();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (_) => _CountrySheet(
        countries: _sortedCountries(countries),
        picked: _selName,
        onPick: (sheetCtx, country) {
          Navigator.of(sheetCtx).pop();
          if (!mounted) return;
          _pickCountry(country);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final playlist = ref.watch(iptvPlaylistProvider(_selKey));
    final loaded = playlist.valueOrNull;

    return Container(
      decoration: Glass.page,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            color: _accent,
            backgroundColor: const Color(0xFF1A1A20),
            onRefresh: () async {
              ref.invalidate(iptvPlaylistProvider(_selKey));
              await ref.read(iptvPlaylistProvider(_selKey).future);
            },
            child: CustomScrollView(
              controller: _scrollCtrl,
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              slivers: [
                SliverToBoxAdapter(child: _header()),
                SliverToBoxAdapter(child: _countryCard(loaded)),
                if (_searchOpen) SliverToBoxAdapter(child: _searchField()),
                SliverToBoxAdapter(child: _chipRow()),
                SliverToBoxAdapter(child: _carousel()),
                SliverToBoxAdapter(child: _listHeader(loaded?.length)),
                _channelSliver(playlist, loaded),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---- Header -----------------------------------------------------------

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 16, 2),
      child: Row(
        children: [
          const CustomPaint(
            size: Size(50, 40),
            painter: _TvLogoPainter(),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    text: 'Live ',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                    ),
                    children: [
                      TextSpan(
                        text: 'TV',
                        style: TextStyle(color: _accent),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Watch live channels from around the world',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white60,
                    fontSize: 12.5,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _circleBtn(
            icon: _searchOpen ? Icons.close_rounded : Icons.search_rounded,
            onTap: () {
              AppHaptics.selection();
              if (_searchOpen) {
                _closeSearch();
              } else {
                setState(() => _searchOpen = true);
              }
            },
          ),
          const SizedBox(width: 10),
          _circleBtn(
            icon: Icons.settings_outlined,
            onTap: () {
              AppHaptics.selection();
              context.push('/settings');
            },
          ),
        ],
      ),
    );
  }

  Widget _circleBtn({required IconData icon, required VoidCallback onTap}) {
    return Material(
      color: Colors.white.withValues(alpha: 0.06),
      shape: CircleBorder(
        side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 46,
          height: 46,
          child: Icon(icon, size: 20, color: Colors.white70),
        ),
      ),
    );
  }

  Widget _searchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: TextField(
        controller: _searchCtrl,
        autofocus: true,
        onChanged: (v) => setState(() => _query = v),
        style: const TextStyle(color: Colors.white, fontSize: 14),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Search channels',
          hintStyle: const TextStyle(color: Colors.white38, fontSize: 14),
          prefixIcon: const Icon(Icons.search_rounded,
              color: Colors.white38, size: 20),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded,
                      color: Colors.white38, size: 18),
                  onPressed: _closeSearch,
                ),
          filled: true,
          fillColor: Colors.white.withValues(alpha: 0.06),
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  // ---- Country selector ---------------------------------------------------

  Widget _countryCard(List<LiveChannel>? channels) {
    final countries = ref.watch(iptvCountriesProvider);
    final data = countries.valueOrNull;
    final busy = countries.isLoading;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        height: 74,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: _accent.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _accent.withValues(alpha: 0.55)),
          boxShadow: [
            BoxShadow(
              color: _accent.withValues(alpha: 0.10),
              blurRadius: 18,
            ),
          ],
        ),
        child: Row(
          children: [
            Expanded(
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: busy ? null : () => _changeCountry(data),
                  child: Row(
                    children: [
                      Text(
                        _selFlag,
                        style: const TextStyle(fontSize: 28, height: 1),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    _selName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.1,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 19,
                                  color: Colors.white60,
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              channels == null
                                  ? 'Live Channels'
                                  : '${channels.length} Channels',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color:
                                    Colors.white.withValues(alpha: 0.45),
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Material(
              color: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: Colors.white.withValues(alpha: 0.22),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: busy ? null : () => _changeCountry(data),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 13, vertical: 9),
                  child: Row(
                    children: [
                      const Icon(Icons.swap_horiz_rounded,
                          size: 16, color: _accent),
                      const SizedBox(width: 6),
                      Text(
                        'Change',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.9),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _changeCountry(List<IptvCountry>? data) {
    if (data == null || data.isEmpty) {
      AppHaptics.light();
      ref.invalidate(iptvCountriesProvider);
      return;
    }
    _showCountrySheet(data);
  }

  // ---- Category chips -------------------------------------------------------

  Widget _chipRow() {
    return SizedBox(
      height: 46,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        itemCount: _categories.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final c = _categories[i];
          final active = c.id == _chip.id;
          return Material(
            color: active
                ? _accent
                : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(21),
            shape: StadiumBorder(
              side: BorderSide(
                color: active
                    ? _accent
                    : Colors.white.withValues(alpha: 0.12),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _pickChip(c),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      c.icon,
                      size: 16,
                      color: active
                          ? Glass.onAccent
                          : Colors.white.withValues(alpha: 0.75),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      c.label,
                      style: TextStyle(
                        color: active ? Glass.onAccent : Colors.white,
                        fontSize: 12.5,
                        fontWeight:
                            active ? FontWeight.w800 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ---- Hero carousel ----------------------------------------------------------

  Widget _carousel() {
    return Column(
      children: [
        SizedBox(
          height: 172,
          child: PageView.builder(
            controller: _pageCtrl,
            onPageChanged: (i) => setState(() => _page = i),
            itemCount: 3,
            itemBuilder: (_, i) {
              if (i == 1) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _bannerCard(
                    word: 'Sports',
                    desc: 'Catch every live match, tournament and update '
                        'in HD quality — free, anywhere.',
                    emoji: '🏏',
                    onTap: () => _gotoChip('sports'),
                  ),
                );
              }
              if (i == 2) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _bannerCard(
                    word: 'News',
                    desc: 'Stay ahead with breaking news and headlines '
                        'from every corner of the world.',
                    emoji: '📰',
                    onTap: () => _gotoChip('news'),
                  ),
                );
              }
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _bannerCard(
                  word: _selName,
                  desc: 'Watch your favourite channels in high quality, '
                      'anytime anywhere.',
                  emoji: _selFlag,
                  onTap: () => _gotoChip('all'),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < 3; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                width: i == _page ? 18 : 6,
                height: 6,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: i == _page
                      ? _accent
                      : Colors.white.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
          ],
        ),
      ],
    );
  }

  void _gotoChip(String id) {
    final cat =
        _categories.firstWhere((c) => c.id == id, orElse: () => _categories.first);
    _pickChip(cat);
  }

  Widget _bannerCard({
    required String word,
    required String desc,
    required String emoji,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF12312A), Color(0xFF0D1117)],
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Stack(
            children: [
              Positioned(
                right: -26,
                top: -30,
                child: Container(
                  width: 170,
                  height: 170,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _accent.withValues(alpha: 0.10),
                  ),
                ),
              ),
              Positioned(
                right: 18,
                bottom: -36,
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _accent.withValues(alpha: 0.12),
                  ),
                ),
              ),
              Positioned.fill(
                child: Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 0, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text.rich(
                              TextSpan(
                                text: 'Live ',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 23,
                                  fontWeight: FontWeight.w800,
                                  height: 1.15,
                                ),
                                children: [
                                  TextSpan(
                                    text: word,
                                    style: const TextStyle(color: _accent),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              desc,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.55),
                                fontSize: 11.5,
                                height: 1.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        emoji,
                        style: const TextStyle(fontSize: 74, height: 1),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- Channel list -------------------------------------------------------------

  Widget _listHeader(int? count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 28,
            decoration: BoxDecoration(
              color: _accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(9),
            ),
            child: const CustomPaint(
              size: Size(24, 18),
              painter: _TvLogoPainter(stroke: 2.4),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _chip.id == 'all'
                      ? 'All Channels'
                      : '${_chip.label} Channels',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  count == null ? _selName : '$count Channels • $_selName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.42),
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _sortMenu(),
        ],
      ),
    );
  }

  Widget _sortMenu() {
    return PopupMenuButton<bool>(
      tooltip: 'Sort',
      color: const Color(0xFF232830),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: (v) {
        AppHaptics.selection();
        setState(() => _sortDesc = v);
      },
      itemBuilder: (_) => [
        for (final e in [(false, 'A → Z'), (true, 'Z → A')])
          PopupMenuItem<bool>(
            value: e.$1,
            child: Row(
              children: [
                _sortDesc == e.$1
                    ? const Icon(Icons.check_rounded,
                        size: 16, color: _accent)
                    : const SizedBox(width: 16),
                const SizedBox(width: 6),
                Text(
                  e.$2,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: const Row(
          children: [
            Icon(Icons.sort_rounded, size: 15, color: Colors.white70),
            SizedBox(width: 6),
            Text(
              'Sort',
              style: TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _channelSliver(
    AsyncValue<List<LiveChannel>> playlist,
    List<LiveChannel>? loaded,
  ) {
    if (playlist.hasError && loaded == null) {
      return SliverToBoxAdapter(
        child: ErrorView(
          message: 'Could not load channels. Check your connection.',
          onRetry: () => ref.invalidate(iptvPlaylistProvider(_selKey)),
        ),
      );
    }
    if (loaded == null) {
      return const SliverToBoxAdapter(child: _ChannelSkeletons());
    }

    final shown = _filter(loaded);
    if (loaded.isEmpty) {
      return SliverToBoxAdapter(
        child: _emptyPanel(
          title: 'No channels available',
          sub: 'This selection has no channels right now — try again later.',
        ),
      );
    }
    if (shown.isEmpty) {
      final q = _query.trim();
      if (q.isNotEmpty) {
        return SliverToBoxAdapter(
          child: _emptyPanel(
            title: 'No matches',
            sub: 'Nothing matches "$q" in this list.',
            action: FilledButton(
              onPressed: _closeSearch,
              child: const Text('Clear Search'),
            ),
          ),
        );
      }
      return SliverToBoxAdapter(
        child: _emptyPanel(
          title: 'No ${_chip.label} channels here',
          sub: '$_selName has no channels in this category yet.',
          action: FilledButton(
            onPressed: () => _pickChip(_categories.first),
            child: const Text('Show All'),
          ),
        ),
      );
    }
    final navInset = MediaQuery.viewPaddingOf(context).bottom + 92;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, navInset),
      sliver: SliverList.builder(
        itemCount: shown.length,
        itemBuilder: (_, i) => _channelTile(shown, i),
      ),
    );
  }

  Widget _emptyPanel({
    required String title,
    required String sub,
    Widget? action,
  }) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Glass.panel(
        radius: 18,
        child: Column(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _accent.withValues(alpha: 0.14),
              ),
              child: const Icon(Icons.sensors_rounded,
                  color: Glass.accentBright, size: 24),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              sub,
              textAlign: TextAlign.center,
              style:
                  TextStyle(color: Colors.white.withValues(alpha: 0.45)),
            ),
            if (action != null) ...[
              const SizedBox(height: 12),
              action,
            ],
          ],
        ),
      ),
    );
  }

  Widget _channelTile(List<LiveChannel> list, int i) {
    final ch = list[i];
    final group = (ch.group ?? '').trim();

    // Tags: category color chip, HD when the name implies it, and the
    // mirror count when more than one server backs the stream.
    final tags = <Widget>[];
    if (group.isNotEmpty) {
      tags.add(_miniTag(group.split(';').first.trim(), _tagColor(group)));
    }
    final n = ch.name.toLowerCase();
    if (n.contains('hd') || n.contains('1080') || n.contains('720')) {
      tags.add(_miniTag('HD', _accent));
    }
    if (ch.streams.length > 1) {
      tags.add(_srcTag('${ch.streams.length} Src'));
    }

    return FadeSlideIn(
      delayMs: (i * 40).clamp(0, 400),
      dy: 18,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: Glass.surface,
          borderRadius: BorderRadius.circular(18),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: Glass.hairline),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _play(list, i),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: Glass.surfaceSoft,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Glass.hairline),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: (ch.logo == null || ch.logo!.isEmpty)
                        ? const Icon(
                            Icons.tv_rounded,
                            color: Colors.white38,
                            size: 22,
                          )
                        : CachedNetworkImage(
                            imageUrl: ch.logo!,
                            fit: BoxFit.contain,
                            fadeInDuration:
                                const Duration(milliseconds: 120),
                            errorWidget: (_, _, _) => const Icon(
                              Icons.tv_rounded,
                              color: Colors.white38,
                              size: 22,
                            ),
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ch.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          group.isEmpty ? 'Live Channel' : group,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.38),
                            fontSize: 11.5,
                          ),
                        ),
                        if (tags.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: tags.take(3).toList(),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Material(
                    color: _accent.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: _accent.withValues(alpha: 0.6),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => _play(list, i),
                      child: const SizedBox(
                        width: 46,
                        height: 46,
                        child: Icon(
                          Icons.play_arrow_rounded,
                          color: _accent,
                          size: 26,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _play(List<LiveChannel> list, int i) {
    AppHaptics.medium();
    context.push(
      '/live-player',
      extra: LivePlayerArgs(
        channels: list,
        index: i,
        title: _chip.id == 'all' ? _selName : '${_chip.label} · $_selName',
      ),
    );
  }

  static Widget _miniTag(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.55)),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: color.withValues(alpha: 0.95),
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      );

  static Widget _srcTag(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
}

/// Skeleton state while a playlist is loading.
class _ChannelSkeletons extends StatelessWidget {
  const _ChannelSkeletons();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          for (var i = 0; i < 5; i++)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: SkeletonBox(height: 78, radius: 18),
            ),
        ],
      ),
    );
  }
}

/// The channel-logo TV glyph drawn by hand so it stays crisp at any size.
class _TvLogoPainter extends CustomPainter {
  const _TvLogoPainter({this.stroke = 2.8});

  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final boxPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = _accent;

    // Screen box.
    final box = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, h * 0.30, w, h * 0.70),
      Radius.circular(w * 0.20),
    );
    canvas.drawRRect(box, boxPaint);

    // Antennas — two short outward strokes rising from the box corners.
    canvas.drawLine(
      Offset(w * 0.22, h * 0.02),
      Offset(w * 0.05, h * 0.30),
      boxPaint,
    );
    canvas.drawLine(
      Offset(w * 0.78, h * 0.02),
      Offset(w * 0.95, h * 0.30),
      boxPaint,
    );

    // Play triangle.
    final tri = Paint()..color = _accent;
    final c = Offset(w / 2, h * 0.65);
    final path = Path()
      ..moveTo(c.dx - w * 0.10, c.dy - h * 0.16)
      ..lineTo(c.dx + w * 0.16, c.dy)
      ..lineTo(c.dx - w * 0.10, c.dy + h * 0.16)
      ..close();
    canvas.drawPath(path, tri);
  }

  @override
  bool shouldRepaint(covariant _TvLogoPainter oldDelegate) =>
      oldDelegate.stroke != stroke;
}

/// Sheet chrome shared by the country dropdown.
Widget _sheetChrome({
  required BuildContext context,
  required String title,
  required String subtitle,
  required List<Widget> children,
}) {
  final media = MediaQuery.of(context);
  return Container(
    constraints: BoxConstraints(maxHeight: media.size.height * 0.88),
    clipBehavior: Clip.antiAlias,
    decoration: const BoxDecoration(
      color: _sheetBg,
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      border: Border(
        top: BorderSide(color: Color(0x14FFFFFF)),
      ),
      boxShadow: [
        BoxShadow(
            color: Colors.black54, blurRadius: 24, offset: Offset(0, -6)),
      ],
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 12, 12),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: _accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.arrow_drop_down_rounded,
                    size: 22, color: _accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style:
                          const TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded,
                    size: 22, color: Colors.white70),
              ),
            ],
          ),
        ),
        ...children,
      ],
    ),
  );
}

class _CountrySheet extends StatefulWidget {
  const _CountrySheet({
    required this.countries,
    required this.picked,
    required this.onPick,
  });

  final List<IptvCountry> countries;
  final String? picked;
  final void Function(BuildContext sheetCtx, IptvCountry country) onPick;

  @override
  State<_CountrySheet> createState() => _CountrySheetState();
}

class _CountrySheetState extends State<_CountrySheet> {
  String _q = '';

  List<IptvCountry> get _filtered {
    final q = _q.trim().toLowerCase();
    if (q.isEmpty) return widget.countries;
    return widget.countries
        .where((c) =>
            c.name.toLowerCase().contains(q) || c.code.toLowerCase() == q)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    return _sheetChrome(
      context: context,
      title: 'Select country',
      subtitle: '${widget.countries.length} countries',
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            onChanged: (v) => setState(() => _q = v),
            autofocus: false,
            style: const TextStyle(color: Colors.white, fontSize: 14),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search countries',
              hintStyle:
                  const TextStyle(color: Colors.white38, fontSize: 14),
              prefixIcon: const Icon(Icons.search_rounded,
                  color: Colors.white38, size: 20),
              suffixIcon: _q.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded,
                          color: Colors.white38, size: 18),
                      onPressed: () => setState(() => _q = ''),
                    ),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.06),
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 16),
            itemCount: list.length,
            itemBuilder: (_, i) {
              final c = list[i];
              final picked = c.name == widget.picked;
              return ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                leading: Text(
                  c.flag ?? '🏳️',
                  style: const TextStyle(fontSize: 24),
                ),
                title: Text(
                  c.name,
                  style: TextStyle(
                    color: picked ? _accent : Colors.white,
                    fontSize: 14,
                    fontWeight: picked ? FontWeight.w800 : FontWeight.w600,
                  ),
                ),
                trailing: picked
                    ? const Icon(Icons.check_rounded,
                        color: _accent, size: 20)
                    : Text(
                        c.code,
                        style: const TextStyle(
                            color: Colors.white30, fontSize: 11),
                      ),
                onTap: () => widget.onPick(context, c),
              );
            },
          ),
        ),
      ],
    );
  }
}
