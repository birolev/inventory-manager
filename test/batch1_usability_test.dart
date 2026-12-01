import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yoaron_app/controllers/inventory_search_controller.dart';
import 'package:yoaron_app/screens/inventory_list_screen.dart';
import 'package:yoaron_app/screens/sales_screen.dart';
import 'package:yoaron_app/services/image_inventory_search.dart';
import 'package:yoaron_app/services/inventory_search.dart';
import 'package:yoaron_app/theme/app_theme.dart';
import 'package:yoaron_app/widgets/inventory_search_view.dart';

class _Batch1Gateway implements InventorySearchGateway {
  final List<InventorySearchCriteria> criteriaCalls = [];
  List<Map<String, dynamic>> matches = [
    {
      'id': 'item-1',
      'name': 'Vintage Jacket',
      'brand': 'Carhartt',
      'category': 'dzseki',
      'gender': 'férfi',
      'price_est': 10000,
      'size': 'L',
      'color': 'barna',
      'pattern': 'sima',
      'condition': 'jó',
      'location': 'Csengery',
      'is_sold': false,
    },
  ];

  @override
  Future<ImageInventorySearchResult> searchByImage({
    required Uint8List imageBytes,
    required String mimeType,
    required InventorySearchCriteria criteria,
    required ImageSearchMode mode,
    required InventorySortOption sortOption,
  }) async {
    return ImageInventorySearchResult(
      aiCriteria: null,
      criteria: criteria,
      matches: matches,
      usedFallback: false,
      embedding: const [0.1, 0.2],
      resolvedMode: mode,
    );
  }

  @override
  Future<ImageInventorySearchResult> searchByExistingEmbedding({
    required List<num> embedding,
    required InventorySearchCriteria criteria,
    required InventorySortOption sortOption,
  }) async {
    criteriaCalls.add(criteria);
    return ImageInventorySearchResult(
      aiCriteria: null,
      criteria: criteria,
      matches: matches,
      usedFallback: false,
      embedding: embedding,
      resolvedMode: ImageSearchMode.embedded,
    );
  }

  @override
  Future<ImageInventorySearchResult> searchByCriteria({
    required InventorySearchCriteria criteria,
    required InventorySortOption sortOption,
    bool allowFallback = true,
  }) async {
    criteriaCalls.add(criteria);
    return ImageInventorySearchResult(
      aiCriteria: null,
      criteria: criteria,
      matches: matches,
      usedFallback: false,
    );
  }
}

Widget _themed(Widget home) => MaterialApp(theme: AppTheme.light(), home: home);

