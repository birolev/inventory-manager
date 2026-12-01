import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:yoaron_app/models/batch_image_queue.dart';
import 'package:yoaron_app/screens/inventory_intake_screen.dart';
import 'package:yoaron_app/screens/main_shell.dart';
import 'package:yoaron_app/screens/sales_dashboard_screen.dart';
import 'package:yoaron_app/screens/sales_screen.dart';
import 'package:yoaron_app/theme/app_theme.dart';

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

QueueItem _readyQueueItem({
  Map<String, dynamic>? aiResult,
  bool failedAfterRetries = false,
}) {
  final file = XFile.fromData(
    _validPngBytes,
    name: 'test.png',
    mimeType: 'image/png',
  );
  final item = QueueItem(file)
    ..aiResult = aiResult ?? {}
    ..isReady = true
    ..failedAfterRetries = failedAfterRetries;
  return item;
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-anon-key',
    );
  });

  group('Batch 2.1: Theme consistency across all presets & light/dark modes', () {
    test('AppTheme defines segmentedButtonTheme for every preset and brightness', () {
      for (final preset in AppColorSchemePreset.values) {
        for (final brightness in Brightness.values) {
          final theme = AppTheme.build(preset: preset, brightness: brightness);
          expect(theme.segmentedButtonTheme.style, isNotNull);
        }
      }
    });

    testWidgets(
      'SalesDashboardScreen uses active dark palette inkMuted instead of light-only AppColors',
      (tester) async {
        final studioDark = AppTheme.dark(preset: AppColorSchemePreset.studio);
        final expectedMuted = AppPalette.studioDark.inkMuted;

        await tester.pumpWidget(
          MaterialApp(
            theme: studioDark,
            home: SalesDashboardScreen(
              fetchMonthSales: (_, _) async => const [],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final weekdayText = tester.widget<Text>(find.text('H'));
        expect(weekdayText.style?.color, expectedMuted);

        final emptyText = tester.widget<Text>(
          find.text('Ezen a napon nem volt rögzített eladás.'),
        );
        expect(emptyText.style?.color, expectedMuted);
      },
    );

    testWidgets(
      'SalesScreen checkout CTA uses dark-mode accessible onTertiary foreground color',
      (tester) async {
        final indigoDark = AppTheme.dark(preset: AppColorSchemePreset.indigo);

        await tester.pumpWidget(
          MaterialApp(
            theme: indigoDark,
            home: const SalesScreen(
              initialItems: [
                {
                  'id': 'item-1',
                  'name': 'Wool Coat',
                  'category': 'kabát',
                  'price_est': 15000,
                  'location': 'Csengery',
                },
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Tovább a véglegesítéshez'));
        await tester.pumpAndSettle();

        final submitBtn = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Eladás rögzítése'),
        );
        expect(
          submitBtn.style?.foregroundColor?.resolve({}),
          indigoDark.colorScheme.onTertiary,
        );
      },
    );
  });

  group('Batch 2.2: Desktop/tablet/mobile account navigation breakpoints', () {
    testWidgets(
      'shows exactly one Fiók action on mobile, tablet, and desktop viewports',
      (tester) async {
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        tester.view.devicePixelRatio = 1.0;

        // Mobile (< 760): NavigationBar + AppBar Fiók button (1 total)
        tester.view.physicalSize = const Size(430, 932);
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.light(), home: const MainShell()),
        );
        await tester.pump();
        expect(find.byType(NavigationBar), findsOneWidget);
        expect(find.byIcon(Icons.person_outline), findsOneWidget);

        // Tablet (760..1099): compact NavigationRail has Fiók; AppBar must NOT duplicate it
        tester.view.physicalSize = const Size(900, 800);
        await tester.pump();
        expect(find.byType(NavigationRail), findsOneWidget);
        expect(find.byIcon(Icons.person_outline), findsOneWidget);

        // Desktop (>= 1100): extended NavigationRail has Fiók; AppBar must NOT duplicate it
        tester.view.physicalSize = const Size(1280, 900);
        await tester.pump();
        expect(find.byType(NavigationRail), findsOneWidget);
        expect(find.byIcon(Icons.person_outline), findsOneWidget);
      },
    );
  });

  group('Batch 2.3: Inventory intake validation, AI warning, cancel reset, and desktop layout', () {
    testWidgets(
      'shows persistent inline AI failure warning, validates name/price, parses space-grouped price, and lays out side-by-side on desktop',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final uploadedPayloads = <Map<String, dynamic>>[];
        final queue = BatchImageQueue([
          _readyQueueItem(failedAfterRetries: true),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: InventoryScreen(
              initialQueue: queue,
              onUploadItem: (payload) async {
                uploadedPayloads.add(payload);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Persistent inline AI failure warning is visible inside the form card.
        expect(
          find.byKey(const ValueKey('intake-ai-failed-banner')),
          findsOneWidget,
        );

        // Desktop side-by-side layout: photo preview is to the left of the form card.
        final previewRect = tester.getRect(
          find.byKey(const ValueKey('intake-photo-preview')),
        );
        final formRect = tester.getRect(
          find.byKey(const ValueKey('intake-form-card')),
        );
        expect(previewRect.right, lessThanOrEqualTo(formRect.left + 1));

        // Empty name & invalid price are rejected before uploading.
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Ár'),
          'nem-szám',
        );
        final saveBtn = find.widgetWithText(FilledButton, 'Mentés a készletbe');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(uploadedPayloads, isEmpty);
        expect(find.text('Add meg a termék nevét'), findsOneWidget);
        expect(find.text('Adj meg érvényes árat'), findsOneWidget);

        // Valid name + Hungarian space-grouped price uploads cleanly.
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Termék neve'),
          'Vintage Levi\'s Dzseki',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Ár'),
          '14 500',
        );
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(uploadedPayloads.length, 1);
        expect(uploadedPayloads.first['name'], 'Vintage Levi\'s Dzseki');
        expect(uploadedPayloads.first['price_est'], 14500.0);
      },
    );

    testWidgets(
      'cancelling batch clears all controllers and narrow mobile dropdowns do not overflow',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final queue = BatchImageQueue([
          _readyQueueItem(
            aiResult: {
              'name': 'Teszt Póló',
              'brand': 'Nike',
              'price': 5000,
              'color': 'fekete',
              'pattern': 'csíkos',
              'size': 'M',
              'condition': 'újszerű',
              'category': 'Póló',
              'gender': 'férfi',
            },
          ),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: InventoryScreen(initialQueue: queue),
          ),
        );
        await tester.pumpAndSettle();

        // Narrow 320px viewport renders all dropdowns without overflow.
        expect(tester.takeException(), isNull);
        expect(find.text('fekete'), findsOneWidget);
        expect(find.text('csíkos'), findsOneWidget);

        // Cancel entire batch -> returns to initial picker state.
        await tester.tap(find.text('Megszakítás'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Megszakítás'));
        await tester.pumpAndSettle();

        expect(find.text('Új ruhák felvétele'), findsOneWidget);
      },
    );
  });
}
