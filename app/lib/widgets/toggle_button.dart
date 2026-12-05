import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The app's single-select toggle: the feed's desktop "Latest / Top"
/// control, a full-size Material button.
///
/// Extracted from `HomeScreen._feedToggleButton`.
///
/// The CVE screen's sort row used a pill-height variant of this once; it
/// now uses `FilterPill`, the same pill as its filter rows.
///
/// Shares its 6dp radius with `FilterPill`, which was squared off from 20
/// to match the info cards.
class ToggleButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Fill when selected. Defaults to [kRed].
  final Color? selectedColor;

  const ToggleButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.selectedColor,
  });

  @override
  Widget build(BuildContext context) {
    final activeColor = selectedColor ?? kRed;

    return FilledButton(
      onPressed: onTap,
      style: FilledButton.styleFrom(
        backgroundColor: selected ? activeColor : surface2Of(context),
        foregroundColor: selected
            ? onAccent(activeColor)
            : textSecondaryOf(context),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        textStyle: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.0,
        ),
      ),
      child: Text(label.toUpperCase()),
    );
  }
}
