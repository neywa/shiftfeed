import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// What the desktop header band's search field acts on.
///
/// [none] is every section without a search (all but All News and CVE
/// Alerts, sub-pages included). It has its own TextField, keyed
/// `desktop-search-none`, with no text, so the feed's text never shows
/// there; the feed's controller and query live on underneath.
enum DesktopSearchMode { feed, cves, none }

/// The desktop header band's search field. Four states, one shape:
///
/// - **Ready** (enabled, no focus, no text): fill [surfaceOf], 1dp
///   [textSecondaryOf] border, icon and hint [textSecondaryOf].
/// - **Searching** (enabled, focused or holding text): as Ready with a 2dp
///   [kRed] border. It stays red after focus leaves while there is text,
///   because the list is still searched.
/// - **Disabled** (no search here, or a CVE detail or sheet is open): fill
///   [bgOf], 1dp [borderOf] border, icon [textMutedOf], hint and any kept
///   text [textSecondaryOf]. Never red, never a clear button. The hint
///   explains why the field is off, so it must be readable: muted measures
///   under 4.5:1.
///
/// Nothing moves between states. The border is painted as a foreground
/// decoration over a fixed 1dp inset, so going from 1dp to 2dp never moves
/// the icon or the text (a [Container] border would add its width to the
/// padding).
///
/// It owns its [FocusNode] and rebuilds itself on focus and text changes,
/// so a focus change never rebuilds the whole HomeScreen. The caller keys
/// it per mode, so a section switch builds a new, unfocused field.
class DesktopSearchField extends StatefulWidget {
  const DesktopSearchField({
    super.key,
    required this.mode,
    required this.enabled,
    required this.hint,
    this.controller,
    this.onChanged,
    this.onClear,
    this.height = 40,
  });

  final DesktopSearchMode mode;
  final bool enabled;
  final String hint;

  /// Null for [DesktopSearchMode.none]: the TextField keeps its own empty
  /// one.
  final TextEditingController? controller;
  final ValueChanged<String>? onChanged;

  /// Shown as a clear button while enabled and holding text.
  final VoidCallback? onClear;
  final double height;

  /// The content inset inside the box, whatever the border's width.
  static const double contentInset = 1;
  static const double radius = 6;

  @override
  State<DesktopSearchField> createState() => _DesktopSearchFieldState();
}

class _DesktopSearchFieldState extends State<DesktopSearchField> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'desktop-search');

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_rebuild);
    widget.controller?.addListener(_rebuild);
  }

  @override
  void didUpdateWidget(DesktopSearchField old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_rebuild);
      widget.controller?.addListener(_rebuild);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_rebuild);
    _focusNode.removeListener(_rebuild);
    _focusNode.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  bool get _hasText => widget.controller?.text.isNotEmpty ?? false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    final searching = enabled && (_focusNode.hasFocus || _hasText);
    final secondary = textSecondaryOf(context);
    final Color borderColor;
    final double borderWidth;
    if (!enabled) {
      borderColor = borderOf(context);
      borderWidth = 1;
    } else if (searching) {
      borderColor = kRed;
      borderWidth = 2;
    } else {
      borderColor = secondary;
      borderWidth = 1;
    }
    final radius = BorderRadius.circular(DesktopSearchField.radius);
    return Container(
      key: const ValueKey('desktop-search-box'),
      height: widget.height,
      padding: const EdgeInsets.all(DesktopSearchField.contentInset),
      decoration: BoxDecoration(
        color: enabled ? surfaceOf(context) : bgOf(context),
        borderRadius: radius,
      ),
      foregroundDecoration: BoxDecoration(
        border: Border.all(color: borderColor, width: borderWidth),
        borderRadius: radius,
      ),
      child: TextField(
        // Per mode, so swapping controllers never reuses the other mode's
        // EditableText state.
        key: ValueKey('desktop-search-${widget.mode.name}'),
        controller: widget.controller,
        focusNode: _focusNode,
        enabled: enabled,
        onChanged: widget.onChanged,
        // Explicit while disabled too: a kept CVE search stays readable.
        style: TextStyle(
          fontSize: 13,
          color: enabled ? textPrimaryOf(context) : secondary,
        ),
        cursorColor: kRed,
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          hintText: widget.hint,
          hintMaxLines: 1,
          hintStyle: TextStyle(
            color: secondary,
            fontSize: 13,
            overflow: TextOverflow.ellipsis,
          ),
          prefixIcon: Icon(
            Icons.search,
            key: const ValueKey('desktop-search-icon'),
            color: enabled ? secondary : textMutedOf(context),
            size: 18,
          ),
          suffixIcon: !enabled || !_hasText || widget.onClear == null
              ? null
              : IconButton(
                  icon: Icon(Icons.clear, size: 16, color: secondary),
                  onPressed: widget.onClear,
                  tooltip: 'Clear search',
                ),
          border: InputBorder.none,
          isCollapsed: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        ),
      ),
    );
  }
}
