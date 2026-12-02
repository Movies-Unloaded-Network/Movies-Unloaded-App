import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/download/viduki_links.dart';

// Slice of an unlocked links.kmhd.me /file/<id> page (SvelteKit data).
const _unlockedPage = '''
<script>
  const data = [{"type":"data","data":{file:{id:"Capt_def851b4",name:"Captain America Civil War 2016 480p BluRay HIN-ENG x264 ESub-KatmovieHD mkv",upload_links:{clicknupload_res:"None",ffast_res:"fok01osbfa7v",fichier_res:"?hh3uj118gqkao8i1j8le",gdflix_res:"sUukC0JShK4KMFE",hubdrive_res:"njqirdtpiiitzrn",katdrive_res:"1786900422",sendcm_res:"xmgb2qm9a4kk",streamtape_res:"None",streamwish_res:"None"},size:664129535,page_content:"",has_error:false},links:{gdflix_res:{mx:40000000000,link:"https://gd.kmhd.me/file/",img:"https://catimages.org/gdflix.png"},hubdrive_res:{mx:40000000000,link:"https://hubcloud.ist/drive/",img:"https://catimages.org/hubcloud.png"},katdrive_res:{mx:40000000000,link:"https://katdrive.click/file/",img:"https://catimages.org/katdrive.png"},sendcm_res:{mx:15000000000,link:"https://send.cm/",img:"https://catimages.org/sendcm.png"},ffast_res:{mx:2000000000,link:"https://fuckingfast.net/",img:"https://catimages.org/ffast.png"},fichier_res:{mx:5000000000,link:"https://1fichier.com/",img:"https://catimages.org/fichier.png"},streamtape_res:{link:"https://streamtape.com/e/"},streamwish_res:{link:"https://hglink.to/e/"}},ads:{header:""}}}];
</script>
''';

/// The same page before the unlock POST (`upload_links` is absent).
const _lockedPage = '''
<div class="bg-gray-800"><p>Click the button below to unlock links</p>
<form method="POST" action="?/unlock&amp;redirect=L2ZpbGUvQ2FwdF9kZWY4NTFiNA==">
<button type="submit">Click to Unlock Links</button></form></div>
''';

void main() {
  test('kmhdMirrorLinks prefers hubcloud and composes every mirror', () {
    final links = kmhdMirrorLinks(_unlockedPage);
    expect(links.first, 'https://hubcloud.ist/drive/njqirdtpiiitzrn');
    expect(links, contains('https://gd.kmhd.me/file/sUukC0JShK4KMFE'));
    expect(links, contains('https://katdrive.click/file/1786900422'));
    expect(links, contains('https://send.cm/xmgb2qm9a4kk'));
    expect(links, contains('https://fuckingfast.net/fok01osbfa7v'));
    expect(links, contains('https://1fichier.com/?hh3uj118gqkao8i1j8le'));
    // "None" ids must be skipped instead of becoming bogus URLs.
    expect(links.any((l) => l.contains('None')), isFalse);
    expect(links.any((l) => l.contains('streamtape')), isFalse);
  });

  test('kmhdMirrorLinks returns empty while the page is locked', () {
    expect(kmhdMirrorLinks(_lockedPage), isEmpty);
  });

  test('kmhdMirrorLinks falls back to gdflix when hubcloud is missing', () {
    final links = kmhdMirrorLinks('''
upload_links:{hubdrive_res:"None",gdflix_res:"sUukC0JShK4KMFE",katdrive_res:"1786900422"},
links:{gdflix_res:{mx:1,link:"https://gd.kmhd.me/file/"},katdrive_res:{mx:1,link:"https://katdrive.click/file/"}},ads:{}
''');
    expect(links.first, 'https://gd.kmhd.me/file/sUukC0JShK4KMFE');
    expect(links[1], 'https://katdrive.click/file/1786900422');
  });
}
