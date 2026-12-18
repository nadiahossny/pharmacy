import 'package:flutter/material.dart';
import '../core/constants.dart';

/// Custom vector brand mark for PharmaSys.
/// Renders a clinical squircle badge with a crisp medical cross and warm amber accent.
class PharmaSysLogo extends StatelessWidget {
  final double size;
  final bool elevated;

  const PharmaSysLogo({
    super.key,
    this.size = 44,
    this.elevated = true,
  });

  @override
  Widget build(BuildContext context) {
    final radius = size * 0.27;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF2D749E),
            AppColors.primary,
            AppColors.primaryDark,
          ],
        ),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.18),
          width: 1,
        ),
        boxShadow: elevated
            ? [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.28),
                  blurRadius: size * 0.25,
                  offset: Offset(0, size * 0.09),
                ),
              ]
            : null,
      ),
      child: CustomPaint(
        painter: _PharmaSysMarkPainter(),
        size: Size.square(size),
      ),
    );
  }
}

class _PharmaSysMarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w * 0.5;
    final cy = h * 0.5;

    // Subtle inner diagonal sheen
    final sheenPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white.withValues(alpha: 0.14),
          Colors.transparent,
        ],
      ).createShader(Rect.fromLTWH(0, 0, w, h * 0.55));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.04, h * 0.04, w * 0.92, h * 0.48),
        Radius.circular(w * 0.23),
      ),
      sheenPaint,
    );

    // Medical cross arms (crisp white)
    final armThickness = w * 0.19;
    final armLength = w * 0.56;
    final armRadius = Radius.circular(armThickness * 0.38);
    final crossPaint = Paint()..color = Colors.white;

    // Vertical arm
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx, cy),
          width: armThickness,
          height: armLength,
        ),
        armRadius,
      ),
      crossPaint,
    );

    // Horizontal arm
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx, cy),
          width: armLength,
          height: armThickness,
        ),
        armRadius,
      ),
      crossPaint,
    );

    // Warm amber-gold capsule/rx dot accent at top-right quadrant
    final accentPaint = Paint()..color = AppColors.primaryAccent;
    final dotRadius = w * 0.085;
    canvas.drawCircle(
      Offset(cx + armLength * 0.34, cy - armLength * 0.34),
      dotRadius,
      accentPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Brand lockup combining [PharmaSysLogo] with the PharmaSys title and subtitle.
class PharmaSysBrandLockup extends StatelessWidget {
  final String subtitle;
  final double logoSize;
  final Color? titleColor;
  final Color? subtitleColor;
  final double titleFontSize;

  const PharmaSysBrandLockup({
    super.key,
    required this.subtitle,
    this.logoSize = 44,
    this.titleColor,
    this.subtitleColor,
    this.titleFontSize = 17,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        PharmaSysLogo(size: logoSize),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      AppDefaults.appName,
                      style: TextStyle(
                        fontSize: titleFontSize,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: titleColor ?? colors.onSurface,
                        height: 1.15,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: subtitleColor ?? colors.onSurfaceVariant,
                  height: 1.25,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
