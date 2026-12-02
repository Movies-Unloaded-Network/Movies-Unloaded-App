import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/download/viduki_links.dart';

void main() {
  group('MediaInfo audio parsing', () {
    test('plain DD 5.1 is distinguishable from DD+ 5.1', () {
      final dd = VidukiLinks.mediaInfo(
        'Captain.America.Civil.War.2016.1080p.BluRay.x264.'
        'Dual.Audio.Hindi-Eng.DD.5.1.ESub.mkv',
      );
      expect(dd.audio, 'DD');
      expect(dd.channels, '5.1');
      expect(dd.audioLine, 'DD · 5.1 · Hindi, English');

      final ddp = VidukiLinks.mediaInfo(
        'Captain.America.Civil.War.2016.1080p.BluRay.x265.'
        'Dual.Audio.Hindi-Eng.DD+ 5.1.ESub.mkv',
      );
      expect(ddp.audio, 'DD+');
      expect(ddp.channels, '5.1');
      expect(ddp.audioLine, 'DD+ · 5.1 · Hindi, English');
    });

    test('bare 5.1 does not pretend to know the codec', () {
      final bare = VidukiLinks.mediaInfo(
        'Movie.2024.1080p.WEB-DL.Hindi-English.5.1.mkv',
      );
      expect(bare.audio, isEmpty);
      expect(bare.channels, '5.1');
      expect(bare.audioLine, '5.1 (codec not listed) · Hindi, English');
    });

    test('DDP, EAC3, AC3 and DTS variants are normalised', () {
      expect(VidukiLinks.mediaInfo('Movie.DDP5.1.mkv').audio, 'DD+');
      expect(VidukiLinks.mediaInfo('Movie.EAC3.5.1.mkv').audio, 'DD+');
      expect(VidukiLinks.mediaInfo('Movie.AC3.5.1.mkv').audio, 'AC-3');
      expect(
        VidukiLinks.mediaInfo('Movie.DTS-HD.MA.7.1.mkv').audio,
        'DTS-HD MA',
      );
      expect(VidukiLinks.mediaInfo('Movie.DTS.X.7.1.mkv').audio, 'DTS:X');
    });
  });

  group('MediaInfo video / detail parsing', () {
    test('parses fps with and without a space, including 1080p60fps', () {
      expect(
        VidukiLinks.mediaInfo('Movie.1080p.23.976fps.mkv').fps,
        '23.976 fps',
      );
      expect(VidukiLinks.mediaInfo('Movie.1080p60fps.mkv').fps, '60 fps');
      expect(VidukiLinks.mediaInfo('Movie.1080p.24FPS.mkv').fps, '24 fps');
    });

    test('detailsRows exposes the full ffprobe-style field set', () {
      final info = VidukiLinks.mediaInfo(
        'Movie.2024.1080p.BluRay.x265.10bit.HDR10.DD+ 5.1.'
        'Hindi.English.ESub.2h 15m.mkv',
        sizeBytes: 8 * 1024 * 1024 * 1024,
      );
      final rows = <String, String>{
        for (final row in info.detailsRows) row.label: row.value,
      };

      expect(rows['Resolution'], '1080p');
      expect(rows['Video codec'], 'HEVC (x265)');
      expect(rows['Frame rate'], 'Not listed');
      expect(rows['Bit depth'], '10-bit');
      expect(rows['HDR'], 'HDR10');
      expect(rows['Audio codec'], 'DD+');
      expect(rows['Channels'], '5.1');
      expect(rows['Audio languages'], 'Hindi, English');
      expect(rows['Subtitles'], 'English');
      expect(rows['Source'], 'BluRay');
      expect(rows['Container'], 'MKV');
      expect(rows['Size'], '8.00 GB');
      expect(rows['Duration'], '2h 15m');
    });
  });
}
