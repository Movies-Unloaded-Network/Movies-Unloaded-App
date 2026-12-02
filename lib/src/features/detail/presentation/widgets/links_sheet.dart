import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/haptics/app_haptics.dart';
import '../../../../core/theme/glass.dart';
import '../../../../data/download/viduki_links.dart';

/// Premium links popup — rounded bottom sheet with a pinned header,
/// live resolution status strip, compact download cards, an issues
/// section and a pinned footer.
///
/// Only downloadable links are shown: unresolved/failed sources and
/// captcha-gated goodstream pages are hidden. Tapping a card starts the
/// download and closes the sheet; each card also has a Details action
/// for the parsed release metadata. Error rows keep the COPY DEBUG
/// action.
///
/// Perf note: every stream event rebuilds this sheet, and resolving
/// fires up to two events per link (LinkFound + one progress status
/// each), so card content is parsed exactly once when the link arrives
/// and cached in [_LinkRow]. The build path must not recompile the
/// parseMedia/mediaInfo regexes per card — the burst of full-cost
/// rebuilds right after all hubcloud links resolve used to freeze the
/// UI for 1-2 s.
Future<void> showLinksSheet({
  required BuildContext context,
  required Stream<LinkEvent> stream,
  required Future<void> Function(BuildContext sheetContext, DirectLink link)
  onDownload,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => LinksSheet(stream: stream, onDownload: onDownload),
  );
}

const _sheetBg = Glass.surface;
const _accent = Glass.accent;
const _amber = Color(0xFFFBBF24);
const _errorRed = Color(0xFFF87171);

/// One resolved link with all display data parsed once, at event time.
///
/// [DirectLink] fields are final by the time a [LinkFound] is emitted
/// (one-click probing runs inside resolveOne before the event), so the
/// cached strings stay exact.
class _LinkRow {
  factory _LinkRow.of(DirectLink link) {
    final m = VidukiLinks.parseMedia(
      link.label,
      link.url,
      sizeBytes: link.sizeBytes,
    );
    final name = link.fileName?.trim();
    final size = m['size'] ?? '';
    final title = (name != null && name.isNotEmpty)
        ? name
        : _cleanTitle(link.label, size);
    final info = VidukiLinks.mediaInfo(
      (name != null && name.isNotEmpty) ? name : link.label,
      url: link.url,
      sizeBytes: link.sizeBytes,
    );
    return _LinkRow._(link: link, title: title, info: info);
  }

  const _LinkRow._({
    required this.link,
    required this.title,
    required this.info,
  });

  final DirectLink link;
  final String title;
  final MediaInfo info;
}

/// Safety net for cached entries created before failed links were
/// filtered at resolution time. Only real in-app downloads survive;
/// goodstream never exposes a direct file, so it is hidden too.
bool _isDownloadable(DirectLink link) {
  if (link.url.contains('goodstream')) return false;
  if (link.verifyUrl?.contains('goodstream') ?? false) return false;
  return link.oneClick || link.requiresCaptcha;
}

class LinksSheet extends StatefulWidget {
  const LinksSheet({super.key, required this.stream, required this.onDownload});

  final Stream<LinkEvent> stream;
  final Future<void> Function(BuildContext sheetContext, DirectLink link)
  onDownload;

  @override
  State<LinksSheet> createState() => _LinksSheetState();
}

