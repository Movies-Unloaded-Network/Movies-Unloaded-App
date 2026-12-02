import 'package:ffmpeg_kit_flutter_new_min/media_information.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/core/media/media_probe.dart';

void main() {
  test('maps real ffprobe streams without using the filename', () {
    final information = MediaInformation({
      'format': {
        'format_name': 'matroska,webm',
        'duration': '7265.12',
        'size': '7764285440',
        'bit_rate': '8550000',
      },
      'streams': [
        {
          'codec_type': 'video',
          'codec_name': 'hevc',
          'profile': 'Main 10',
          'width': 1920,
          'height': 1080,
          'pix_fmt': 'yuv420p10le',
          'color_transfer': 'smpte2084',
          'color_primaries': 'bt2020',
          'avg_frame_rate': '24000/1001',
          'bits_per_raw_sample': '10',
        },
        {
          'codec_type': 'audio',
          'codec_name': 'eac3',
          'channel_layout': '5.1(side)',
          'tags': {'language': 'eng'},
        },
        {
          'codec_type': 'audio',
          'codec_name': 'aac',
          'channel_layout': 'stereo',
          'tags': {'language': 'hin'},
        },
        {
          'codec_type': 'subtitle',
          'tags': {'language': 'eng'},
        },
      ],
    });

    final media = ProbedMedia.fromInformation(
      'C:/downloads/Whatever.Name.2019.mkv',
      information,
    );

    expect(media.quality, '1080p');
    expect(media.resolution, '1920×1080');
    expect(media.videoCodecFull, 'HEVC (Main 10)');
    expect(media.fps, '23.976');
    expect(media.bitDepth, '10-bit');
    expect(media.hdr, 'HDR10');
    expect(media.audioCodec, 'DD+');
    expect(media.channels, '5.1');
    expect(media.audioLanguages, 'English, Hindi');
    expect(media.subtitles, 'English');
    expect(media.container, 'MKV');
    expect(media.duration, '2h 1m');
    expect(media.size, '7.23 GB');
    expect(media.bitrate, '8.6 Mbps');
    expect(media.toMediaInfo().res, '1080p');
  });
}
