import 'package:flutter/material.dart';

/// Makes a summary card open the list behind its number: hand cursor,
/// ink ripple, keyboard focus (Enter/Space) and a hint tooltip.
class TapCard extends StatelessWidget {
  final VoidCallback? onTap;
  final String? hint;
  final double radius;
  final Widget child;
  const TapCard({
    super.key,
    required this.onTap,
    required this.child,
    this.hint,
    this.radius = 12,
  });

  @override
  Widget build(BuildContext context) {
    if (onTap == null) return child;
    final card = Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(radius),
        onTap: onTap,
        child: child,
      ),
    );
    return Semantics(
      button: true,
      label: hint,
      child: hint == null ? card : Tooltip(message: hint!, child: card),
    );
  }
}

/// Small "افتح ←" line shown under a clickable card's number.
class TapCardHint extends StatelessWidget {
  final String text;
  const TapCardHint(this.text, {super.key});
  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.chevron_left_rounded, size: 18, color: color),
        ],
      ),
    );
  }
}
