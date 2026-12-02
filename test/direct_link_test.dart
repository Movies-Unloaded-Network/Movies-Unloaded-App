import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/download/viduki_links.dart';

void main() {
  test('captcha-gated link resolves into a 1-click download', () {
    final gated = DirectLink(
      url: 'https://goodstream.cc/download/kxlm2ArUVbzU_SX',
      label: 'Premium HM',
      requiresCaptcha: true,
      verifyUrl: 'https://goodstream.cc/download/kxlm2ArUVbzU_SX',
      headers: const {'Referer': 'https://goodstream.cc/'},
    );

    expect(gated.oneClick, isFalse);
    expect(gated.requiresCaptcha, isTrue);
    expect(gated.fileName, isNull);

    final resolved = gated.resolvedWith(
      'https://sv-26.yourfilecloudkh.shop/dl/key?t=x&e=1&m=y',
      fileName: 'The.Family.Man.S03E01.mp4',
    );

    expect(resolved.url, contains('yourfilecloudkh.shop'));
    expect(resolved.oneClick, isTrue);
    expect(resolved.requiresCaptcha, isFalse);
    expect(resolved.verifyUrl, isNull);
    expect(resolved.label, 'Premium HM');
    expect(resolved.fileName, 'The.Family.Man.S03E01.mp4');
    expect(resolved.headers['Referer'], 'https://goodstream.cc/');
    expect(resolved.alternates, isEmpty);
  });
}
