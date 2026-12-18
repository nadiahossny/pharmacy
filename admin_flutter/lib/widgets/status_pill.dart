import 'package:flutter/material.dart';
import '../data/pharmacy_rules.dart';

/// High-contrast status colors for older, low-contrast pharmacy monitors.
/// Solid fill + dark text + strong border (never faint text on white).
class PillColors {
  static const okFill = Color(0xFFDCFCE7),
      okText = Color(0xFF14532D),
      okBorder = Color(0xFF16A34A);
  static const warnFill = Color(0xFFFEF3C7),
      warnText = Color(0xFF78350F),
      warnBorder = Color(0xFFD97706);
  static const badFill = Color(0xFFFEE2E2),
      badText = Color(0xFF7F1D1D),
      badBorder = Color(0xFFDC2626);
  static const infoFill = Color(0xFFE0F2FE),
      infoText = Color(0xFF0C4A6E),
      infoBorder = Color(0xFF0284C7);
}

enum PillTone { ok, warn, bad, info }

class StatusPill extends StatelessWidget {
  final String label;
  final PillTone tone;
  final IconData? icon;
  const StatusPill(this.label, {super.key, required this.tone, this.icon});

  factory StatusPill.forSale(SaleStatus status, {Key? key}) => StatusPill(
    status.label,
    key: key,
    tone: switch (status) {
      SaleStatus.available => PillTone.ok,
      SaleStatus.low => PillTone.warn,
      _ => PillTone.bad,
    },
    icon: switch (status) {
      SaleStatus.available => Icons.check_circle,
      SaleStatus.low => Icons.warning_amber_rounded,
      SaleStatus.zeroStock => Icons.inventory_2_outlined,
      SaleStatus.expiredOnly => Icons.block,
      SaleStatus.inactive => Icons.pause_circle_outline,
    },
  );

  static const needsReview = StatusPill(
    'تاريخ صلاحية غير محدد',
    tone: PillTone.warn,
    icon: Icons.event_busy,
  );

  @override
  Widget build(BuildContext context) {
    final (fill, text, border) = switch (tone) {
      PillTone.ok => (
        PillColors.okFill,
        PillColors.okText,
        PillColors.okBorder,
      ),
      PillTone.warn => (
        PillColors.warnFill,
        PillColors.warnText,
        PillColors.warnBorder,
      ),
      PillTone.bad => (
        PillColors.badFill,
        PillColors.badText,
        PillColors.badBorder,
      ),
      PillTone.info => (
        PillColors.infoFill,
        PillColors.infoText,
        PillColors.infoBorder,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border, width: 1.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: text),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: text,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Small "فعلي / تقديري" badge next to a cost.
class CostBadge extends StatelessWidget {
  final CostSource source;
  const CostBadge(this.source, {super.key});
  @override
  Widget build(BuildContext context) => StatusPill(
    source.badge,
    tone: source.isEstimate
        ? PillTone.warn
        : (source == CostSource.unknown ? PillTone.bad : PillTone.info),
  );
}