class _LinksSheetState extends State<LinksSheet> {
  final List<_LinkRow> _rows = [];
  final List<LinkError> _errors = [];
  String _status = 'Starting…';
  bool _done = false;
  String? _busyUrl;
  StreamSubscription<LinkEvent>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.stream.listen(
      _onEvent,
      onError: (Object e) {
        if (!mounted) return;
        setState(
          () => _errors.add(LinkError('$e'.replaceFirst('Exception: ', ''))),
        );
      },
    );
  }

  void _onEvent(LinkEvent e) {
    if (!mounted) return;
    setState(() {
      if (e is LinkStatus) {
        _status = e.text;
        if (e.text == 'Done') _done = true;
      } else if (e is LinkFound) {
        if (_isDownloadable(e.link)) _rows.add(_LinkRow.of(e.link));
      } else if (e is LinkError) {
        _errors.add(e);
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  Future<void> _start(DirectLink link) async {
    if (_busyUrl != null) return;
    setState(() => _busyUrl = link.url);
    try {
      await widget.onDownload(context, link);
    } finally {
      if (mounted) setState(() => _busyUrl = null);
    }
  }

  Future<void> _showDetails(_LinkRow row) async {
    await AppHaptics.light();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.65),
      builder: (_) => _MetadataSheet(row: row),
    );
  }

  Future<void> _copyDebug(LinkError err) async {
    await AppHaptics.light();
    await Clipboard.setData(ClipboardData(text: jsonEncode(err.copyDebug)));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Debug info copied.')));
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);

    return Container(
      constraints: BoxConstraints(maxHeight: size.height * 0.88),
      clipBehavior: Clip.antiAlias,
      decoration: const BoxDecoration(
        color: _sheetBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: Color(0x14FFFFFF))),
        boxShadow: [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 24,
            offset: Offset(0, -6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _handle(),
          _header(),
          _divider(),
          _statusStrip(),
          if (_rows.isNotEmpty || _errors.isNotEmpty || _done)
            Flexible(child: _list()),
          _footer(),
        ],
      ),
    );
  }

  Widget _handle() {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Widget _header() {
    final subtitle = _done
        ? (_rows.isEmpty ? 'No links found' : '${_rows.length} links available')
        : 'Finding download links…';
    return Padding(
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
            child: const Icon(Icons.link_rounded, size: 18, color: _accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Available Links',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            tooltip: 'Close',
            icon: const Icon(
              Icons.close_rounded,
              size: 22,
              color: Colors.white70,
            ),
          ),
        ],
      ),
    );
  }

  Widget _divider() =>
      Container(height: 1, color: Colors.white.withValues(alpha: 0.06));

  Widget _statusStrip() {
    if (_done && _rows.isNotEmpty) return const SizedBox.shrink();
    Widget leading;
    String text;
    if (!_done) {
      leading = const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2, color: _accent),
      );
      text = _rows.isEmpty ? _status : '$_status • ${_rows.length} found';
    } else if (_rows.isEmpty && _errors.isNotEmpty) {
      leading = const Icon(
        Icons.error_outline_rounded,
        size: 15,
        color: _errorRed,
      );
      text = 'Resolution failed';
    } else {
      leading = const Icon(
        Icons.search_off_rounded,
        size: 15,
        color: Colors.white38,
      );
      text = 'No downloadable links found for this title.';
    }
    return AnimatedSwitcher(
      duration: _reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 180),
      child: Container(
        key: ValueKey(text),
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Row(
          children: [
            leading,
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list() {
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
      children: [
        for (final row in _rows)
          _animated(
            _DownloadCard(
              key: ObjectKey(row.link),
              row: row,
              busy: _busyUrl == row.link.url,
              onTap: _busyUrl != null ? null : () => _start(row.link),
              onDetails: () => _showDetails(row),
            ),
          ),
        if (_errors.isNotEmpty) ...[
          const _SectionLabel('Issues'),
          for (final err in _errors)
            _animated(
              _ErrorCard(
                key: ObjectKey(err),
                err: err,
                onCopy: () => _copyDebug(err),
              ),
            ),
        ],
      ],
    );
  }

  Widget _animated(Widget child) {
    if (_reduceMotion) return child;
    return FadeSlideIn(dy: 12, child: child);
  }

  Widget _footer() {
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _divider(),
        Padding(
          padding: EdgeInsets.fromLTRB(16, 10, 16, bottom > 0 ? bottom : 12),
          child: SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: BorderSide(color: Colors.white.withValues(alpha: 0.24)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                textStyle: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('Close'),
            ),
          ),
        ),
      ],
    );
  }
}

class _DownloadCard extends StatelessWidget {
  const _DownloadCard({
    super.key,
    required this.row,
    required this.busy,
    required this.onTap,
    required this.onDetails,
  });

