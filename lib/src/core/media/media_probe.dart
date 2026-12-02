import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_min/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min/media_information.dart';
import 'package:ffmpeg_kit_flutter_new_min/return_code.dart';
import 'package:ffmpeg_kit_flutter_new_min/stream_information.dart';

import '../../data/download/viduki_links.dart';

/// Real stream metadata read by FFprobe from a downloaded file.
///
/// Nothing here is inferred from the release name: resolution, codecs,
/// HDR, languages and duration all come from the file's own headers.
class ProbedMedia {
  const ProbedMedia({
    this.quality = '',
    this.resolution = '',
    this.videoCodec = '',
    this.videoProfile = '',
    this.fps = '',
    this.bitDepth = '',
    this.hdr = '',
    this.audioCodec = '',
    this.channels = '',
    this.audioLanguages = '',
    this.subtitles = 'None',
    this.container = '',
    this.duration = '',
    this.size = '',
    this.bitrate = '',
    this.source = '',
    this.sizeBytes = 0,
  });

  /// Nominal quality token, e.g. `1080p`, derived from the real width.
  final String quality;

  /// Exact frame size, e.g. `1920×800`.
  final String resolution;

  final String videoCodec;
  final String videoProfile;
  final String fps;
  final String bitDepth;
  final String hdr;
  final String audioCodec;
  final String channels;
  final String audioLanguages;
  final String subtitles;
  final String container;
  final String duration;
  final String size;
  final String bitrate;
  final String source;
  final int sizeBytes;

  String get videoCodecFull {
    if (videoCodec.isEmpty) return '';
    if (videoProfile.isEmpty) return videoCodec;
    return '$videoCodec ($videoProfile)';
  }

  /// Bridge into the existing player/quality widgets.
  MediaInfo toMediaInfo() => MediaInfo(
    res: quality,
    codec: videoCodecFull,
    bitDepth: bitDepth,
    hdr: hdr == 'SDR' ? '' : hdr,
    fps: fps,
    audio: audioCodec,
    channels: channels,
    languages: audioLanguages,
    subs: subtitles == 'None' ? '' : subtitles,
    source: source,
    container: container.toLowerCase(),
    size: size,
    duration: duration,
  );

  /// Full field list for the downloaded-file Details sheet.
  List<({String label, String value})> get detailsRows {
    String orMissing(String value) =>
        value.trim().isEmpty ? 'Not listed' : value.trim();
    final res = resolution.isEmpty
        ? orMissing(quality)
        : quality.isEmpty
        ? resolution
        : '$resolution ($quality)';
    return [
      (label: 'Resolution', value: res),
      (label: 'Video codec', value: orMissing(videoCodecFull)),
      (label: 'Frame rate', value: fps.isEmpty ? 'Not listed' : '$fps fps'),
      (label: 'Bit depth', value: orMissing(bitDepth)),
      (label: 'HDR', value: orMissing(hdr)),
      (label: 'Audio codec', value: orMissing(audioCodec)),
      (label: 'Channels', value: orMissing(channels)),
      (label: 'Audio languages', value: orMissing(audioLanguages)),
      (label: 'Subtitles', value: orMissing(subtitles)),
      (label: 'Container', value: orMissing(container)),
      (label: 'Duration', value: orMissing(duration)),
      (label: 'Bitrate', value: orMissing(bitrate)),
      (label: 'Size', value: orMissing(size)),
      if (source.isNotEmpty) (label: 'Source', value: source),
    ];
  }

