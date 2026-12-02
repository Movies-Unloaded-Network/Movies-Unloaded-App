import 'dart:io';

/// Startup reachability probe (no plugin dependency).
///
/// Used by the splash to decide where the app should open: browsing
/// needs the network, Downloads does not. Prefers a real TCP connect
/// (works even when DNS is down) and falls back to resolving the
/// metadata host, which is what the app actually needs day to day.
///
/// Never throws; a timeout or any socket error means "offline".
Future<bool> hasInternet({
  Duration timeout = const Duration(milliseconds: 2200),
}) async {
  final clock = Stopwatch()..start();
  if (await _canConnect(timeout)) return true;
  // Second opinion gets whatever budget is left, so a device that
  // black-holes both probes never delays the splash by 2x.
  final left = timeout - clock.elapsed;
  if (left <= Duration.zero) return false;
  return _canResolve(left);
}

/// Swappable entry point: widget tests have no real network, so they
/// pin this to a fixed answer instead of probing.
Future<bool> Function() internetProbe = hasInternet;

Future<bool> _canConnect(Duration timeout) async {
  Socket? socket;
  try {
    socket = await Socket.connect('1.1.1.1', 443, timeout: timeout);
    return true;
  } catch (_) {
    return false;
  } finally {
    socket?.destroy();
  }
}

Future<bool> _canResolve(Duration timeout) async {
  try {
    final addrs = await InternetAddress.lookup('api.themoviedb.org')
        .timeout(timeout);
    return addrs.any((a) => a.rawAddress.isNotEmpty);
  } catch (_) {
    return false;
  }
}
