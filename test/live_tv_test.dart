import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/live_tv/live_tv_repo.dart';

void main() {
  group('parseM3u', () {
    test('parses a basic entry with attributes', () {
      const src = '''
#EXTM3U
#EXTINF:-1 tvg-id="CapitalTVHD.np@SD" tvg-logo="https://i.imgur.com/hb4bq1t.png" group-title="General",Capital TV HD (1080p)
https://streaming.tvnepal.com:19360/capitaltv/capitaltv.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      expect(list.first.name, 'Capital TV HD (1080p)');
      expect(list.first.url, 'https://streaming.tvnepal.com:19360/capitaltv/capitaltv.m3u8');
      expect(list.first.logo, 'https://i.imgur.com/hb4bq1t.png');
      expect(list.first.group, 'General');
      expect(list.first.tvgId, 'CapitalTVHD.np@SD');
    });

    test('channel name with comma in quoted attribute parses fully', () {
      const src = '''
#EXTINF:-1 tvg-logo="https://x/logo.png" group-title="News, World",BBC News, World Service
https://example.com/bbc/index.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      expect(list.first.name, 'BBC News, World Service');
      expect(list.first.group, 'News, World');
    });

    test('name with comma but no attributes', () {
      const src = '''
#EXTINF:-1,Channel 5, The Best
http://example.com/c5.m3u8
''';
      final list = parseM3u(src);
      expect(list.first.name, 'Channel 5, The Best');
    });

    test('picks up inline http-referrer and http-user-agent attrs', () {
      const src = '''
#EXTINF:-1 tvg-logo="https://x/l.png" http-referrer="https://bhoomtv.org/" http-user-agent="Mozilla/5.0 Test" group-title="Entertainment",MTV (India) (576p)
https://yupp.example/out/v1/index.m3u8
''';
      final list = parseM3u(src);
      expect(list.first.primary.referrer, 'https://bhoomtv.org/');
      expect(list.first.primary.userAgent, 'Mozilla/5.0 Test');
      expect(list.first.httpHeaders['Referer'], 'https://bhoomtv.org/');
      expect(list.first.httpHeaders['User-Agent'], 'Mozilla/5.0 Test');
    });

    test('EXTVLCOPT lines between EXTINF and URL attach to the channel',
        () {
      const src = '''
#EXTINF:-1 tvg-id="X" tvg-logo="https://x/l.png" group-title="Music",X Music
#EXTVLCOPT:http-referrer=https://ref.example/
#EXTVLCOPT:http-user-agent=Mozilla/5.0 VLC
https://example.com/x.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      expect(list.first.primary.referrer, 'https://ref.example/');
      expect(list.first.primary.userAgent, 'Mozilla/5.0 VLC');
    });

    test('skips entries whose next line is not a URL', () {
      const src = '''
#EXTINF:-1 group-title="General",Ghost Channel
#EXTINF:-1 group-title="General",Real Channel
https://example.com/real.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      expect(list.first.name, 'Real Channel');
    });

    test('ignores non-http entries and URL-less leftovers', () {
      const src = '''
#EXTINF:-1 group-title="General",RTMP Channel
rtmp://example.com/live/stream
#EXTINF:-1 group-title="General",HTTP Channel
http://example.com/ok.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      expect(list.first.name, 'HTTP Channel');
    });

    test('dedupes same name + group and keeps different groups', () {
      const src = '''
#EXTINF:-1 group-title="General",Same TV
https://a.example/1.m3u8
#EXTINF:-1 group-title="General",Same TV
https://a.example/2.m3u8
#EXTINF:-1 group-title="Music",Same TV
https://a.example/3.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(2));
      expect(list.map((c) => c.group).toSet(), {'General', 'Music'});
      // Same name + group without tvg-id: one channel, both URLs kept
      // as fallback sources.
      final general = list.firstWhere((c) => c.group == 'General');
      expect(general.streams, hasLength(2));
      expect(general.streams.first.url, 'https://a.example/1.m3u8');
      expect(general.streams.last.url, 'https://a.example/2.m3u8');
    });

    test('groups same tvg-id entries into one channel with all sources',
        () {
      const src = '''
#EXTINF:-1 tvg-id="9XM.in@SD",9XM (1080p)
https://cdn.pishow.tv/ott/live/1613/master.m3u8
#EXTINF:-1 tvg-id="9XM.in@SD",9XM (1080p)
https://9xjio.wiseplayout.com/9XM/master.m3u8
#EXTINF:-1 tvg-id="9XM.in@SD",9XM (576p)
https://epiconvh.akamaized.net/live/9XM/master.m3u8
#EXTINF:-1 tvg-id="9XM.in@SD",9XM (576p)
https://streams.tangotv.in/9XM/ORIGIN/index.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      final ch = list.first;
      expect(ch.name, '9XM (1080p)');
      expect(ch.tvgId, '9XM.in@SD');
      expect(ch.streams, hasLength(4));
      expect(ch.streams.first.url,
          'https://cdn.pishow.tv/ott/live/1613/master.m3u8');
      expect(ch.streams.last.url,
          'https://streams.tangotv.in/9XM/ORIGIN/index.m3u8');
      for (var i = 0; i < ch.streams.length - 1; i++) {
        expect(ch.streams[i].url, isNot(ch.streams[i + 1].url));
      }
    });

    test('keeps per-source headers on each grouped source', () {
      const src = '''
#EXTINF:-1 tvg-id="X.in@SD" http-referrer="https://a.example/" group-title="Music",X TV
https://a.example/1.m3u8
#EXTINF:-1 tvg-id="X.in@SD" group-title="Music",X TV
https://b.example/2.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      final ch = list.first;
      expect(ch.streams, hasLength(2));
      expect(ch.streams[0].httpHeaders['Referer'], 'https://a.example/');
      expect(ch.streams[1].httpHeaders, isEmpty);
    });

    test('dedupes an identical URL repeated for the same tvg-id', () {
      const src = '''
#EXTINF:-1 tvg-id="X.in@SD",X TV
https://example.com/x.m3u8
#EXTINF:-1 tvg-id="X.in@SD",X TV
https://example.com/x.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      expect(list.first.streams, hasLength(1));
    });

    test('tolerates EXTGRP, blank lines and CRLF input', () {
      final src = [
        '#EXTM3U',
        '#EXTINF:-1 group-title="Kids",Kids One',
        '#EXTGRP:Kids',
        'https://example.com/k1.m3u8',
        '',
        '#EXTINF:-1 group-title="News",News One',
        '',
        'https://example.com/n1.m3u8',
        '',
      ].join('\r\n');
      final list = parseM3u(src);
      expect(list, hasLength(2));
      expect(list[0].name, 'Kids One');
      expect(list[1].url, 'https://example.com/n1.m3u8');
    });

    test('falls back to group name when display name is missing', () {
      const src = '''
#EXTINF:-1 group-title="Sports",,
http://example.com/sport.m3u8
''';
      final list = parseM3u(src);
      expect(list, hasLength(1));
      expect(list.first.name, 'Sports');
    });

    test('honors the limit', () {
      final buf = StringBuffer('#EXTM3U\n');
      for (var i = 0; i < 10; i++) {
        buf.writeln('#EXTINF:-1 group-title="G",Ch $i');
        buf.writeln('https://example.com/$i.m3u8');
      }
      final list = parseM3u(buf.toString(), limit: 4);
      expect(list, hasLength(4));
    });

    test('empty input yields empty list', () {
      expect(parseM3u(''), isEmpty);
      expect(parseM3u('#EXTM3U\n'), isEmpty);
    });
  });

  group('mergeApiStreams', () {
    test('appends database mirrors by base channel id', () {
      final channels = parseM3u('''
#EXTINF:-1 tvg-id="9XM.in@SD" group-title="Music",9XM (1080p)
https://9xjio.wiseplayout.com/9XM/master.m3u8
''');
      final records = <Map<String, Object?>>[
        {
          'channel': '9XM.in',
          'url': 'https://9xjio.wiseplayout.com/9XM/master.m3u8',
          'user_agent': null,
          'referrer': null,
        },
        {
          'channel': '9XM.in',
          'url': 'https://epiconvh.akamaized.net/live/9XM/master.m3u8',
          'user_agent': 'UA/1',
          'referrer': 'https://ref.example/',
        },
        {
          'channel': '9XM.in',
          'url': 'https://streams.tangotv.in/9XM/ORIGIN/index.m3u8',
        },
      ];
      mergeApiStreams(channels, records);
      final ch = channels.single;
      expect(ch.streams.map((s) => s.url), [
        'https://9xjio.wiseplayout.com/9XM/master.m3u8',
        'https://epiconvh.akamaized.net/live/9XM/master.m3u8',
        'https://streams.tangotv.in/9XM/ORIGIN/index.m3u8',
      ]);
      expect(ch.streams[1].userAgent, 'UA/1');
      expect(ch.streams[1].referrer, 'https://ref.example/');
    });

    test('ignores blank records and unmatched or tvg-id-less channels', () {
      final channels = parseM3u('''
#EXTINF:-1 tvg-id="X.in@SD",X TV
https://x.example/1.m3u8
#EXTINF:-1 group-title="General",No Id TV
https://no.example/1.m3u8
''');
      mergeApiStreams(channels, <Map<String, Object?>>[
        {'channel': null, 'url': 'https://orphan.example/1.m3u8'},
        {'channel': 'X.in', 'url': null},
        {'channel': 'Other.in', 'url': 'https://other.example/1.m3u8'},
      ]);
      expect(channels[0].streams, hasLength(1));
      expect(channels[1].streams, hasLength(1));
    });

    test('matches base id when the playlist tvg-id has no feed suffix', () {
      final channels = parseM3u('''
#EXTINF:-1 tvg-id="Y.in",Y TV
https://y.example/1.m3u8
''');
      mergeApiStreams(channels, <Map<String, Object?>>[
        {'channel': 'Y.in', 'url': 'https://y.example/2.m3u8'},
      ]);
      expect(channels.single.streams, hasLength(2));
    });

    test('ranks mirrors best-quality-first after merging', () {
      final channels = parseM3u('''
#EXTINF:-1 tvg-id="Z.in@SD" group-title="News",Z TV (480p)
https://z.example/sd.m3u8
''');
      mergeApiStreams(channels, <Map<String, Object?>>[
        {
          'channel': 'Z.in',
          'url': 'https://z.example/hd.m3u8',
          'quality': '720p',
        },
        {
          'channel': 'Z.in',
          'url': 'https://z.example/fhd.m3u8',
          'quality': '1080p',
        },
      ]);
      expect(
        channels.single.streams.map((s) => (s.url, s.height)),
        [
          ('https://z.example/fhd.m3u8', 1080),
          ('https://z.example/hd.m3u8', 720),
          ('https://z.example/sd.m3u8', 480),
        ],
      );
    });

    test('ties keep the original (playlist-first) order', () {
      final channels = parseM3u('''
#EXTINF:-1 tvg-id="Q.in@SD" group-title="Music",Q TV (1080p)
https://q.example/playlist.m3u8
''');
      // Every source shares the same (playlist) quality — the reorder
      // must keep the playlist source at the front and DB extras in
      // their arrival order.
      mergeApiStreams(channels, <Map<String, Object?>>[
        {'channel': 'Q.in', 'url': 'https://q.example/dupe.m3u8'},
        {'channel': 'Q.in', 'url': 'https://q.example/alt.m3u8'},
      ]);
      expect(channels.single.streams.map((s) => s.url), [
        'https://q.example/playlist.m3u8',
        'https://q.example/dupe.m3u8',
        'https://q.example/alt.m3u8',
      ]);
    });
  });
}
