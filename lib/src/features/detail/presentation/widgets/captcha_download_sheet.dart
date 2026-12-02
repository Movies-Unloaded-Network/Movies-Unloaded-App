import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../../data/download/viduki_links.dart';

/// Opens [link.verifyUrl] in a visible WebView and returns a downloadable
/// copy once the provider's captcha gate has produced the signed file URL.
///
/// goodstream hides its only real file behind:
///   goodstream page → STREAMSVR → pkayprek article + reCAPTCHA →
///   “Show Download Links” → `<button class="dl_btn" onclick="dl(this,'…')">`
///
/// The reCAPTCHA is interactive by design, so this is the one place where
/// the download flow asks the user to do something. Everything around it
/// is automatic: the countdown button is clicked, the captcha response is
/// watched, the form is submitted, and the final `yourfilecloudkh.shop`
/// URL is captured from the download button.
Future<DirectLink?> verifyCaptchaLink(
  BuildContext context,
  DirectLink link,
) async {
  if (!link.requiresCaptcha) return link;
  final page = link.verifyUrl ?? link.url;
  if (page.isEmpty) return null;
  final result = await showModalBottomSheet<({String url, String? fileName})>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.72),
    builder: (_) => _CaptchaDownloadSheet(
      startUrl: page,
      label: link.label,
    ),
  );
  if (result == null || result.url.isEmpty) return null;
  VidukiLinks.rememberResolved(
    link.verifyUrl ?? link.url,
    result.url,
    fileName: result.fileName,
  );
  return link.resolvedWith(result.url, fileName: result.fileName);
}

const _amber = Color(0xFFFBBF24);
const _sheetBg = Color(0xFF111318);

class _CaptchaDownloadSheet extends StatefulWidget {
  const _CaptchaDownloadSheet({
    required this.startUrl,
    required this.label,
  });

  final String startUrl;
  final String label;

  @override
  State<_CaptchaDownloadSheet> createState() => _CaptchaDownloadSheetState();
}

class _CaptchaDownloadSheetState extends State<_CaptchaDownloadSheet> {
  WebViewController? _controller;
  Timer? _poll;
  String _status = 'Opening the download page…';
  String? _fileName;
  DateTime? _lastStreamClick;
  bool _submitted = false;
  bool _busy = false;
  bool _done = false;
  bool _scrolled = false;
  int _ticks = 0;

  static const _allowHosts = <String>[
    'goodstream.cc',
    'pkayprek.com',
    'google.com',
    'gstatic.com',
    'recaptcha.net',
    'challenges.cloudflare.com',
    'cloudflare.com',
    'yourfilecloudkh.shop',
    'jsdelivr.net',
    'googleapis.com',
    'bootstrapcdn.com',
  ];

  static const _blockHosts = <String>[
    'adsterra',
    'xm.com',
    'syriacgrumose',
    'al5sm',
    'dcengg',
    'doubleclick',
    'googlesyndication',
    'googleadservices',
    'adnxs',
    'taboola',
    'outbrain',
    'popads',
    'propellerads',
    'onclickads',
    'exoclick',
    'juicyads',
    'trafficjunky',
  ];

  static bool _urlAllowed(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return true; // about:blank, data:, blob:
    if (_blockHosts.any(host.contains)) return false;
    if (_allowHosts.any((h) => host == h || host.endsWith('.$h'))) {
      return true;
    }
    return false;
  }

  static bool _isFileUrl(String url) {
    final u = Uri.tryParse(url);
    if (u == null) return false;
    final host = u.host.toLowerCase();
    if (host.contains('yourfilecloudkh')) return true;
    final path = u.path.toLowerCase();
    if (u.queryParameters.containsKey('m') && path.contains('/dl/')) {
      return true;
    }
    return path.endsWith('.mp4') ||
        path.endsWith('.mkv') ||
        path.endsWith('.webm') ||
        path.endsWith('.mov') ||
        path.endsWith('.avi');
  }

  static String _cleanFileName(String raw) {
    var t = raw.trim();
    if (t.toLowerCase().startsWith('download ')) {
      t = t.substring('download '.length).trim();
    }
    return t;
  }

  static Map<String, dynamic>? _mapResult(Object? raw) {
    dynamic decoded;
    try {
      decoded = jsonDecode(raw.toString());
      if (decoded is String) {
        try {
          decoded = jsonDecode(decoded);
        } catch (_) {
          return null;
        }
      }
    } catch (_) {
      return null;
    }
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    return null;
  }

