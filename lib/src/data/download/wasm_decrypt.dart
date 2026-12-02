import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Hidden-WebView WASM decryptor (device-proven, 19 sources).
///
/// Pure-Dart AES-128-GCM throws SecretBoxAuthenticationError on real
/// payloads; the WASM module decrypts fine. This host keeps a transparent
/// offstage WebView alive, instantiates the makima WASM once, and exposes
/// [decrypt] for the download flow. Logs '[wasm]' steps + sizes only.
class WasmDecryptor {
  WasmDecryptor._();

  static final WasmDecryptor instance = WasmDecryptor._();

  static const String _manifestUrl =
      'https://www.1tube.org/makimaDL-manifest.json';
  static const String _wasmCacheName = 'makima.wasm';
  static const String _exportsCacheName = 'makima_exports.json';

  WebViewController? _controller;
  Completer<void>? _pageReady;
  bool _ready = false;
  Future<void>? _readyFuture;
  String _decName = 'decryptDownload';

  /// Offstage host. Mount once in [main.dart] inside an Offstage Stack entry.
  Widget buildHidden() {
    if (_controller != null) {
      return WebViewWidget(controller: _controller!);
    }
    _pageReady = Completer<void>();
    final WebViewController controller;
    try {
      controller = WebViewController();
    } catch (_) {
      // No WebView platform available (unit tests) — decryptor stays
      // dormant; callers get a clear error from ensureReady.
      return const SizedBox.shrink();
    }
    _controller = controller;
    controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    try {
      controller.setBackgroundColor(const Color(0x00000000));
    } catch (_) {
      // Older webview builds may not support background override.
    }
    controller.setNavigationDelegate(
      NavigationDelegate(
        onPageFinished: (_) {
          try {
            if (_pageReady != null && !_pageReady!.isCompleted) {
              _pageReady!.complete();
            }
          } catch (_) {}
        },
        onNavigationRequest: (req) {
          // Prevent any navigation; blank host only.
          if ((req.url == 'about:blank' || req.url == 'about:blank/')) {
            return NavigationDecision.navigate;
          }
          return NavigationDecision.prevent;
        },
      ),
    );
    try {
      controller.loadRequest(Uri.parse('about:blank'));
    } catch (_) {}
    return WebViewWidget(controller: controller);
  }

  Future<void> ensureReady({bool force = false}) {
    if (_ready && !force) return Future.value();
    if (_readyFuture != null && !force) return _readyFuture!;
    _readyFuture = _init(force: force);
    return _readyFuture!;
  }

