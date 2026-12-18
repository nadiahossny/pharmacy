import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/core/app_theme.dart';
import 'package:admin_flutter/core/constants.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

// Machado et al., severity 1.0, applied to linear RGB before sRGB encoding.
// Qualitative design checks, not a substitute for testing with actual users.
const simulations = <String, List<double>>{
  'normal': [1, 0, 0, 0, 1, 0, 0, 0, 1],
  'grayscale': [.2126, .7152, .0722, .2126, .7152, .0722, .2126, .7152, .0722],
  'protanopia': [
    .152286,
    1.052583,
    -.204868,
    .114503,
    .786281,
    .099216,
    -.003882,
    -.048116,
    1.051998,
  ],
  'deuteranopia': [
    .367322,
    .860646,
    -.227968,
    .280085,
    .672501,
    .047413,
    -.011820,
    .042940,
    .968881,
  ],
  'tritanopia': [
    1.255528,
    -.076749,
    -.178779,
    -.078411,
    .930809,
    .147602,
    .004733,
    .691367,
    .303900,
  ],
};

Color simulate(Color c, List<double> matrix) {
  double linear(double v) =>
      v <= .04045 ? v / 12.92 : math.pow((v + .055) / 1.055, 2.4).toDouble();
  double encoded(double v) {
    v = v.clamp(0, 1);
    return v <= .0031308 ? 12.92 * v : 1.055 * math.pow(v, 1 / 2.4) - .055;
  }

  final rgb = [linear(c.r), linear(c.g), linear(c.b)];
  double channel(int row) => encoded(
    matrix[row] * rgb[0] + matrix[row + 1] * rgb[1] + matrix[row + 2] * rgb[2],
  );
  return Color.from(
    alpha: c.a,
    red: channel(0),
    green: channel(3),
    blue: channel(6),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader(
      'Cairo',
    )..addFont(rootBundle.load('assets/fonts/Cairo.ttf'))).load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  test('action states and semantic status pairs stay readable', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      for (final style in [
        theme.filledButtonTheme.style!,
        theme.elevatedButtonTheme.style!,
      ]) {
        for (final states in <Set<WidgetState>>[
          {},
          {WidgetState.hovered},
          {WidgetState.pressed},
          {WidgetState.focused},
          {WidgetState.disabled},
        ]) {
          final bg = style.backgroundColor!.resolve(states)!;
          final fg = style.foregroundColor!.resolve(states)!;
          expect(
            contrast(bg, fg),
            greaterThanOrEqualTo(4.5),
            reason: '$states ${theme.brightness}',
          );
          if (!states.contains(WidgetState.disabled)) {
            expect(
              contrast(bg, theme.colorScheme.surface),
              greaterThanOrEqualTo(3),
            );
          }
        }
      }
      for (final color in [
        AppColors.statusDelivered,
        AppColors.statusNew,
        AppColors.statusCancelled,
        AppColors.primary,
      ]) {
        final palette = AppColors.statusPalette(color, theme.brightness);
        expect(
          contrast(palette.foreground, palette.background),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrast(palette.border, palette.background),
          greaterThanOrEqualTo(3),
        );
        expect(
          contrast(palette.icon, palette.background),
          greaterThanOrEqualTo(3),
        );
        for (final entry in simulations.entries) {
          expect(
            contrast(
              simulate(palette.foreground, entry.value),
              simulate(palette.background, entry.value),
            ),
            greaterThanOrEqualTo(4.5),
            reason: '${entry.key} ${theme.brightness}',
          );
        }
      }
    }
  });

  for (final dark in [false, true]) {
    for (final simulation in simulations.entries) {
      testWidgets('status review ${dark ? 'dark' : 'light'} ${simulation.key}', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(960, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final theme = dark ? AppTheme.dark() : AppTheme.light();
        Color color(Color c) => simulate(c, simulation.value);
        final labels = [
          'Available / متاح',
          'Low stock / مخزون منخفض',
          'Expired / منتهي',
          'Pending sync / قيد المزامنة',
        ];
        final icons = [
          Icons.check_circle_rounded,
          Icons.warning_amber_rounded,
          Icons.block_rounded,
          Icons.sync_rounded,
        ];
        final statuses = [
          AppColors.statusDelivered,
          AppColors.statusNew,
          AppColors.statusCancelled,
          AppColors.primary,
        ];
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: RepaintBoundary(
              key: boundary,
              child: Scaffold(
                backgroundColor: color(theme.scaffoldBackgroundColor),
                body: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Clear blue · ${dark ? 'Dark' : 'Light'} · ${simulation.key}',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: color(theme.colorScheme.onSurface),
                        ),
                      ),
                      const SizedBox(height: 24),
                      for (var i = 0; i < statuses.length; i++) ...[
                        Builder(
                          builder: (context) {
                            final p = AppColors.statusPalette(
                              statuses[i],
                              theme.brightness,
                            );
                            return Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: color(p.background),
                                border: Border.all(color: color(p.border)),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: [
                                  Icon(icons[i], color: color(p.icon)),
                                  const SizedBox(width: 16),
                                  Text(
                                    labels[i],
                                    style: TextStyle(
                                      fontFamily: 'Cairo',
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                      color: color(p.foreground),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 16),
                      ],
                      Text(
                        'Statuses retain labels and distinct icons when hue is unavailable.',
                        style: TextStyle(
                          color: color(theme.colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byIcon(Icons.block_rounded), findsOneWidget);
        expect(find.text(labels[2]), findsOneWidget);
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory(
            'build/review/clear-blue/after',
          ).create(recursive: true);
          await File(
            'build/review/clear-blue/after/status-${dark ? 'dark' : 'light'}-${simulation.key}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      });
    }
  }
}