  @override
  void initState() {
    super.initState();
    try {
      final c = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0xFFFFFFFF))
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              if (!request.isMainFrame) return NavigationDecision.navigate;
              if (!_urlAllowed(request.url)) {
                debugPrint(
                  '[dl] captcha blocked host=${Uri.tryParse(request.url)?.host}',
                );
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            },
            onUrlChange: (change) {
              final url = change.url;
              if (url == null || url.isEmpty) return;
              if (_isFileUrl(url)) _finish(url);
            },
            onPageStarted: (url) {
              _submitted = false;
              _lastStreamClick = null;
              _scrolled = false;
              if (_isFileUrl(url)) {
                _finish(url);
                return;
              }
              if (!mounted) return;
              setState(() {
                _status = _statusForUrl(url);
              });
            },
            onPageFinished: (url) {
              if (!mounted || _done) return;
              setState(() {
                _status = _statusForUrl(url);
              });
              unawaited(_scrollToCaptcha());
              unawaited(_cleanAds());
            },
            onWebResourceError: (error) {
              if (!(error.isForMainFrame ?? true) || !mounted || _done) return;
              setState(() {
                _status = 'Could not load the page. Check your connection.';
              });
            },
          ),
        );
      _controller = c;
      unawaited(c.loadRequest(Uri.parse(widget.startUrl)));
      _poll = Timer.periodic(
        const Duration(milliseconds: 1200),
        (_) => unawaited(_tick()),
      );
    } catch (e) {
      _status = 'This device cannot open the verification page.';
    }
  }

  String _statusForUrl(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.contains('goodstream')) {
      return 'Waiting for the STREAMSVR button…';
    }
    if (host.contains('pkayprek')) {
      return 'Solve the captcha to continue.';
    }
    if (host.contains('yourfilecloudkh')) {
      return 'Link found. Starting download…';
    }
    return 'Loading…';
  }

  Future<void> _scrollToCaptcha() async {
    final c = _controller;
    if (c == null || _scrolled || _done) return;
    _scrolled = true;
    try {
      await c.runJavaScriptReturningResult(r'''
(function(){
  try {
    setTimeout(function(){
      var el = document.querySelector('.g-recaptcha') ||
               document.getElementById('getlink') ||
               document.querySelector('.dl_btn');
      if (el && el.scrollIntoView) {
        el.scrollIntoView({block:'center', behavior:'smooth'});
      }
    }, 700);
  } catch(e) {}
})();
''');
    } catch (_) {}
  }

  Future<void> _cleanAds() async {
    final c = _controller;
    if (c == null || _done) return;
    try {
      await c.runJavaScriptReturningResult(_cleanAdsJs);
    } catch (_) {}
  }

  void _restart() {
    final c = _controller;
    if (c == null || _done) return;
    _submitted = false;
    _lastStreamClick = null;
    _scrolled = false;
    _setStatus('Reloading the download page…');
    unawaited(c.loadRequest(Uri.parse(widget.startUrl)));
  }

  Future<void> _tick() async {
    if (_done || _busy || !mounted) return;
    final c = _controller;
    if (c == null) return;
    _busy = true;
    try {
      _ticks++;
      if (_ticks % 5 == 0) await _cleanAds();
      final raw = await c.runJavaScriptReturningResult(_probeJs);
      final data = _mapResult(raw);
      if (data == null) return;
      if (!mounted || _done) return;

      final dl = data['dl']?.toString() ?? '';
      if (dl.startsWith('http')) {
        _finish(dl);
        return;
      }

      final pageUrl = data['url']?.toString() ?? '';
      if (_isFileUrl(pageUrl)) {
        _finish(pageUrl);
        return;
      }

      final title = data['title']?.toString() ?? '';
      if (title.toLowerCase().contains('just a moment')) {
        _setStatus('Checking your browser…');
        return;
      }
      if (_fileName == null && title.isNotEmpty) {
        final host = Uri.tryParse(pageUrl)?.host.toLowerCase() ?? '';
        if (host.contains('goodstream')) {
          final name = _cleanFileName(title);
          if (name.isNotEmpty && name.toLowerCase() != 'download') {
            _fileName = name;
          }
        }
      }

      final hasForm = data['form'] == true;
      final token = data['token']?.toString() ?? '';
      final disabled = data['disabled'] == true;
      if (hasForm) {
        if (token.isEmpty) {
          _setStatus('Solve the captcha to continue.');
        } else if (disabled) {
          _setStatus('Waiting for the button…');
        } else if (!_submitted) {
          _submitted = true;
          _setStatus('Opening download links…');
          try {
            await c.runJavaScriptReturningResult(_clickGetlinkJs);
          } catch (_) {}
        }
        return;
      }

      final streamVisible = data['streamVisible'] == true;
      if (streamVisible) {
        final now = DateTime.now();
        if (_lastStreamClick == null ||
            now.difference(_lastStreamClick!).inSeconds > 4) {
          _lastStreamClick = now;
          _setStatus('Opening the verification page…');
          try {
            await c.runJavaScriptReturningResult(_clickStreamJs);
          } catch (_) {}
        }
      } else if (!hasForm) {
        final host = Uri.tryParse(pageUrl)?.host.toLowerCase() ?? '';
        _setStatus(
          host.contains('pkayprek')
              ? 'If the captcha disappeared, tap reload to try again.'
              : _statusForUrl(pageUrl),
        );
      }
    } catch (_) {
      // Fail-soft: keep polling while the user is on the page.
    } finally {
      _busy = false;
    }
  }

  void _setStatus(String text) {
    if (!mounted || _done || _status == text) return;
    setState(() => _status = text);
  }

  void _finish(String url) {
    if (_done || !mounted) return;
    _done = true;
    _poll?.cancel();
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop((url: url, fileName: _fileName));
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * 0.92;
    final c = _controller;
    return Container(
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: const BoxDecoration(
        color: _sheetBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(top: BorderSide(color: Color(0x1FFFFFFF))),
      ),
      child: Column(
        children: [
          const SizedBox(height: 8),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 8, 10),
            child: Row(
              children: [
                const Icon(Icons.verified_user_rounded,
                    color: _amber, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.label,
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
                        _status,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _restart,
                  icon: const Icon(Icons.refresh_rounded,
                      color: Colors.white60, size: 20),
                  tooltip: 'Reload',
                ),
                IconButton(
                  onPressed: () {
                    if (!_done) Navigator.of(context).pop();
                  },
                  icon: const Icon(Icons.close_rounded,
                      color: Colors.white70, size: 21),
                  tooltip: 'Cancel',
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Color(0x14FFFFFF)),
          Expanded(
            child: c == null
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Verification page is unavailable on this device.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white54),
                      ),
                    ),
                  )
                : WebViewWidget(controller: c),
          ),
          Container(
            width: double.infinity,
            padding: EdgeInsets.fromLTRB(
                16, 9, 16, 9 + MediaQuery.viewPaddingOf(context).bottom),
            color: Colors.black.withValues(alpha: 0.22),
            child: const Text(
              'Complete the captcha once. The download link opens automatically.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white38,
                fontSize: 10.5,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const String _cleanAdsJs = r'''
(function(){
  try {
    var bad = /adsterra|syriacgrumose|al5sm|dcengg|doubleclick|googleads|googlesyndication|amazon-adsystem|popads|propeller|exoclick|juicyads|trafficjunky|taboola|outbrain/i;
    var frames = document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      var s = (frames[i].src || '').toLowerCase();
      if (bad.test(s)) frames[i].remove();
    }
    var junk = document.querySelectorAll('ins.adsbygoogle, .adsbygoogle, [id^="ad-"], [class*="ad-slot"]');
    for (var j = 0; j < junk.length; j++) junk[j].remove();
  } catch (e) {}
})();
''';

const String _probeJs = r'''
(function(){
  try {
    var out = {url: location.href, title: document.title || ''};
    var dl = document.querySelector('.dl_btn');
    if (dl) {
      var oc = dl.getAttribute('onclick') || '';
      var m = oc.match(/https?:\/\/[^'"`\s)]+/);
      if (m) out.dl = m[0].replace(/&amp;/g, '&');
      if (!out.dl) {
        var du = dl.getAttribute('data-url') || dl.getAttribute('data-href');
        if (du) out.dl = du;
      }
    }
    if (!out.dl) {
      var links = document.querySelectorAll('a[href]');
      for (var i = 0; i < links.length; i++) {
        var h = links[i].href || '';
        if (h.indexOf('yourfilecloudkh') >= 0 ||
            (h.indexOf('/dl/') >= 0 && h.indexOf('m=') >= 0)) {
          out.dl = h;
          break;
        }
      }
    }
    var g = document.getElementById('getlink');
    if (g) {
      out.form = true;
      out.disabled = !!g.disabled;
      try {
        out.token = (window.grecaptcha && grecaptcha.getResponse()) || '';
      } catch (e) { out.token = ''; }
    }
    var els = document.querySelectorAll('a[href*="/key/"], a, button');
    for (var j = 0; j < els.length; j++) {
      var el = els[j];
      var t = (el.textContent || '').toLowerCase();
      var h = (el.getAttribute && (el.getAttribute('href') || '')) || '';
      if (t.indexOf('streamsvr') >= 0 || h.indexOf('/key/') >= 0) {
        out.stream = true;
        out.streamHref = el.href || h;
        out.streamVisible = !!(el.offsetWidth || el.offsetHeight ||
                               el.getClientRects().length);
        break;
      }
    }
    return JSON.stringify(out);
  } catch (e) {
    return JSON.stringify({err: String(e)});
  }
})();
''';

const String _clickStreamJs = r'''
(function(){
  try {
    var els = document.querySelectorAll('a, button');
    for (var i = 0; i < els.length; i++) {
      var el = els[i];
      var t = (el.textContent || '').toLowerCase();
      var h = (el.getAttribute && (el.getAttribute('href') || '')).toLowerCase();
      var visible = !!(el.offsetWidth || el.offsetHeight ||
                       el.getClientRects().length);
      if (visible && (t.indexOf('streamsvr') >= 0 || h.indexOf('/key/') >= 0)) {
        el.click();
        return '1';
      }
    }
    return '0';
  } catch (e) { return 'err'; }
})();
''';

const String _clickGetlinkJs = r'''
(function(){
  try {
    var b = document.getElementById('getlink');
    if (!b) return 'no';
    if (b.disabled) return 'disabled';
    b.click();
    return '1';
  } catch (e) { return 'err'; }
})();
''';