  static ProbedMedia fromInformation(
    String path,
    MediaInformation information,
  ) {
    final streams = information.getStreams();
    final video = _firstVideo(streams);
    final audios = streams
        .where((s) => s.getType() == 'audio')
        .toList(growable: false);
    final subs = streams
        .where((s) => s.getType() == 'subtitle')
        .toList(growable: false);

    final videoRaw = video?.getAllProperties() ?? const <dynamic, dynamic>{};
    final width = _int(video?.getWidth()) ?? 0;
    final height = _int(video?.getHeight()) ?? 0;
    final pixFmt = '${videoRaw['pix_fmt'] ?? ''}'.toLowerCase();
    final transfer = '${videoRaw['color_transfer'] ?? ''}'.toLowerCase();
    final primaries = '${videoRaw['color_primaries'] ?? ''}'.toLowerCase();
    final sideData = '${videoRaw['side_data_list'] ?? ''}'.toLowerCase();
    final codecRaw = _lower(video?.getCodec());
    final profile = '${videoRaw['profile'] ?? ''}'.trim();

    final audioLanguages = <String>[];
    final subtitleLanguages = <String>[];
    for (final audio in audios) {
      final language = _language(audio);
      if (language.isNotEmpty) _addUnique(audioLanguages, language);
    }
    for (final sub in subs) {
      final language = _language(sub);
      if (language.isNotEmpty) _addUnique(subtitleLanguages, language);
    }

    final firstAudio = audios.isEmpty ? null : audios.first;
    final formatName = _lower(information.getFormat());
    final sizeBytes = _int(information.getSize()) ?? _fileSize(path);
    final durationSeconds = _double(information.getDuration());
    final bitrate = _int(information.getBitrate());
    final tags = information.getTags();
    final source = '${tags?['source'] ?? tags?['encoded_by'] ?? ''}'.trim();

    return ProbedMedia(
      quality: _quality(width, height),
      resolution: width > 0 && height > 0 ? '$width×$height' : '',
      videoCodec: _videoCodec(codecRaw),
      videoProfile: profile,
      fps: _fps(video),
      bitDepth: _bitDepth(videoRaw, pixFmt),
      hdr: _hdr(transfer, primaries, sideData),
      audioCodec: _audioCodec(_lower(firstAudio?.getCodec())),
      channels: _channels(firstAudio),
      audioLanguages: audioLanguages.join(', '),
      subtitles: subtitleLanguages.isEmpty
          ? 'None'
          : subtitleLanguages.join(', '),
      container: _container(formatName, path),
      duration: _duration(durationSeconds),
      size: _bytes(sizeBytes),
      bitrate: _bitrate(bitrate),
      source: source,
      sizeBytes: sizeBytes,
    );
  }

  static StreamInformation? _firstVideo(List<StreamInformation> streams) {
    for (final stream in streams) {
      if (stream.getType() != 'video') continue;
      final raw = stream.getAllProperties();
      final disposition = raw?['disposition'];
      if (disposition is Map && disposition['attached_pic'] == 1) continue;
      if ((_int(stream.getWidth()) ?? 0) > 0 ||
          (_int(stream.getHeight()) ?? 0) > 0) {
        return stream;
      }
    }
    for (final stream in streams) {
      if (stream.getType() == 'video') return stream;
    }
    return null;
  }

  static String _language(StreamInformation stream) {
    final tags = stream.getTags();
    final code = '${tags?['language'] ?? ''}'.trim();
    final title = '${tags?['title'] ?? ''}'.trim();
    if (code.isNotEmpty && code.toLowerCase() != 'und') {
      return _languageName(code);
    }
    if (title.isNotEmpty) return title;
    return '';
  }

  static String _languageName(String raw) {
    final code = raw.toLowerCase().split(RegExp(r'[-_]')).first;
    const names = <String, String>{
      'en': 'English',
      'eng': 'English',
      'hi': 'Hindi',
      'hin': 'Hindi',
      'ta': 'Tamil',
      'tam': 'Tamil',
      'te': 'Telugu',
      'tel': 'Telugu',
      'ml': 'Malayalam',
      'mal': 'Malayalam',
      'kn': 'Kannada',
      'kan': 'Kannada',
      'bn': 'Bengali',
      'ben': 'Bengali',
      'mr': 'Marathi',
      'mar': 'Marathi',
      'pa': 'Punjabi',
      'pan': 'Punjabi',
      'gu': 'Gujarati',
      'guj': 'Gujarati',
      'ur': 'Urdu',
      'urd': 'Urdu',
      'es': 'Spanish',
      'spa': 'Spanish',
      'fr': 'French',
      'fre': 'French',
      'fra': 'French',
      'de': 'German',
      'ger': 'German',
      'deu': 'German',
      'it': 'Italian',
      'ita': 'Italian',
      'ja': 'Japanese',
      'jpn': 'Japanese',
      'ko': 'Korean',
      'kor': 'Korean',
      'zh': 'Chinese',
      'chi': 'Chinese',
      'zho': 'Chinese',
      'ru': 'Russian',
      'rus': 'Russian',
      'ar': 'Arabic',
      'ara': 'Arabic',
      'pt': 'Portuguese',
      'por': 'Portuguese',
      'tr': 'Turkish',
      'tur': 'Turkish',
      'th': 'Thai',
      'tha': 'Thai',
      'id': 'Indonesian',
      'ind': 'Indonesian',
      'ms': 'Malay',
      'msa': 'Malay',
      'vi': 'Vietnamese',
      'vie': 'Vietnamese',
      'nl': 'Dutch',
      'dut': 'Dutch',
      'nld': 'Dutch',
      'pl': 'Polish',
      'pol': 'Polish',
      'sv': 'Swedish',
      'swe': 'Swedish',
      'no': 'Norwegian',
      'nor': 'Norwegian',
      'da': 'Danish',
      'dan': 'Danish',
      'fi': 'Finnish',
      'fin': 'Finnish',
      'he': 'Hebrew',
      'heb': 'Hebrew',
      'fa': 'Persian',
      'per': 'Persian',
      'fas': 'Persian',
      'uk': 'Ukrainian',
      'ukr': 'Ukrainian',
      'ro': 'Romanian',
      'rum': 'Romanian',
      'ron': 'Romanian',
      'hu': 'Hungarian',
      'hun': 'Hungarian',
      'cs': 'Czech',
      'cze': 'Czech',
      'ces': 'Czech',
      'el': 'Greek',
      'gre': 'Greek',
      'ell': 'Greek',
      'sr': 'Serbian',
      'srp': 'Serbian',
    };
    return names[code] ?? raw.toUpperCase();
  }

