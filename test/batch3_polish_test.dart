import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yoaron_app/screens/sales_dashboard_screen.dart';
import 'package:yoaron_app/screens/sales_screen.dart';
import 'package:yoaron_app/theme/app_theme.dart';
import 'package:yoaron_app/widgets/cached_remote_image.dart';

final Uint8List _validPngBytes = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

void main() {
  group('Batch 3: Shared image dialog, calendar Today jump, and equal-height cards', () {
    testWidgets(
      'showFullScreenImageDialog displays zoomable image and closes cleanly',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => showFullScreenImageDialog(
                      context,
                      bytes: _validPngBytes,
                    ),
                    child: const Text('Megnyitás'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Megnyitás'));
        await tester.pumpAndSettle();

        final viewer = tester.widget<InteractiveViewer>(
          find.byType(InteractiveViewer),
        );
        expect(viewer.minScale, 0.5);
        expect(viewer.maxScale, 4.0);

        await tester.tap(find.byTooltip('Bezárás'));
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsNothing);
      },
    );

    testWidgets(
      'SalesDashboardScreen shows Ma button when viewing another month and jumps back to today',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: SalesDashboardScreen(
              fetchMonthSales: (_, _) async => const [],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially on today -> Ma button is hidden.
        expect(find.widgetWithText(TextButton, 'Ma'), findsNothing);

        // Navigate to previous month -> Ma button appears.
        await tester.tap(find.byTooltip('Előző hónap'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextButton, 'Ma'), findsOneWidget);

        // Tap Ma -> jumps back to today and hides Ma button.
        await tester.tap(find.widgetWithText(TextButton, 'Ma'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextButton, 'Ma'), findsNothing);
      },
    );

    testWidgets(
      'SalesDashboardScreen selected calendar day uses theme onSecondary foreground across all presets and brightness modes',
      (tester) async {
        final now = DateTime.now();
        final todayIso = DateTime(
          now.year,
          now.month,
          now.day,
          12,
        ).toUtc().toIso8601String();
        final todaySales = [
          {
            'id': 'sale-1',
            'payment_method': 'cash',
            'location': 'Csengery',
            'sold_at': todayIso,
            'sale_items': [
              {
                'id': 'si-1',
                'item_name': 'Jacket',
                'actual_price': 15000,
              },
            ],
          },
        ];

        for (final preset in AppColorSchemePreset.values) {
          for (final brightness in Brightness.values) {
            final theme = AppTheme.build(preset: preset, brightness: brightness);
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: SalesDashboardScreen(
                  fetchMonthSales: (_, _) async => todaySales,
                ),
              ),
            );
            await tester.pumpAndSettle();

            final expectedOnAccent = theme.colorScheme.onSecondary;
            final calendarGrid = find.byType(GridView);
            final dayText = tester.widget<Text>(
              find.descendant(
                of: calendarGrid,
                matching: find.text('${now.day}'),
              ),
            );
            expect(
              dayText.style?.color,
              expectedOnAccent,
              reason: 'Selected day number color mismatch for $preset/$brightness',
            );

            final revenueText = tester.widget<Text>(
              find.descendant(
                of: calendarGrid,
                matching: find.text('15e'),
              ),
            );
            expect(
              revenueText.style?.color,
              expectedOnAccent.withValues(alpha: 0.92),
              reason: 'Selected day revenue color mismatch for $preset/$brightness',
            );
          }
        }
      },
    );

    testWidgets(
      'SalesScreen quick-action cards keep equal height on narrow mobile screens',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.light(), home: const SalesScreen()),
        );
        await tester.pumpAndSettle();

        final leftCard = tester.getRect(
          find.ancestor(
            of: find.text('Keresés készletben'),
            matching: find.byType(Card),
          ),
        );
        final rightCard = tester.getRect(
          find.ancestor(
            of: find.text('Egyedi tétel'),
            matching: find.byType(Card),
          ),
        );
        expect(leftCard.height, closeTo(rightCard.height, 0.5));
      },
    );
  });
}
