import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/constants.dart';
import '../core/localization.dart';
import '../providers/app_provider.dart';
import '../providers/orders_provider.dart';
import '../core/session_controller.dart';
import 'pharma_sys_logo.dart';
import 'pharmacy_shortcuts.dart';

class AdaptiveScaffold extends StatefulWidget {
  final int currentIndex;
  final ValueChanged<int> onNavigationChanged;
  final Widget body;
  final String title;
  final List<Widget>? actions;

  const AdaptiveScaffold({
    super.key,
    required this.currentIndex,
    required this.onNavigationChanged,
    required this.body,
    required this.title,
    this.actions,
  });

  @override
  State<AdaptiveScaffold> createState() => _AdaptiveScaffoldState();
}

class _AdaptiveScaffoldState extends State<AdaptiveScaffold> {
  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final isDesktop = width >= 950;
    final app = context.watch<AppProvider>();
    final orders = context.watch<OrdersProvider>();
    final isOwner = context.watch<SessionController>().isOwner;
    final isDark = app.isDarkMode;

    final navItems = [
      _NavItem(
        index: 0,
        titleKey: 'dashboard',
        icon: Icons.dashboard_rounded,
        selectedIcon: Icons.dashboard_rounded,
      ),
      _NavItem(
        index: 1,
        titleKey: 'orders',
        icon: Icons.receipt_long_rounded,
        selectedIcon: Icons.receipt_long_rounded,
        badgeCount: orders.newOrdersCount,
      ),
      _NavItem(
        index: 2,
        titleKey: 'pos',
        icon: Icons.point_of_sale_rounded,
        selectedIcon: Icons.point_of_sale_rounded,
      ),
      _NavItem(
        index: 3,
        titleKey: 'inventory',
        icon: Icons.inventory_2_rounded,
        selectedIcon: Icons.inventory_2_rounded,
      ),
      _NavItem(
        index: 4,
        titleKey: 'customers',
        icon: Icons.people_alt_rounded,
        selectedIcon: Icons.people_alt_rounded,
      ),
      _NavItem(
        index: 5,
        titleKey: 'settings',
        icon: Icons.settings_rounded,
        selectedIcon: Icons.settings_rounded,
      ),
      _NavItem(
        index: 6,
        titleKey: 'receive_stock',
        icon: Icons.add_box_outlined,
        selectedIcon: Icons.add_box,
      ),
      _NavItem(
        index: 7,
        titleKey: 'shortages',
        icon: Icons.inventory_2_outlined,
        selectedIcon: Icons.inventory_2,
      ),
      _NavItem(
        index: 8,
        titleKey: 'expiry',
        icon: Icons.event_busy_outlined,
        selectedIcon: Icons.event_busy,
      ),
      _NavItem(
        index: 9,
        titleKey: 'reports',
        icon: Icons.assessment_outlined,
        selectedIcon: Icons.assessment,
      ),
    ];

