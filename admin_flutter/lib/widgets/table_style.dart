import 'package:flutter/material.dart';

/// Colors and text styles shared by every table in the app (DataTable and
/// the hand-built ones), taken from the theme's dataTableTheme.
class TableStyle {
  final Color headerBackground;
  final TextStyle header;
  final TextStyle body;
  final Color stripe;
  final Color border;
  const TableStyle._(
    this.headerBackground,
    this.header,
    this.body,
    this.stripe,
    this.border,
  );

  factory TableStyle.of(BuildContext context) {
    final theme = Theme.of(context);
    final t = theme.dataTableTheme;
    final colors = theme.colorScheme;
    return TableStyle._(
      t.headingRowColor?.resolve(const {}) ?? colors.primary,
      t.headingTextStyle ??
          TextStyle(color: colors.onPrimary, fontWeight: FontWeight.w800),
      t.dataTextStyle ?? TextStyle(color: colors.onSurfaceVariant),
      colors.surfaceContainerLow,
      colors.outlineVariant.withValues(alpha: 0.55),
    );
  }
}