  final _LinkRow row;
  final bool busy;
  final VoidCallback? onTap;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final link = row.link;
    final info = row.info;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white.withValues(alpha: 0.04),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.07)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.06),
                    ),
                  ),
                  child: Icon(
                    link.requiresCaptcha
                        ? Icons.verified_user_rounded
                        : Icons.download_rounded,
                    size: 20,
                    color: link.requiresCaptcha ? _amber : Colors.white70,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      if (info.rows.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        for (final r in info.rows)
                          _InfoRow(label: r.label, value: r.value),
                      ],
                      const SizedBox(height: 7),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (link.requiresCaptcha)
                            _badge('VERIFY & DOWNLOAD', color: _amber),
                          _detailsButton(),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                busy
                    ? SizedBox(
                        width: 34,
                        height: 34,
                        child: Center(
                          child: Semantics(
                            label: 'Starting download',
                            child: const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: _accent,
                              ),
                            ),
                          ),
                        ),
                      )
                    : Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: _accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(
                          link.requiresCaptcha
                              ? Icons.open_in_new_rounded
                              : Icons.arrow_downward_rounded,
                          size: 18,
                          color: link.requiresCaptcha ? _amber : _accent,
                        ),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _detailsButton() {
    return Semantics(
      button: true,
      label: 'Show technical details',
      child: InkWell(
        onTap: onDetails,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.info_outline_rounded, size: 12, color: Colors.white60),
              SizedBox(width: 4),
              Text(
                'Details',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badge(String text, {Color? color}) {
    final c = color ?? Colors.white70;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color != null
            ? color.withValues(alpha: 0.12)
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: color != null
            ? Border.all(color: color.withValues(alpha: 0.25))
            : null,
      ),
      child: Text(
        text,
        style: TextStyle(
          color: c,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

/// Full release metadata for one card. The rows mirror an ffprobe-style
/// report, but every value is parsed from the release name / link label
/// because the file has not been downloaded yet.
class _MetadataSheet extends StatelessWidget {
  const _MetadataSheet({required this.row});

  final _LinkRow row;

  @override
  Widget build(BuildContext context) {
    final info = row.info;
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.86;

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      clipBehavior: Clip.antiAlias,
      decoration: const BoxDecoration(
        color: _sheetBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: Color(0x14FFFFFF))),
        boxShadow: [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 24,
            offset: Offset(0, -6),
          ),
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
            padding: const EdgeInsets.fromLTRB(20, 12, 10, 4),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: _accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.tune_rounded,
                    size: 18,
                    color: _accent,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Technical details',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.2,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Parsed from the release metadata',
                        style: TextStyle(color: Colors.white54, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  tooltip: 'Close',
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 22,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ),
          Container(height: 1, color: Colors.white.withValues(alpha: 0.06)),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.fromLTRB(
                20,
                14,
                20,
                bottom > 0 ? bottom + 14 : 18,
              ),
              children: [
                _detailsPanel(info.detailsRows),
                const SizedBox(height: 12),
                Text(
                  'Fields are parsed from the file name and link metadata; '
                  'missing values are shown as “Not listed”. Actual stream '
                  'details may differ.',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.32),
                    fontSize: 10.5,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailsPanel(List<({String label, String value})> rows) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(height: 1, color: Colors.white.withValues(alpha: 0.05)),
            _DetailRow(label: rows[i].label, value: rows[i].value),
          ],
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final missing = value.trim().toLowerCase() == 'not listed';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 104,
            child: Text(
              label,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.40),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: missing
                    ? Colors.white.withValues(alpha: 0.30)
                    : Colors.white70,
                fontSize: 12.5,
                height: 1.35,
                fontStyle: missing ? FontStyle.italic : FontStyle.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({super.key, required this.err, required this.onCopy});

  final LinkError err;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white.withValues(alpha: 0.03),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 18,
                color: _errorRed,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  err.message,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    height: 1.3,
                  ),
                ),
              ),
              if (err.copyDebug != null)
                TextButton(
                  onPressed: onCopy,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(48, 44),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text(
                    'COPY DEBUG',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 44,
            child: Text(
              label,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.38),
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          color: Colors.white38,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

/// Strips the trailing `[size]` / `[1-CLICK]` hints from a label so the
/// card title stays clean; falls back to the raw label when empty.
String _cleanTitle(String label, String size) {
  var t = label.replaceAll(
    RegExp(r'\s*\[\s*1\s*-\s*click\s*\]', caseSensitive: false),
    '',
  );
  // Old cached labels appended a literal host placeholder such as
  // "Katmovies 1080pDL (File)" when the host returned no filename.
  t = t.replaceAll(
    RegExp(
      r'\s*[\(\[]\s*(?:file|download|source|unknown)\s*[\)\]]',
      caseSensitive: false,
    ),
    '',
  );
  final s = size.trim();
  if (s.isNotEmpty) {
    final esc = s.split(' ').map(RegExp.escape).join(r'\s*');
    t = t.replaceAll(
      RegExp('\\s*\\[\\s*$esc\\s*\\]', caseSensitive: false),
      '',
    );
  }
  t = t.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  return t.isEmpty ? label : t;
}