    if (isDesktop) {
      return Scaffold(
        backgroundColor: isDark ? AppColors.bgDark : AppColors.bgLight,
        body: Row(
          children: [
            // Desktop Sidebar
            _buildDesktopSidebar(context, app, navItems, isOwner),
            // Main Content Area
            Expanded(
              child: Column(
                children: [
                  _buildDesktopTopBar(context, app, orders),
                  Expanded(child: widget.body),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // Mobile / Tablet View. Phones lose most of their height to chrome, so
    // the app bar stays one line, and in landscape (short screens) the
    // navigation moves to a side rail instead of a bottom bar.
    final media = MediaQuery.of(context);
    final shortScreen = media.size.height < 520;
    final largeText = media.textScaler.scale(14) > 21;
    const primary = [0, 2, 7, 8];
    final mainItems = [navItems[0], navItems[2], navItems[7], navItems[8]];
    final selected = primary.contains(widget.currentIndex)
        ? primary.indexOf(widget.currentIndex)
        : 4;
    final moreLabel = app.isArabic ? 'المزيد' : 'More';
    // One-word labels so all five fit on a phone without wrapping.
    String shortLabel(_NavItem item) => switch (item.index) {
      0 => app.isArabic ? 'الرئيسية' : 'Home',
      2 => app.isArabic ? 'البيع' : 'Sale',
      7 => app.isArabic ? 'النواقص' : 'Shortages',
      8 => app.isArabic ? 'الصلاحية' : 'Expiry',
      _ => context.tr(item.titleKey),
    };

    Future<void> onSelect(int index) async {
      if (index < 4) {
        widget.onNavigationChanged(primary[index]);
        return;
      }
      final picked = await showModalBottomSheet<int>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in navItems.where(
                  (n) =>
                      !primary.contains(n.index) &&
                      (isOwner || ![5, 6, 9].contains(n.index)),
                ))
                  ListTile(
                    leading: Icon(item.icon),
                    title: Text(context.tr(item.titleKey)),
                    selected: item.index == widget.currentIndex,
                    onTap: () => Navigator.pop(ctx, item.index),
                  ),
              ],
            ),
          ),
        ),
      );
      if (picked != null && mounted) widget.onNavigationChanged(picked);
    }

    final appBar = AppBar(
      titleSpacing: 16,
      toolbarHeight: shortScreen
          ? 44
          : (media.textScaler.scale(20) + 24).clamp(52.0, 88.0),
      title: Text(
        widget.title,
        maxLines: shortScreen ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
      ),
      // The status strip above already shows the connection, and keyboard
      // shortcuts mean nothing on a phone, so only the guide stays here.
      actions: [...?widget.actions?.where((a) => a is! ShortcutHelpButton)],
    );

    if (shortScreen && !largeText) {
      return Scaffold(
        backgroundColor: isDark ? AppColors.bgDark : AppColors.bgLight,
        appBar: appBar,
        body: SafeArea(
          top: false,
          child: Row(
            children: [
              SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: media.size.height - 44 - media.padding.top,
                  ),
                  child: IntrinsicHeight(
                    child: NavigationRail(
                      selectedIndex: selected,
                      labelType: NavigationRailLabelType.all,
                      minWidth: 64,
                      groupAlignment: -1,
                      onDestinationSelected: onSelect,
                      destinations: [
                        for (final item in mainItems)
                          NavigationRailDestination(
                            icon: Icon(item.icon),
                            selectedIcon: Icon(item.selectedIcon),
                            label: Text(shortLabel(item)),
                            padding: const EdgeInsets.symmetric(vertical: 2),
                          ),
                        NavigationRailDestination(
                          icon: const Icon(Icons.more_horiz),
                          label: Text(moreLabel),
                          padding: const EdgeInsets.symmetric(vertical: 2),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(child: widget.body),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: isDark ? AppColors.bgDark : AppColors.bgLight,
      appBar: appBar,
      body: widget.body,
      bottomNavigationBar: NavigationBar(
        height: 64,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        selectedIndex: selected,
        onDestinationSelected: onSelect,
        destinations: [
          for (final item in mainItems)
            NavigationDestination(
              icon: Icon(item.icon),
              selectedIcon: Icon(item.selectedIcon),
              label: shortLabel(item),
            ),
          NavigationDestination(
            icon: const Icon(Icons.more_horiz),
            label: moreLabel,
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopSidebar(
    BuildContext context,
    AppProvider app,
    List<_NavItem> navItems,
    bool isOwner,
  ) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = Theme.of(context).colorScheme;
    final foreground = dark ? AppColors.sidebarText : colors.onSurface;
    final muted = dark ? AppColors.sidebarMuted : colors.onSurfaceVariant;
    final border = dark ? AppColors.borderDark : colors.outlineVariant;
    return Container(
      width: 250,
      decoration: BoxDecoration(
        color: dark ? AppColors.sidebar : colors.surface,
        border: BorderDirectional(end: BorderSide(color: border, width: 1)),
      ),
      child: Column(
        children: [
          // App Logo & Pharmacy Name
          Container(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 18),
            child: PharmaSysBrandLockup(
              subtitle: app.pharmacyName,
              logoSize: 42,
              titleColor: foreground,
              subtitleColor: muted,
              titleFontSize: 17,
            ),
          ),
          Divider(height: 1, thickness: 1, color: border),

          // Navigation Links (grouped by pharmacy workflow)
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              children: [
                ..._buildNavGroup(
                  context: context,
                  title: app.isArabic ? 'العمليات اليومية' : 'Operations',
                  items: [navItems[0], navItems[2], navItems[1]],
                  dark: dark,
                  colors: colors,
                  foreground: foreground,
                  muted: muted,
                ),
                const SizedBox(height: 10),
                ..._buildNavGroup(
                  context: context,
                  title: app.isArabic ? 'المخزون والمشتريات' : 'Stock & Supply',
                  items: [
                    navItems[3],
                    if (isOwner) navItems[6],
                    navItems[7],
                    navItems[8],
                  ],
                  dark: dark,
                  colors: colors,
                  foreground: foreground,
                  muted: muted,
                ),
                const SizedBox(height: 10),
                ..._buildNavGroup(
                  context: context,
                  title: app.isArabic ? 'الإدارة والنظام' : 'Management',
                  items: [
                    navItems[4],
                    if (isOwner) navItems[9],
                    if (isOwner) navItems[5],
                  ],
                  dark: dark,
                  colors: colors,
                  foreground: foreground,
                  muted: muted,
                ),
              ],
            ),
          ),

          // Sidebar Footer with Quick Actions & Toggles
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: border)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                PopupMenuButton<int>(
                  key: const ValueKey('advanced-navigation'),
                  tooltip: app.isArabic
                      ? 'السجلات والإعدادات'
                      : 'Records and settings',
                  icon: Icon(Icons.more_horiz, color: foreground),
                  onSelected: widget.onNavigationChanged,
                  itemBuilder: (_) => [
                    for (final item in navItems.where(
                      (item) =>
                          ![0, 2, 6, 7, 8].contains(item.index) &&
                          (isOwner || ![5, 9].contains(item.index)),
                    ))
                      PopupMenuItem(
                        value: item.index,
                        child: Text(context.tr(item.titleKey)),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildNavGroup({
    required BuildContext context,
    required String title,
    required List<_NavItem> items,
    required bool dark,
    required ColorScheme colors,
    required Color foreground,
    required Color muted,
  }) {
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: Text(
          title.toUpperCase(),
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: muted.withValues(alpha: 0.8),
          ),
        ),
      ),
      for (final item in items)
        _buildNavTile(
          context: context,
          item: item,
          dark: dark,
          colors: colors,
          foreground: foreground,
          muted: muted,
        ),
    ];
  }

  Widget _buildNavTile({
    required BuildContext context,
    required _NavItem item,
    required bool dark,
    required ColorScheme colors,
    required Color foreground,
    required Color muted,
  }) {
    final isSelected = widget.currentIndex == item.index;
    final label = context.tr(item.titleKey);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: isSelected
            ? (dark ? AppColors.sidebarSelected : colors.primaryContainer)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: () => widget.onNavigationChanged(item.index),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 3,
                  height: isSelected ? 18 : 0,
                  margin: const EdgeInsetsDirectional.only(end: 8),
                  decoration: BoxDecoration(
                    color: dark ? AppColors.primaryLight : colors.primary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Icon(
                  isSelected ? item.selectedIcon : item.icon,
                  size: 20,
                  color: isSelected
                      ? (dark ? foreground : colors.onPrimaryContainer)
                      : muted,
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: isSelected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: isSelected && !dark
                          ? colors.onPrimaryContainer
                          : foreground,
                    ),
                  ),
                ),
                if (item.badgeCount != null && item.badgeCount! > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.readableStatus(
                        AppColors.statusNew,
                        Theme.of(context).brightness,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '${item.badgeCount}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopTopBar(
    BuildContext context,
    AppProvider app,
    OrdersProvider orders,
  ) {
    final isDark = app.isDarkMode;
    return Container(
      constraints: const BoxConstraints(minHeight: 64),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
        border: Border(
          bottom: BorderSide(
            color: isDark ? AppColors.borderDark : AppColors.borderLight,
            width: 1,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              widget.title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: isDark ? AppColors.textLight : AppColors.textDark,
              ),
            ),
          ),
          if (MediaQuery.textScalerOf(context).scale(14) <= 21)
            _buildConnectionPill(app),
          SizedBox(width: 12),
          IconButton(
            tooltip: app.isArabic ? 'تحديث الفواتير' : 'Refresh invoices',
            icon: Icon(Icons.refresh_rounded),
            onPressed: () => orders.loadOrders(),
          ),
          ...?widget.actions,
        ],
      ),
    );
  }

  Widget _buildConnectionPill(AppProvider app, {bool compact = false}) {
    final session = context.watch<SessionController>();
    final online = session.online;
    final issue = session.syncIssue;
    final status = AppColors.statusPalette(
      issue != null
          ? AppColors.statusCancelled
          : online
          ? AppColors.statusDelivered
          : AppColors.statusNew,
      Theme.of(context).brightness,
    );
    final color = status.foreground;
    final text = issue != null
        ? (app.isArabic ? 'محتاج مراجعة' : 'Needs attention')
        : online
        ? (app.isArabic ? 'متصل' : 'Connected')
        : (app.isArabic
              ? (compact ? 'على الجهاز' : 'محفوظ على الجهاز')
              : (compact ? 'Local' : 'Saved locally'));

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 12,
        vertical: compact ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: status.background,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: status.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _NavItem {
  final int index;
  final String titleKey;
  final IconData icon;
  final IconData selectedIcon;
  final int? badgeCount;

  _NavItem({
    required this.index,
    required this.titleKey,
    required this.icon,
    required this.selectedIcon,
    this.badgeCount,
  });
}