void main() {
  group('Batch 1.1: Vector search server-side text filtering', () {
    test(
      'searchByExistingEmbedding queries p_name and p_brand in parallel, merges, deduplicates, and preserves sort',
      () async {
        final rpcCalls = <Map<String, dynamic>>[];

        final result = await ImageInventorySearch.searchByExistingEmbedding(
          embedding: const [0.1, 0.2, 0.3],
          criteria: const InventorySearchCriteria(
            text: 'Carhartt',
            category: 'dzseki',
            onlyUnsold: true,
            maxResults: 100,
          ),
          sortOption: InventorySortOption.relevance,
          invokeRpc: (params) async {
            rpcCalls.add(Map<String, dynamic>.from(params));
            if (params['p_name'] == 'Carhartt') {
              return [
                {
                  'id': 'shared-1',
                  'name': 'Carhartt Work Jacket',
                  'brand': 'Carhartt',
                  'similarity': 0.91,
                  'price_est': 14000,
                },
                {
                  'id': 'name-only',
                  'name': 'Carhartt Style Coat',
                  'brand': 'Other',
                  'similarity': 0.72,
                  'price_est': 9000,
                },
              ];
            }
            if (params['p_brand'] == 'Carhartt') {
              return [
                {
                  'id': 'shared-1',
                  'name': 'Carhartt Work Jacket',
                  'brand': 'Carhartt',
                  'similarity': 0.91,
                  'price_est': 14000,
                },
                {
                  'id': 'brand-only',
                  'name': 'Detroit Chore Coat',
                  'brand': 'Carhartt',
                  'similarity': 0.85,
                  'price_est': 16000,
                },
              ];
            }
            return [];
          },
        );

        expect(rpcCalls.length, 2);
        expect(rpcCalls.any((p) => p['p_name'] == 'Carhartt' && p['p_brand'] == null), isTrue);
        expect(rpcCalls.any((p) => p['p_brand'] == 'Carhartt' && p['p_name'] == null), isTrue);
        expect(rpcCalls.every((p) => p['p_category'] == 'dzseki'), isTrue);
        expect(result.matches.map((m) => m['id']).toList(), [
          'shared-1',
          'brand-only',
          'name-only',
        ]);
      },
    );

    test(
      'searchByExistingEmbedding respects explicit name/brand alongside text and throws on partial RPC failure',
      () async {
        // Explicit brand + text: only items matching BOTH explicit brand and (name or brand matching text).
        final filtered = await ImageInventorySearch.searchByExistingEmbedding(
          embedding: const [0.1, 0.2],
          criteria: const InventorySearchCriteria(
            text: 'fleece',
            brand: 'Nike',
            onlyUnsold: true,
          ),
          invokeRpc: (params) async {
            if (params['p_name'] == 'fleece') {
              expect(params['p_brand'], 'Nike');
              return [
                {
                  'id': 'ok-1',
                  'name': 'Tech Fleece',
                  'brand': 'Nike',
                  'similarity': 0.9,
                },
              ];
            }
            if (params['p_brand'] == 'fleece') {
              return [
                {
                  'id': 'wrong-brand',
                  'name': 'Jacket',
                  'brand': 'FleeceCo',
                  'similarity': 0.95,
                },
              ];
            }
            return [];
          },
        );
        expect(filtered.matches.map((m) => m['id']).toList(), ['ok-1']);

        // Partial failure in one of the parallel RPC calls must throw, not return incomplete matches.
        await expectLater(
          ImageInventorySearch.searchByExistingEmbedding(
            embedding: const [0.1, 0.2],
            criteria: const InventorySearchCriteria(text: 'Nike'),
            invokeRpc: (params) async {
              if (params['p_brand'] == 'Nike') {
                throw Exception('RPC timeout');
              }
              return [
                {'id': 'partial-1', 'name': 'Nike Tee', 'similarity': 0.8},
              ];
            },
          ),
          throwsA(isA<Exception>()),
        );
      },
    );
  });

  group('Batch 1.2: Quick search debounce, clear, and visible filter badge', () {
    testWidgets(
      'debounces typing without premature chips, shows visible count badge after search, and clears via × and Backspace',
      (tester) async {
        final gateway = _Batch1Gateway();
        final controller = InventorySearchController(
          onlyUnsold: false,
          gateway: gateway,
        );
        addTearDown(controller.dispose);
        await controller.applyFiltersAndSearch();
        final initialCalls = gateway.criteriaCalls.length;

        await tester.pumpWidget(
          _themed(
            Scaffold(
              body: InventorySearchView(
                controller: controller,
                initiallyExpanded: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final quickSearch = find.byKey(const ValueKey('inventory-quick-search'));
        expect(quickSearch, findsOneWidget);
        expect(find.text('Rendezés'), findsOneWidget);

        // Type text: before 300ms debounce, no new search or premature chip/badge appears.
        await tester.enterText(quickSearch, 'Carhartt');
        await tester.pump(const Duration(milliseconds: 100));
        expect(gateway.criteriaCalls.length, initialCalls);
        expect(find.byType(Chip), findsNothing);
        expect(find.byKey(const ValueKey('active-filter-badge')), findsNothing);

        // After 300ms debounce, search runs and visible badge + chip appear in sync.
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(gateway.criteriaCalls.length, initialCalls + 1);
        expect(gateway.criteriaCalls.last.text, 'Carhartt');
        expect(find.byKey(const ValueKey('active-filter-badge')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('active-filter-badge')),
            matching: find.text('1'),
          ),
          findsOneWidget,
        );
        expect(find.byType(Chip), findsOneWidget);
        expect(find.byType(InputChip), findsNothing);

        // Verify the active filter chip and its delete button are not reported as disabled in semantics.
        final semanticsHandle = tester.ensureSemantics();
        final deleteButton = find.byTooltip('Keresés: Carhartt eltávolítása');
        expect(deleteButton, findsOneWidget);
        final deleteSemantics = tester.getSemantics(deleteButton);
        expect(
          deleteSemantics,
          matchesSemantics(
            isButton: true,
            isFocusable: true,
            hasTapAction: true,
            hasFocusAction: true,
          ),
        );
        semanticsHandle.dispose();

        // Clearing via the chip delete button removes the filter and chip.
        await tester.tap(deleteButton);
        await tester.pumpAndSettle();
        expect(gateway.criteriaCalls.last.text, '');
        expect(find.byType(Chip), findsNothing);
        expect(find.byKey(const ValueKey('active-filter-badge')), findsNothing);

        // Re-enter text, verify clearing via × button works too.
        await tester.enterText(quickSearch, 'Carhartt');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.byType(Chip), findsOneWidget);

        await tester.tap(find.byTooltip('Keresés törlése'));
        await tester.pumpAndSettle();
        expect(gateway.criteriaCalls.last.text, '');
        expect(find.byType(Chip), findsNothing);
        expect(find.byKey(const ValueKey('active-filter-badge')), findsNothing);

        // Type again + submit via keyboard action, then clear via Backspace (empty text).
        await tester.enterText(quickSearch, 'Vintage');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(gateway.criteriaCalls.last.text, 'Vintage');
        expect(find.byType(Chip), findsOneWidget);

        final callsBeforeBackspace = gateway.criteriaCalls.length;
        await tester.enterText(quickSearch, '');
        await tester.pumpAndSettle();
        expect(gateway.criteriaCalls.length, callsBeforeBackspace + 1);
        expect(gateway.criteriaCalls.last.text, '');
        expect(find.byType(Chip), findsNothing);
      },
    );
  });

  group('Batch 1.3: Inventory edit sheet validation, error handling, and mid-save safety', () {
    testWidgets(
      'validates empty name and invalid price, parses Hungarian space-grouped price, and preserves form on error',
      (tester) async {
        final gateway = _Batch1Gateway();
        final savedPayloads = <Map<String, dynamic>>[];
        var shouldFailSave = true;

        await tester.pumpWidget(
          _themed(
            InventoryListScreen(
              searchGateway: gateway,
              checkMissingEmbeddings: false,
              onUpdateItem: (id, updates) async {
                if (shouldFailSave) {
                  throw Exception('Hálózati hiba');
                }
                savedPayloads.add(updates);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Vintage Jacket'));
        await tester.pumpAndSettle();
        expect(find.text('Termék szerkesztése'), findsOneWidget);

        await tester.enterText(
          find.widgetWithText(TextFormField, 'Vintage Jacket'),
          '   ',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, '10000'),
          'abc',
        );
        final saveBtn = find.widgetWithText(FilledButton, 'Mentés');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(savedPayloads, isEmpty);
        expect(find.text('Add meg a termék nevét'), findsOneWidget);
        expect(find.text('Adj meg érvényes árat'), findsOneWidget);

        await tester.enterText(
          find.widgetWithText(TextFormField, '   '),
          'Vintage Work Jacket',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, 'abc'),
          '12 500',
        );

        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();
        expect(find.text('Termék szerkesztése'), findsOneWidget);
        expect(find.textContaining('Hálózati hiba'), findsOneWidget);
        expect(savedPayloads, isEmpty);

        shouldFailSave = false;
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(savedPayloads.length, 1);
        expect(savedPayloads.first['name'], 'Vintage Work Jacket');
        expect(savedPayloads.first['price_est'], 12500.0);
        expect(find.text('Termék szerkesztése'), findsNothing);
      },
    );

    testWidgets(
      'blocks dismissal and double-submit while saving and never pops parent screen',
      (tester) async {
        final gateway = _Batch1Gateway();
        final saveCompleter = Completer<void>();
        var saveCalls = 0;

        await tester.pumpWidget(
          _themed(
            Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () {
                      Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => InventoryListScreen(
                            searchGateway: gateway,
                            checkMissingEmbeddings: false,
                            onUpdateItem: (id, updates) {
                              saveCalls++;
                              return saveCompleter.future;
                            },
                          ),
                        ),
                      );
                    },
                    child: const Text('Készlet megnyitása'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Készlet megnyitása'));
        await tester.pumpAndSettle();
        expect(find.text('Készlet'), findsOneWidget);

        await tester.tap(find.text('Vintage Jacket'));
        await tester.pumpAndSettle();
        expect(find.text('Termék szerkesztése'), findsOneWidget);

        final saveBtn = find.widgetWithText(FilledButton, 'Mentés');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pump();

        // Double-tap while saving is ignored.
        await tester.tap(
          find.widgetWithText(FilledButton, 'Mentés…'),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(saveCalls, 1);

        // Attempt to dismiss sheet via maybePop while saving -> vetoed by PopScope.
        final sheetContext = tester.element(find.text('Termék szerkesztése'));
        await Navigator.maybePop(sheetContext);
        await tester.pump();
        expect(find.text('Termék szerkesztése'), findsOneWidget);

        // Complete save -> only the edit sheet closes; parent InventoryListScreen stays open.
        saveCompleter.complete();
        await tester.pumpAndSettle();
        expect(find.text('Termék szerkesztése'), findsNothing);
        expect(find.text('Készlet'), findsOneWidget);
        expect(find.text('Készlet megnyitása'), findsNothing);
      },
    );
  });

  group('Batch 1.4: Checkout UX and edge cases', () {
    testWidgets(
      'syncs manual discount, Hungarian space-grouped price, empty price clear, saving lock, and narrow keyboard footer',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final recordCompleter = Completer<void>();
        Map<String, dynamic>? recordedParams;

        await tester.pumpWidget(
          _themed(
            SalesScreen(
              initialItems: const [
                {
                  'id': 'item-1',
                  'name': 'Vintage Jacket',
                  'category': 'dzseki',
                  'price_est': 10000,
                  'location': 'Csengery',
                },
              ],
              onRecordSale: (params) {
                recordedParams = params;
                return recordCompleter.future;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Tovább a véglegesítéshez'));
        await tester.pumpAndSettle();

        // Enter Hungarian space-grouped price "8 000" -> discount becomes 20% and 20% chip is selected.
        final priceField = find.widgetWithText(TextField, 'Fizetendő ár');
        await tester.ensureVisible(priceField);
        await tester.enterText(priceField, '8 000');
        await tester.pumpAndSettle();
        expect(
          tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '20%')).selected,
          isTrue,
        );

        // Clearing Fizetendő ár resets discount to 0 and selects 0% chip consistently.
        await tester.enterText(priceField, '');
        await tester.pumpAndSettle();
        expect(
          tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '0%')).selected,
          isTrue,
        );

        // Tap 20% quick discount chip, BVS store, Kártya payment.
        final chip20 = find.widgetWithText(ChoiceChip, '20%');
        await tester.ensureVisible(chip20);
        await tester.tap(chip20);
        await tester.pumpAndSettle();

        final bvsSegment = find.text('BVS (Astoria)');
        await tester.ensureVisible(bvsSegment);
        await tester.tap(bvsSegment);
        await tester.pumpAndSettle();

        final cardSegment = find.text('Kártya');
        await tester.ensureVisible(cardSegment);
        await tester.tap(cardSegment);
        await tester.pumpAndSettle();

        // Simulate mobile keyboard open on 320x568 -> no overflow.
        tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Start recording sale -> inputs and item removal become disabled while saving.
        await tester.tap(find.widgetWithText(FilledButton, 'Eladás rögzítése'));
        await tester.pump();

        expect(
          tester.widget<TextField>(find.widgetWithText(TextField, 'Kedvezmény')).enabled,
          isFalse,
        );
        expect(
          tester.widget<TextField>(find.widgetWithText(TextField, 'Fizetendő ár')).enabled,
          isFalse,
        );
        expect(
          tester
              .widget<IconButton>(
                find.ancestor(
                  of: find.byIcon(Icons.close),
                  matching: find.byType(IconButton),
                ),
              )
              .onPressed,
          isNull,
        );

        recordCompleter.complete();
        await tester.pumpAndSettle();

        expect(recordedParams, isNotNull);
        expect(recordedParams!['p_location'], 'Astoria');
        expect(recordedParams!['p_payment_method'], 'card');
        final items = recordedParams!['p_items'] as List;
        expect((items.first as Map)['actual_price'], 8000.0);
      },
    );
  });
}
