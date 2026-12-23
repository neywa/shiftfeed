import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The desktop shell's "Back to top" button, floating over the centre column.
/// Its corners are 6dp, like `FilterPill`'s and the info cards'.
///
/// It fades in and out with [visible]. While not visible, the fade out
/// included, it takes no clicks, no focus and no semantics.
class BackToTopButton extends StatelessWidget {
  /// Its distance from the centre column's right edge and from the bottom
  /// of the window.
  static const double inset = 16;

  static const Duration fade = Duration(milliseconds: 150);

  static const String _label = 'Back to top';
  static const double _iconSize = 16;
  static const double _verticalPadding = 10;

  /// The one shape of the [Material] and the [InkWell], so fill, shadow,
  /// hover, focus and splash share their corners. The radius matches
  /// `FilterPill`'s; back_to_top_test.dart fails if they drift.
  static const _shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(6)),
  );

  static const TextStyle _labelStyle = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
  );

  /// The button's height at the current text scale. Measured over the
  /// theme's `bodyMedium`, which the button's own [Material] provides, for
  /// the reasons on `FilterPill.heightOf`.
  static double heightOf(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(
        text: _label,
        style: Theme.of(context).textTheme.bodyMedium!.merge(_labelStyle),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final height = math.max(painter.height, _iconSize) + _verticalPadding * 2;
    painter.dispose();
    return height;
  }

  /// The room a page keeps free below its last content, so that at its end
  /// the button covers nothing: [inset] below the button and 8 above it.
  static double roomOf(BuildContext context) => inset + heightOf(context) + 8;

  final bool visible;
  final VoidCallback onPressed;

  const BackToTopButton({
    super.key,
    required this.visible,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final foreground = onAccent(kRed);
    return IgnorePointer(
      ignoring: !visible,
      child: ExcludeFocus(
        excluding: !visible,
        child: ExcludeSemantics(
          excluding: !visible,
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : fade,
            child: MergeSemantics(
              child: Semantics(
                button: true,
                child: Material(
                  color: kRed,
                  elevation: 3,
                  shape: _shape,
                  child: InkWell(
                    onTap: onPressed,
                    customBorder: _shape,
                    hoverColor: foreground.withValues(alpha: 0.12),
                    focusColor: foreground.withValues(alpha: 0.24),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: _verticalPadding,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.arrow_upward,
                            size: _iconSize,
                            color: foreground,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _label,
                            maxLines: 1,
                            softWrap: false,
                            style: _labelStyle.copyWith(color: foreground),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