  static String _videoCodec(String raw) {
    switch (raw) {
      case 'h264':
      case 'avc':
        return 'H.264';
      case 'hevc':
      case 'h265':
        return 'HEVC';
      case 'av1':
      case 'av01':
        return 'AV1';
      case 'vp9':
        return 'VP9';
      case 'vp8':
        return 'VP8';
      case 'mpeg4':
        return 'MPEG-4';
      case 'mpeg2video':
        return 'MPEG-2';
      case 'prores':
        return 'ProRes';
      case 'vc1':
        return 'VC-1';
      default:
        return raw.isEmpty ? '' : raw.toUpperCase();
    }
  }

  static String _audioCodec(String raw) {
    switch (raw) {
      case 'aac':
        return 'AAC';
      case 'ac3':
        return 'DD';
      case 'eac3':
        return 'DD+';
      case 'truehd':
        return 'TrueHD';
      case 'dts':
        return 'DTS';
      case 'mp3':
        return 'MP3';
      case 'opus':
        return 'Opus';
      case 'flac':
        return 'FLAC';
      case 'vorbis':
        return 'Vorbis';
      case 'alac':
        return 'ALAC';
      default:
        if (raw.startsWith('pcm_')) return 'PCM';
        return raw.isEmpty ? '' : raw.toUpperCase();
    }
  }

  static String _channels(StreamInformation? audio) {
    if (audio == null) return '';
    final layout = (audio.getChannelLayout() ?? '').toLowerCase().trim();
    if (layout.isNotEmpty) {
      if (layout.contains('mono')) return 'Mono';
      if (layout.contains('stereo') || layout == '2.0') return '2.0';
      return layout
          .replaceAll('(side)', '')
          .replaceAll('(back)', '')
          .replaceAll('(front)', '')
          .replaceAll(' ', '');
    }
    final count = _int(audio.getNumberProperty('channels'));
    switch (count) {
      case 1:
        return 'Mono';
      case 2:
        return '2.0';
      case 6:
        return '5.1';
      case 8:
        return '7.1';
      default:
        return count == null ? '' : '$count ch';
    }
  }

  static String _fps(StreamInformation? video) {
    if (video == null) return '';
    final raw = video.getAverageFrameRate() ?? video.getRealFrameRate() ?? '';
    final parts = raw.split('/');
    if (parts.length != 2) return _trimNumber(_double(raw));
    final numerator = _double(parts[0]);
    final denominator = _double(parts[1]);
    if (numerator == null || denominator == null || denominator == 0) {
      return '';
    }
    return _trimNumber(numerator / denominator);
  }

