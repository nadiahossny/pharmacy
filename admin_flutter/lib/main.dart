import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';
import 'core/app_theme.dart';
import 'core/localization.dart';
import 'providers/app_provider.dart';
import 'core/session_controller.dart';
import 'views/session_gate.dart';
import 'views/workbench_screen.dart';
import 'views/customers_screen.dart';
import 'views/dashboard_screen.dart';
import 'views/inventory_screen.dart';
import 'views/pos_screen.dart';
import 'views/settings_screen.dart';
import 'widgets/adaptive_scaffold.dart';
import 'core/workflow_guide.dart';
import 'views/workflow_guide_screen.dart';
import 'core/app_identity.dart';
import 'views/stock_intake_screen.dart';
import 'views/shortages_screen.dart';
import 'views/reports_screen.dart';
import 'widgets/pharmacy_shortcuts.dart';
import 'widgets/owner_mfa_dialog.dart';

void main() async {
  await runPharmacyApp();
}

Future<void> runPharmacyApp({
  String appId = 'pharmacy',
  String title = 'PharmaSys',
  Widget? workspace,
}) async {
  AppIdentity.id = appId;
  AppIdentity.title = title;
  WidgetsFlutterBinding.ensureInitialized();
  // Never show Flutter's red/grey error box to the cashier: a broken widget
  // shows a calm Arabic note instead; the error still goes to the log.
  ErrorWidget.builder = (details) {
    debugPrint('UI error: ${details.exceptionAsString()}');
    return const Material(
      color: Color(0xFFFFF8E1),
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'الجزء ده من الشاشة ماظهرش صح. ارجع للشاشة اللي قبلها وافتحها تاني — بياناتك محفوظة.',
            textAlign: TextAlign.center,
            textDirection: TextDirection.rtl,
            style: TextStyle(color: Color(0xFF5D4037), fontSize: 14),
          ),
        ),
      ),
    );
  };
  if (kReleaseMode) {
    PlatformDispatcher.instance.onError = (error, stack) {
      debugPrint('Unhandled error: $error\n$stack');
      return true;
    };
  }

  // Desktop window configuration (Windows, macOS, Linux)
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    try {
      await windowManager.ensureInitialized();
      final windowOptions = WindowOptions(
        size: Size(1280, 820),
        minimumSize: Size(960, 640),
        center: true,
        backgroundColor: Colors.transparent,
        skipTaskbar: false,
        title: title,
      );
      await windowManager.waitUntilReadyToShow(windowOptions, () async {
        await windowManager.show();
        await windowManager.focus();
      });
    } catch (e) {
      debugPrint('Window manager error: $e');
    }
  }

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AppProvider()),
        ChangeNotifierProvider(create: (_) => SessionController()),
      ],
      child: PharmaSysApp(workspace: workspace),
    ),
  );
}

class PharmaSysApp extends StatelessWidget {
  final Widget? workspace;
  const PharmaSysApp({super.key, this.workspace});

  @override
  Widget build(BuildContext context) {
    final appProvider = context.watch<AppProvider>();

    return MaterialApp(
      title: AppIdentity.title,
      debugShowCheckedModeBanner: false,
      themeMode: appProvider.themeMode,
      locale: appProvider.locale,
      supportedLocales: const [AppLocale.ar, AppLocale.en],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: SessionGate(child: workspace ?? const MainNavigationShell()),
    );
  }
}

class MainNavigationShell extends StatefulWidget {
  const MainNavigationShell({super.key});

  @override
  State<MainNavigationShell> createState() => _MainNavigationShellState();
}

class _MainNavigationShellState extends State<MainNavigationShell> {
  int _currentIndex = 0;
  WorkbenchSection _workbenchSection = WorkbenchSection.invoices;
  int _guideNavigation = 0;

  void navigate(int index) {
    final isOwner = context.read<SessionController>().isOwner;
    if (!isOwner && [5, 6, 9].contains(index)) return;
    setState(() {
      _currentIndex = index;
      if (index == 9) _guideNavigation++;
      _workbenchSection = WorkbenchSection.invoices;
    });
  }

  Future<void> openGuide() async {
    final destination = await Navigator.of(context).push<GuideDestination>(
      MaterialPageRoute(builder: (_) => const WorkflowGuideScreen()),
    );
    if (!mounted || destination == null) return;
    final isOwner = context.read<SessionController>().isOwner;
    if (!isOwner && [5, 6, 9].contains(destination.page)) return;
    const ownerSections = {
      WorkbenchSection.suppliers,
      WorkbenchSection.imports,
      WorkbenchSection.reports,
      WorkbenchSection.backups,
    };
    final safeSection =
        (!isOwner && ownerSections.contains(destination.section))
        ? WorkbenchSection.invoices
        : destination.section;
    setState(() {
      _currentIndex = destination.page;
      _workbenchSection = safeSection;
      _guideNavigation++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isOwner = context.watch<SessionController>().isOwner;
    final activeIndex = (!isOwner && [5, 6, 9].contains(_currentIndex))
        ? 0
        : _currentIndex;
    final titles = [
      context.tr('dashboard'),
      context.watch<AppProvider>().isArabic
          ? 'الفواتير وإدارة الصيدلية'
          : 'Pharmacy workbench',
      context.tr('pos'),
      context.tr('inventory'),
      context.tr('customers'),
      context.tr('settings'),
      context.watch<AppProvider>().isArabic ? 'إضافة بضاعة' : 'Receive stock',
      context.tr('shortages'),
      context.tr('expiry'),
      context.watch<AppProvider>().isArabic ? 'التقارير' : 'Reports',
    ];

    final screens = [
      DashboardScreen(
        onNavigate: navigate,
        onOpenWorkbench: (section) => setState(() {
          _currentIndex = 1;
          _workbenchSection = section;
          _guideNavigation++;
        }),
      ),
      WorkbenchScreen(
        key: ValueKey('$_workbenchSection-$_guideNavigation'),
        initialSection: _workbenchSection,
      ),
      const PosScreen(),
      InventoryScreen(onManageCatalog: () => navigate(1)),
      const CustomersScreen(),
      const SettingsScreen(),
      const StockIntakeScreen(),
      const ShortagesScreen(),
      const InventoryScreen(key: ValueKey('expiry-page'), initialTab: 2),
      ReportsScreen(key: ValueKey('reports-$_guideNavigation')),
    ];

    return PharmacyShortcuts(
      navigate: navigate,
      listenGlobally: true,
      currentIndex: activeIndex,
      child: AdaptiveScaffold(
        currentIndex: activeIndex,
        onNavigationChanged: navigate,
        title: titles[activeIndex],
        body: Column(
          children: [
            const OwnerMfaBanner(),
            Expanded(child: screens[activeIndex]),
          ],
        ),
        actions: [
          IconButton(
            key: const ValueKey('open-workflow-guide'),
            tooltip: context.watch<AppProvider>().isArabic
                ? 'دليل الاستخدام'
                : 'Workflow guide',
            icon: const Icon(Icons.menu_book_outlined),
            onPressed: openGuide,
          ),
          const ShortcutHelpButton(),
        ],
      ),
    );
  }
}
