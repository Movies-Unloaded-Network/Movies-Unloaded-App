import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/prefs.dart';
import '../haptics/app_haptics.dart';
import '../theme/glass.dart';

/// Base subtitle font size used by every renderer. The user's
/// multiplier (see [subtitleScaleProvider]) is applied on top of this.
const double kSubtitleBaseSize = 18;

/// Presets offered above the fine slider.
const List<(String, double)> _kSubtitlePresets = [
  ('Small', 0.8),
  ('Default', 1.0),
  ('Large', 1.3),
  ('Extra large', 1.6),
];

/// Bottom sheet for subtitle / CC size: presets, a live preview and a
/// fine-grained slider (60%-200%). Changes persist immediately and are
/// pushed to [subtitleScaleProvider] so a player under the sheet
/// updates without being reopened.
Future<void> showSubtitleSizeSheet(
  BuildContext context,
  WidgetRef ref, {
  double? initial,
}) {
  final start = subtitleScaleOf(
    initial ?? ref.read(subtitleScaleProvider),
  );
  final original = start;
  var current = start;

  Future<void> persist(double v) async {
    final next = subtitleScaleOf(v);
    ref.read(subtitleScaleProvider.notifier).state = next;
    var prefs = ref.read(prefsProvider);
    if (prefs == null) {
      try {
        prefs = Prefs(await ref.read(sharedPrefsProvider.future));
      } catch (_) {
        prefs = null;
      }
    }
    try {
      await prefs?.setSubtitleScale(next);
    } catch (_) {}
  }

  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheetCtx) => StatefulBuilder(
      builder: (sheetCtx, setSheet) {
        void apply(double v, {bool haptic = true}) {
          final next = subtitleScaleOf(v);
          setSheet(() => current = next);
          if (haptic) AppHaptics.selection();
          persist(next);
        }

        return Container(
          decoration: const BoxDecoration(
            color: Glass.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Subtitle size',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        '${(current * 100).round()}%',
                        style: const TextStyle(
                          color: Glass.accent,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // Live preview at the selected size.
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.08),
                      ),
                    ),
                    child: Text(
                      'This is how subtitles look',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: kSubtitleBaseSize * current,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        shadows: const [
                          Shadow(blurRadius: 4, color: Colors.black87),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (label, value) in _kSubtitlePresets)
                        _PresetChip(
                          label: label,
                          selected: (current - value).abs() < 0.001,
                          onTap: () => apply(value),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Slider(
                    value: current,
                    min: minSubtitleScale,
                    max: maxSubtitleScale,
                    divisions: 28,
                    activeColor: Glass.accent,
                    inactiveColor: Colors.white.withValues(alpha: 0.14),
                    label: '${(current * 100).round()}%',
                    onChanged: (v) => apply(v, haptic: false),
                  ),
                  Row(
                    children: [
                      const Text('A',
                          style: TextStyle(color: Colors.white38, fontSize: 11)),
                      const Spacer(),
                      const Text('A',
                          style: TextStyle(color: Colors.white38, fontSize: 20)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      if ((current - original).abs() > 0.001)
                        TextButton(
                          onPressed: () => apply(defaultSubtitleScale),
                          child: const Text(
                            'Reset',
                            style: TextStyle(color: Colors.white54),
                          ),
                        ),
                      const Spacer(),
                      FilledButton(
                        onPressed: () => Navigator.of(sheetCtx).pop(),
                        style: FilledButton.styleFrom(
                          backgroundColor: Glass.accent,
                          foregroundColor: Glass.onAccent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text(
                          'Done',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? Glass.accent.withValues(alpha: 0.16)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? Glass.accent.withValues(alpha: 0.7)
                : Colors.white.withValues(alpha: 0.10),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Glass.accent : Colors.white70,
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
