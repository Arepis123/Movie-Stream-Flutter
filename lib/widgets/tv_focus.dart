import 'package:flutter/material.dart';

/// Shared D-pad focus look: a white ring, a soft glow in the accent colour and
/// a slight zoom, so the focused item is obvious from across the room.
class TvFocusable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool autofocus;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;

  /// Draws a thin accent ring when not focused (e.g. the chosen quality).
  final bool selected;
  final double scale;
  final double radius;

  const TvFocusable({
    super.key,
    required this.child,
    this.onTap,
    this.autofocus = false,
    this.focusNode,
    this.onFocusChange,
    this.selected = false,
    this.scale = 1.05,
    this.radius = 12,
  });

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final r = BorderRadius.circular(widget.radius);
    return AnimatedScale(
      scale: _focused ? widget.scale : 1.0,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          borderRadius: r,
          boxShadow: [
            if (_focused)
              BoxShadow(
                color: primary.withValues(alpha: 0.55),
                blurRadius: 20,
                spreadRadius: 1,
              ),
          ],
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: r,
          border: Border.all(
            color: _focused
                ? Colors.white
                : (widget.selected ? primary : Colors.transparent),
            width: _focused ? 3 : 2,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: r,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
            borderRadius: r,
            focusColor: Colors.white.withValues(alpha: 0.08),
            onTap: widget.onTap,
            onFocusChange: (f) {
              setState(() => _focused = f);
              widget.onFocusChange?.call(f);
            },
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Adds a clear focus ring to every Material button, icon button and chip.
/// Focus visuals only appear with a D-pad/keyboard, so touch use is unchanged.
ThemeData withFocusStyles(ThemeData t, {required bool tv}) {
  final s = t.colorScheme;
  bool f(Set<WidgetState> st) => st.contains(WidgetState.focused);

  final side = WidgetStateProperty.resolveWith<BorderSide?>(
    (st) => f(st) ? const BorderSide(color: Colors.white, width: 3) : null,
  );
  final overlay = WidgetStateProperty.resolveWith<Color?>(
    (st) => f(st) ? Colors.white.withValues(alpha: 0.16) : null,
  );
  final elevation = WidgetStateProperty.resolveWith<double?>(
    (st) => f(st) ? 8 : null,
  );
  final shadow = WidgetStateProperty.resolveWith<Color?>(
    (st) => f(st) ? s.primary : null,
  );
  final button = ButtonStyle(
    side: side,
    overlayColor: overlay,
    elevation: elevation,
    shadowColor: shadow,
  );

  return t.copyWith(
    focusColor: s.primary.withValues(alpha: tv ? 0.45 : 0.3),
    filledButtonTheme: FilledButtonThemeData(style: button),
    outlinedButtonTheme: OutlinedButtonThemeData(style: button),
    textButtonTheme: TextButtonThemeData(style: button),
    elevatedButtonTheme: ElevatedButtonThemeData(style: button),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        side: side,
        backgroundColor: WidgetStateProperty.resolveWith(
          (st) => f(st) ? s.primary.withValues(alpha: 0.35) : null,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      side: WidgetStateBorderSide.resolveWith(
        (st) => f(st)
            ? const BorderSide(color: Colors.white, width: 2.5)
            : (st.contains(WidgetState.selected)
                  ? BorderSide(color: s.primary)
                  : BorderSide(color: s.outlineVariant)),
      ),
    ),
  );
}