  static String _trimNumber(double? value) {
    if (value == null || value <= 0) return '';
    final fixed = value.toStringAsFixed(3);
    return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static String _bitDepth(Map<dynamic, dynamic> video, String pixFmt) {
    final raw =
        _int(video['bits_per_raw_sample']) ?? _int(video['bits_per_sample']);
    if (raw != null && raw > 0) return '$raw-bit';
    if (pixFmt.contains('10')) return '10-bit';
    if (pixFmt.contains('12')) return '12-bit';
    if (pixFmt.contains('16')) return '16-bit';
    if (pixFmt.isNotEmpty) return '8-bit';
    return '';
  }

  static String _hdr(String transfer, String primaries, String sideData) {
    if (sideData.contains('dovi') ||
        sideData.contains('dolby vision') ||
        sideData.contains('dolby_vision')) {
      return 'Dolby Vision';
    }
    if (sideData.contains('hdr10+') || sideData.contains('hdr10plus')) {
      return 'HDR10+';
    }
    if (transfer == 'smpte2084') return 'HDR10';
    if (transfer == 'arib-std-b67') return 'HLG';
    if (primaries == 'bt2020') return 'HDR';
    if (transfer.isEmpty && primaries.isEmpty) return '';
    return 'SDR';
  }

  static String _quality(int width, int height) {
    final w = width > 0 ? width : height;
    if (w >= 3500) return '2160p';
    if (w >= 2400) return '1440p';
    if (w >= 1700) return '1080p';
    if (w >= 1100) return '720p';
    if (w >= 800) return '576p';
    if (w >= 700) return '480p';
    if (w >= 600) return '360p';
    if (w > 0) return '${w}p';
    return '';
  }

  static String _container(String formatName, String path) {
    if (formatName.contains('matroska')) return 'MKV';
    if (formatName.contains('webm')) return 'WEBM';
    if (formatName.contains('mp4') || formatName.contains('mov')) return 'MP4';
    if (formatName.contains('mpegts') || formatName.contains('m2ts')) {
      return 'TS';
    }
    if (formatName.contains('avi')) return 'AVI';
    if (formatName.contains('flv')) return 'FLV';
    if (formatName.contains('ogg')) return 'OGG';
    if (formatName.contains('3gp')) return '3GP';
    if (formatName.isNotEmpty) {
      return formatName.split(',').first.toUpperCase();
    }
    final dot = path.lastIndexOf('.');
    if (dot > 0 && dot < path.length - 1) {
      return path.substring(dot + 1).toUpperCase();
    }
    return '';
  }

  static String _duration(double? seconds) {
    if (seconds == null || seconds <= 0) return '';
    final total = seconds.round();
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    if (h > 0) return m > 0 ? '${h}h ${m}m' : '${h}h';
    if (m > 0) return '${m}m';
    return '${total}s';
  }

  static String _bitrate(int? bitsPerSecond) {
    if (bitsPerSecond == null || bitsPerSecond <= 0) return '';
    if (bitsPerSecond >= 1000000) {
      return '${(bitsPerSecond / 1000000).toStringAsFixed(1)} Mbps';
    }
    return '${(bitsPerSecond / 1000).round()} kbps';
  }

  static String _bytes(int bytes) {
    if (bytes <= 0) return '';
    const kb = 1024;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  static String _lower(String? value) => (value ?? '').toLowerCase().trim();

  static int? _int(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse('${value ?? ''}');
  }

  static double? _double(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse('${value ?? ''}');
  }

  static int _fileSize(String path) {
    try {
      final file = File(path);
      return file.existsSync() ? file.lengthSync() : 0;
    } catch (_) {
      return 0;
    }
  }

  static void _addUnique(List<String> list, String value) {
    final lower = value.toLowerCase();
    if (list.any((item) => item.toLowerCase() == lower)) return;
    list.add(value);
  }
}

/// Cached FFprobe front-end. A downloaded file is probed once per
/// path/size/mtime, so opening Details and then the player does not run
/// FFprobe twice.
class MediaProbe {
  MediaProbe._();

  static const int _maxEntries = 48;
  static final Map<String, Future<ProbedMedia?>> _cache = {};

  static Future<ProbedMedia?> probe(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return Future<ProbedMedia?>.value(null);
    String key;
    try {
      final file = File(trimmed);
      if (!file.existsSync()) return Future<ProbedMedia?>.value(null);
      final stat = file.statSync();
      key = '$trimmed|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    } catch (_) {
      return Future<ProbedMedia?>.value(null);
    }
    final existing = _cache[key];
    if (existing != null) return existing;
    if (_cache.length >= _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
    final future = _probe(trimmed).then<ProbedMedia?>((value) {
      // A failed read may be transient (file still being finalised);
      // allow a later attempt instead of caching null forever.
      if (value == null) _cache.remove(key);
      return value;
    });
    _cache[key] = future;
    return future;
  }

  static Future<ProbedMedia?> _probe(String path) async {
    try {
      final session = await FFprobeKit.getMediaInformation(path);
      final code = await session.getReturnCode();
      if (!ReturnCode.isSuccess(code)) return null;
      final information = session.getMediaInformation();
      if (information == null) return null;
      return ProbedMedia.fromInformation(path, information);
    } catch (_) {
      return null;
    }
  }
}