  Future<void> _init({bool force = false}) async {
    final controller = _controller;
    if (controller == null) {
      _readyFuture = null;
      throw StateError('WasmDecryptor webview not mounted.');
    }
    if (force) _ready = false;

    // 20s gate on blank page.
    try {
      debugPrint('[wasm] waiting page');
      final gate = _pageReady;
      if (gate != null && !gate.isCompleted) {
        await gate.future.timeout(const Duration(seconds: 20));
      }
      debugPrint('[wasm] page ready');
    } catch (e) {
      debugPrint('[wasm] page gate timeout');
      _readyFuture = null;
      throw StateError('WASM page not ready: $e');
    }

    // Manifest: Dio GET, fallback to JS fetch.
    Map<String, dynamic> manifest = {};
    try {
      manifest = await _loadManifest(controller);
      debugPrint('[wasm] manifest ok keys=${manifest.keys.length}');
    } catch (e) {
      debugPrint('[wasm] manifest fail');
      _readyFuture = null;
      throw StateError('WASM manifest failed: $e');
    }

    final wasmUrl = _wasmUrlFrom(manifest);
    final exports = _exportsFrom(manifest);
    _decName = _decNameFrom(exports);
    debugPrint(
        '[wasm] exports n=${exports.length} dec=$_decName wasmLen=${wasmUrl.length}');

    // WASM bytes: Dio bytes, fallback JS fetch arrayBuffer->btoa, fallback disk.
    Uint8List? wasmBytes;
    String? wasmB64;
    try {
      wasmBytes = await _loadWasmBytes(controller, wasmUrl);
      wasmB64 = base64Encode(wasmBytes);
      debugPrint('[wasm] wasm bytes=${wasmBytes.length}');
      await _writeCache(wasmBytes, exports);
    } catch (e) {
      debugPrint('[wasm] wasm net fail, trying cache');
      try {
        final cached = await _readCache();
        wasmBytes = cached.bytes;
        if (wasmBytes != null && wasmBytes.isNotEmpty) {
          wasmB64 = base64Encode(wasmBytes);
          if (cached.exports.isNotEmpty) {
            _decName = _decNameFrom(cached.exports);
          }
          debugPrint('[wasm] wasm cache bytes=${wasmBytes.length}');
        }
      } catch (_) {}
      if (wasmBytes == null || wasmBytes.isEmpty) {
        _readyFuture = null;
        throw StateError('WASM bytes failed: $e');
      }
    }

    // Instantiate with {env:{abort}} + export map; 10s poll __wasmReady.
    try {
      await _instantiate(controller, wasmB64!, exports);
      await _pollReady(controller);
      debugPrint('[wasm] ready dec=$_decName');
      _ready = true;
    } catch (e) {
      debugPrint('[wasm] instantiate fail');
      _readyFuture = null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> decrypt({
    required Map<String, dynamic> enc,
    required String token,
  }) async {
    final controller = _controller;
    if (controller == null) {
      throw StateError('WasmDecryptor webview not mounted.');
    }
    try {
      final out = await _decryptInner(controller, enc, token)
          .timeout(const Duration(seconds: 30));
      return out;
    } catch (e) {
      if (e is TimeoutException) {
        throw StateError('WASM decrypt timeout.');
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _decryptInner(
    WebViewController controller,
    Map<String, dynamic> enc,
    String token,
  ) async {
    await ensureReady();
    final ctLen = (enc['ct'] ?? enc['data'])?.toString().length ?? 0;
    debugPrint('[wasm] decrypt ctLen=$ctLen tokenLen=${token.length}');
    final encJson = jsonEncode(enc);
    final tokJson = jsonEncode(token);
    final js = '__dec($encJson, $tokJson)';
    Object raw;
    try {
      raw = await controller.runJavaScriptReturningResult(js);
    } catch (e) {
      debugPrint('[wasm] decrypt js fail');
      throw StateError('WASM decrypt failed: $e');
    }
    var text = raw.toString().trim();
    debugPrint('[wasm] decrypt rawLen=${text.length}');
    // WebView wraps string results in JSON quoting; unwrap once.
    try {
      final outer = jsonDecode(text);
      if (outer is String) text = outer;
    } catch (_) {
      // Not wrapped; keep raw.
    }
    text = text.trim();
    // __dec sometimes returns a quoted JSON string; unwrap quotes.
    if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
      try {
        final inner = jsonDecode(text);
        if (inner is String) text = inner;
      } catch (_) {}
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (e) {
      debugPrint('[wasm] decrypt json fail len=${text.length}');
      throw StateError('WASM decrypt bad json.');
    }
    final Map<String, dynamic> map;
    if (decoded is Map<String, dynamic>) {
      map = decoded;
    } else if (decoded is Map) {
      map = Map<String, dynamic>.from(decoded);
    } else {
      throw StateError('WASM returned no sources.');
    }
    if (map['sources'] is! List) {
      throw StateError('WASM returned no sources.');
    }
    debugPrint('[wasm] decrypt ok sources=${(map['sources'] as List).length}');
    return map;
  }

  Future<Map<String, dynamic>> _loadManifest(
      WebViewController controller) async {
    // Primary: Dio GET.
    try {
      final dio = Dio();
      final res = await dio
          .get(
            _manifestUrl,
            options: Options(
              responseType: ResponseType.json,
              sendTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 15),
            ),
          )
          .timeout(const Duration(seconds: 20));
      final data = res.data;
      if (data is Map<String, dynamic>) return data;
      if (data is Map) return Map<String, dynamic>.from(data);
      if (data is String && data.isNotEmpty) {
        final d = jsonDecode(data);
        if (d is Map) return Map<String, dynamic>.from(d);
      }
    } catch (_) {
      // Fall through to JS fetch.
    }
    // Fallback: JS fetch text.
    final txt = await _fetchTextViaJs(controller, _manifestUrl);
    if (txt == null || txt.isEmpty) throw StateError('empty manifest');
    var t = txt.trim();
    try {
      final outer = jsonDecode(t);
      if (outer is String) t = outer;
    } catch (_) {}
    final d = jsonDecode(t);
    if (d is Map) return Map<String, dynamic>.from(d);
    throw StateError('bad manifest');
  }

  static const String _oneOrigin = 'https://www.1tube.org';

  String _wasmUrlFrom(Map<String, dynamic> m) {
    String found = '';
    for (final k in ['wasm', 'wasmUrl', 'wasm_url', 'url', 'bin']) {
      final v = m[k]?.toString() ?? '';
      if (v.isNotEmpty) {
        if (v.startsWith('http') || v.endsWith('.wasm')) {
          found = v;
          break;
        }
      }
    }
    // Nested shapes: {files:{wasm:...}} / {assets:{...}}.
    for (final v in m.values) {
      if (v is Map) {
        try {
          final nested = Map<String, dynamic>.from(v);
          final r = _wasmUrlFrom(nested);
          if (r.isNotEmpty) {
            found = r;
            break;
          }
        } catch (_) {}
      }
    }
    if (found.isEmpty) return '';
    // Absolutize: manifest carries a root-relative path.
    if (found.startsWith('//')) return 'https:$found';
    if (found.startsWith('/')) return '$_oneOrigin$found';
    if (!found.startsWith('http')) return '$_oneOrigin/$found';
    return found;
  }

  Map<String, dynamic> _exportsFrom(Map<String, dynamic> m) {
    for (final k in ['exports', 'map', 'exportMap', 'names']) {
      final v = m[k];
      if (v is Map) return Map<String, dynamic>.from(v);
    }
    return {};
  }

  String _decNameFrom(Map<String, dynamic> exports) {
    for (final k in ['decryptDownload', 'decrypt', 'dec']) {
      final v = exports[k]?.toString() ?? '';
      if (v.isNotEmpty) return v;
    }
    return 'decryptDownload';
  }

  Future<Uint8List> _loadWasmBytes(
      WebViewController controller, String wasmUrl) async {
    StateError? lastErr;
    if (wasmUrl.isNotEmpty) {
      // Primary: Dio bytes.
      try {
        final dio = Dio();
        final res = await dio
            .get<List<int>>(
              wasmUrl,
              options: Options(
                responseType: ResponseType.bytes,
                sendTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(seconds: 20),
              ),
            )
            .timeout(const Duration(seconds: 30));
        final data = res.data;
        if (data != null && data.isNotEmpty) {
          return Uint8List.fromList(data);
        }
        lastErr = StateError('empty wasm bytes');
      } catch (e) {
        lastErr = StateError('dio wasm: $e');
      }
      // Fallback: JS fetch arrayBuffer -> btoa.
      try {
        final b64 = await _fetchBytesB64ViaJs(controller, wasmUrl);
        if (b64 != null && b64.isNotEmpty) {
          return base64Decode(b64.replaceAll(RegExp(r'\s+'), ''));
        }
      } catch (e) {
        lastErr = StateError('js wasm: $e');
      }
    }
    // Last resort before cache: manifest-embedded base64.
    throw lastErr ?? StateError('no wasm url');
  }

  Future<String?> _fetchTextViaJs(
      WebViewController controller, String url) async {
    try {
      final u = jsonEncode(url);
      final js =
          'fetch($u).then(function(r){return r.text();}).then(function(t){return t;}).catch(function(e){return "__ERR__"+e;})';
      final raw =
          await controller.runJavaScriptReturningResult(js).timeout(
                const Duration(seconds: 20),
              );
      var s = raw.toString().trim();
      try {
        final outer = jsonDecode(s);
        if (outer is String) s = outer;
      } catch (_) {}
      if (s.startsWith('__ERR__')) return null;
      return s;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchBytesB64ViaJs(
      WebViewController controller, String url) async {
    try {
      final u = jsonEncode(url);
      const conv =
          '(function(b){var s="";var ch=0x8000;for(var i=0;i<b.length;i+=ch){s+=String.fromCharCode.apply(null,b.subarray(i,i+ch));}return btoa(s);})';
      final js =
          'fetch($u).then(function(r){return r.arrayBuffer();}).then(function(ab){return $conv(new Uint8Array(ab));}).catch(function(e){return "__ERR__";})';
      final raw =
          await controller.runJavaScriptReturningResult(js).timeout(
                const Duration(seconds: 30),
              );
      var s = raw.toString().trim();
      try {
        final outer = jsonDecode(s);
        if (outer is String) s = outer;
      } catch (_) {}
      if (s.isEmpty || s == '__ERR__' || s == '"__ERR__"') return null;
      if (s.startsWith('"') && s.endsWith('"')) {
        try {
          final inner = jsonDecode(s);
          if (inner is String) s = inner;
        } catch (_) {}
      }
      return s;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCache(Uint8List bytes, Map<String, dynamic> exports) async {
    try {
      final dir = await getTemporaryDirectory();
      await File('${dir.path}/$_wasmCacheName').writeAsBytes(bytes,
          flush: true);
      await File('${dir.path}/$_exportsCacheName')
          .writeAsString(jsonEncode(exports), flush: true);
      debugPrint('[wasm] cache write bytes=${bytes.length}');
    } catch (_) {}
  }

  Future<({Uint8List? bytes, Map<String, dynamic> exports})>
      _readCache() async {
    try {
      final dir = await getTemporaryDirectory();
      final wf = File('${dir.path}/$_wasmCacheName');
      final ef = File('${dir.path}/$_exportsCacheName');
      Uint8List? bytes;
      Map<String, dynamic> exports = {};
      if (await wf.exists()) {
        bytes = await wf.readAsBytes();
      }
      if (await ef.exists()) {
        final t = await ef.readAsString();
        final d = jsonDecode(t);
        if (d is Map) exports = Map<String, dynamic>.from(d);
      }
      return (bytes: bytes, exports: exports);
    } catch (_) {
      return (bytes: null, exports: <String, dynamic>{});
    }
  }

  Future<void> _instantiate(WebViewController controller, String wasmB64,
      Map<String, dynamic> exports) async {
    final mapJson = jsonEncode(exports.isEmpty
        ? {'decryptDownload': _decName}
        : exports);
    // Chunked base64 upload to avoid JS string limits.
    await controller.runJavaScript('window.__b64="";'
        'window.__ex=null;window.__wasmReady=false;window.__wasmError=null;');
    const chunk = 100000;
    for (var i = 0; i < wasmB64.length; i += chunk) {
      final end = (i + chunk < wasmB64.length) ? i + chunk : wasmB64.length;
      final part = wasmB64.substring(i, end);
      final partJson = jsonEncode(part);
      await controller
          .runJavaScript('window.__b64+=($partJson);');
    }
    debugPrint('[wasm] wasm b64Len=${wasmB64.length}');
    final mapEsc = jsonEncode(mapJson);
    // Boot: base64 -> bytes -> instantiate({env:{abort}}) + export map.
    // Defines hexToBytes, put/alloc helpers and preloaded __dec which
    // normalizes enc keys iv/ct(+data)/tag(+mac/authTag).
    final boot = '''
(function(){
  try {
    var b64 = window.__b64 || "";
    var bin = atob(b64);
    var bytes = new Uint8Array(bin.length);
    for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    var map = JSON.parse($mapEsc);
    var decName = map.decryptDownload || map.decrypt || map.dec || "decryptDownload";
    var allocName = map.alloc || map.malloc || "alloc";
    var putName = map.put || map.write || null;
    var resetName = map.reset || map.clear || null;
    var memName = map.memory || "memory";
    function hexToBytes(h) {
      h = (h || "").replace(/\\s+/g, "");
      var n = h.length >> 1;
      var u = new Uint8Array(n);
      for (var k = 0; k < n; k++) u[k] = parseInt(h.substr(k*2, 2), 16);
      return u;
    }
    WebAssembly.instantiate(bytes, {env:{abort:function(){}}}).then(function(r){
      try {
        var ex = r.instance.exports;
        window.__ex = ex;
        window.__map = map;
        window.__decName = decName;
        function __alloc(n){ return ex[allocName](n); }
        function __put(u8){
          var p = ex[allocName](u8.length);
          try {
            if (putName && ex[putName]) { ex[putName](u8, p); return p; }
          } catch(e) {}
          var mem = ex[memName] || ex.memory;
          new Uint8Array(mem.buffer).set(u8, p);
          return p;
        }
        window.__dec = function(enc, token){
          enc = enc || {};
          var ivH = enc.iv || enc.nonce || "";
          var ctH = enc.ct || enc.data || "";
          var tagH = enc.tag || enc.mac || enc.authTag || "";
          var tok = hexToBytes(token);
          var iv = hexToBytes(ivH);
          var ct = hexToBytes(ctH);
          var tag = hexToBytes(tagH);
          var tokP = __put(tok);
          var ivP = __put(iv);
          var ctP = __put(ct);
          var tagP = __put(tag);
          var outP = ex[allocName](ct.length);
          var fn = ex[decName];
          // CRITICAL ARG ORDER (token,iv,ct,tag,out)
          var n = fn(tokP, tok.length, ivP, iv.length, ctP, ct.length, tagP, tag.length, outP);
          if (n < 0) throw new Error("ERR:" + n);
          var mem = ex[memName] || ex.memory;
          var slice = new Uint8Array(mem.buffer).slice(outP, outP + n);
          var text = new TextDecoder().decode(slice);
          try { if (resetName && ex[resetName]) ex[resetName](); } catch(e) {}
          return text;
        };
        window.__wasmReady = true;
      } catch(e) { window.__wasmError = String(e); }
    }).catch(function(e){ window.__wasmError = String(e); });
  } catch(e) { window.__wasmError = String(e); }
})();
''';
    await controller.runJavaScript(boot);
    debugPrint('[wasm] instantiate kicked');
  }

  Future<void> _pollReady(WebViewController controller) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      try {
        final raw = await controller
            .runJavaScriptReturningResult(
                '((window.__wasmReady===true)?"1":((window.__wasmError||"")+""))')
            .timeout(const Duration(seconds: 5));
        var s = raw.toString().trim();
        try {
          final outer = jsonDecode(s);
          if (outer is String) s = outer;
        } catch (_) {}
        if (s == '1' || s == '"1"') return;
        if (s.isNotEmpty && s != '""' && s != 'null') {
          throw StateError('WASM error: $s');
        }
      } catch (e) {
        if (e is StateError && e.message.startsWith('WASM error')) rethrow;
        // Transient poll failure; keep polling.
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    // Final error capture.
    try {
      final raw = await controller.runJavaScriptReturningResult(
          '(window.__wasmError||"")');
      var s = raw.toString();
      try {
        final outer = jsonDecode(s);
        if (outer is String) s = outer;
      } catch (_) {}
      if (s.trim().isNotEmpty &&
          s.trim() != '""' &&
          s.trim() != 'null') {
        throw StateError('WASM timeout: $s');
      }
    } catch (_) {}
    throw StateError('WASM timeout.');
  }
}
