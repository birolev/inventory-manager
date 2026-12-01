import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:yoaron_app/widgets/cached_remote_image.dart';

import '../theme/app_theme.dart';

enum SalesStoreFilter {
  all,
  yoaron,
  bvs;

  String get label => switch (this) {
    SalesStoreFilter.all => 'Összes',
    SalesStoreFilter.yoaron => 'Yoáron',
    SalesStoreFilter.bvs => 'BVS',
  };

  bool matches(Map<String, dynamic> sale) {
    final location = sale['location']?.toString();
    return switch (this) {
      SalesStoreFilter.all => true,
      SalesStoreFilter.yoaron => location == 'Csengery',
      SalesStoreFilter.bvs => location == 'Astoria',
    };
  }
}

class SalesDashboardScreen extends StatefulWidget {
  const SalesDashboardScreen({
    super.key,
    this.onOpenAccount,
    this.fetchMonthSales,
    this.refreshListenable,
    this.onInventoryChanged,
  });

  final VoidCallback? onOpenAccount;
  final Future<List<Map<String, dynamic>>> Function(
    DateTime start,
    DateTime end,
  )?
  fetchMonthSales;
  final ValueListenable<int>? refreshListenable;
  final VoidCallback? onInventoryChanged;

  @override
  State<SalesDashboardScreen> createState() => _SalesDashboardScreenState();
}

class _SalesDashboardScreenState extends State<SalesDashboardScreen> {
  static const _huMonths = [
    'Január',
    'Február',
    'Március',
    'Április',
    'Május',
    'Június',
    'Július',
    'Augusztus',
    'Szeptember',
    'Október',
    'November',
    'December',
  ];

  DateTime _displayedMonth = DateTime(
    DateTime.now().year,
    DateTime.now().month,
  );
  DateTime _selectedDate = DateTime.now();
  SalesStoreFilter _storeFilter = SalesStoreFilter.all;
  List<Map<String, dynamic>> _sales = [];
  bool _isLoading = true;
  bool _isSavingEdit = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.refreshListenable?.addListener(_onExternalRefresh);
    _loadMonth();
  }

  @override
  void didUpdateWidget(covariant SalesDashboardScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshListenable != widget.refreshListenable) {
      oldWidget.refreshListenable?.removeListener(_onExternalRefresh);
      widget.refreshListenable?.addListener(_onExternalRefresh);
    }
  }

  @override
  void dispose() {
    widget.refreshListenable?.removeListener(_onExternalRefresh);
    super.dispose();
  }

  void _onExternalRefresh() {
    if (mounted) _loadMonth();
  }

  Future<void> _loadMonth() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    final start = DateTime(_displayedMonth.year, _displayedMonth.month);
    final end = DateTime(_displayedMonth.year, _displayedMonth.month + 1);
    try {
      final loaded = widget.fetchMonthSales != null
          ? await widget.fetchMonthSales!(start, end)
          : (await Supabase.instance.client
                    .from('sales')
                    .select(
                      'id, sold_at, location, payment_method, notes, recorded_by_name, recorded_by_email, recorded_by, '
                      'sale_items(id, item_name, brand, category, size, gender, actual_price, inventory(image_url))',
                    )
                    .gte('sold_at', start.toUtc().toIso8601String())
                    .lt('sold_at', end.toUtc().toIso8601String())
                    .order('sold_at', ascending: false))
                .map((row) => Map<String, dynamic>.from(row))
                .toList();

      if (!mounted) return;
      setState(() {
        _sales = loaded;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _isLoading = false;
      });
    }
  }

  List<Map<String, dynamic>> get _filteredSales =>
      _sales.where(_storeFilter.matches).toList();

  void _changeMonth(int offset) {
    setState(() {
      _displayedMonth = DateTime(
        _displayedMonth.year,
        _displayedMonth.month + offset,
      );
      _selectedDate = DateTime(_displayedMonth.year, _displayedMonth.month, 1);
    });
    _loadMonth();
  }

  void _jumpToToday() {
    final now = DateTime.now();
    final sameMonth =
        _displayedMonth.year == now.year && _displayedMonth.month == now.month;
    setState(() {
      _selectedDate = now;
      _displayedMonth = DateTime(now.year, now.month);
    });
    if (!sameMonth) {
      _loadMonth();
    }
  }

  List<Map<String, dynamic>> _salesOn(DateTime date) =>
      _filteredSales.where((sale) {
        final soldAt = DateTime.parse(sale['sold_at'].toString()).toLocal();
        return soldAt.year == date.year &&
            soldAt.month == date.month &&
            soldAt.day == date.day;
      }).toList();

  List<dynamic> _itemsFor(Map<String, dynamic> sale) =>
      sale['sale_items'] as List<dynamic>? ?? const [];

  double _saleTotal(Map<String, dynamic> sale) => _itemsFor(
    sale,
  ).fold<double>(0, (sum, item) => sum + _asDouble(item['actual_price']));

  double _asDouble(dynamic value) => value is num
      ? value.toDouble()
      : double.tryParse(value?.toString() ?? '') ?? 0;

  String _money(double value) => AppFormat.forint(value);

  String _formatDateTime(DateTime value) {
    String twoDigits(int number) => number.toString().padLeft(2, '0');
    return '${value.year}.${twoDigits(value.month)}.${twoDigits(value.day)}. '
        '${twoDigits(value.hour)}:${twoDigits(value.minute)}';
  }

  String _formatMonthYear(DateTime date) =>
      '${date.year}. ${_huMonths[date.month - 1]}';

  String _formatDayHeading(DateTime date) =>
      '${date.year}. ${_huMonths[date.month - 1]} ${date.day}.';

  String _formatExportAmount(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(2);

  Future<void> _exportDailySales() async {
    final sales = _salesOn(_selectedDate)
      ..sort(
        (first, second) => DateTime.parse(
          first['sold_at'].toString(),
        ).compareTo(DateTime.parse(second['sold_at'].toString())),
      );
    if (sales.isEmpty) return;

    const monthNames = [
      'Jan',
      'Feb',
      'Már',
      'Ápr',
      'Máj',
      'Jún',
      'Júl',
      'Aug',
      'Szept',
      'Okt',
      'Nov',
      'Dec',
    ];
    String describeItem(dynamic value) {
      final item = Map<String, dynamic>.from(value as Map);
      final name = item['item_name']?.toString().trim() ?? '';
      final brand = item['brand']?.toString().trim() ?? '';
      if (brand.isEmpty || name.toLowerCase().contains(brand.toLowerCase())) {
        return name.isEmpty ? 'Termék' : name;
      }
      return name.isEmpty ? brand : '$brand $name';
    }

    final storeSuffix = _storeFilter == SalesStoreFilter.all
        ? ''
        : ' (${_storeFilter.label})';
    final lines = <String>[
      '${monthNames[_selectedDate.month - 1]} ${_selectedDate.day}.$storeSuffix',
    ];
    for (final sale in sales) {
      final itemNames = _itemsFor(sale).map(describeItem).join(', ');
      final payment = switch (sale['payment_method']) {
        'cash' => 'kp',
        'card' => 'kartya',
        'mixed' => 'cash+kartya',
        _ => sale['payment_method']?.toString() ?? '',
      };
      final notes = sale['notes']?.toString().trim() ?? '';
      lines.add(
        '$itemNames ${_formatExportAmount(_saleTotal(sale))} $payment'
        '${notes.isEmpty ? '' : ' — $notes'}',
      );
    }
    final log = lines.join('\n');

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Napi eladási napló'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(child: SelectableText(log)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Bezárás'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: log));
              if (dialogContext.mounted) Navigator.pop(dialogContext);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Napi napló a vágólapra másolva.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onTertiary,
                      ),
                    ),
                    backgroundColor: context.palette.olive,
                  ),
                );
              }
            },
            icon: const Icon(Icons.copy),
            label: const Text('Másolás'),
          ),
        ],
      ),
    );
  }

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> _daySummary(DateTime date) {
    final daySales = _salesOn(date);
    return {
      'count': daySales.length,
      'revenue': daySales.fold<double>(
        0,
        (sum, sale) => sum + _saleTotal(sale),
      ),
      'items': daySales.fold<int>(
        0,
        (sum, sale) => sum + _itemsFor(sale).length,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final monthSales = _filteredSales;
    final monthRevenue = monthSales.fold<double>(
      0,
      (sum, sale) => sum + _saleTotal(sale),
    );
    final monthItems = monthSales.fold<int>(
      0,
      (sum, sale) => sum + _itemsFor(sale).length,
    );
    final selectedSales = _salesOn(_selectedDate);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Eladási napló'),
        actions: [
          IconButton(
            tooltip: 'Frissítés',
            onPressed: _isLoading || _isSavingEdit ? null : _loadMonth,
            icon: const Icon(Icons.refresh),
          ),
          if (widget.onOpenAccount != null)
            IconButton(
              tooltip: 'Fiók',
              onPressed: widget.onOpenAccount,
              icon: const Icon(Icons.person_outline),
            ),
        ],
      ),
      body: _isLoading && _sales.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _sales.isEmpty
          ? _ErrorPanel(message: _error!, onRetry: _loadMonth)
          : RefreshIndicator(
              onRefresh: _loadMonth,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SegmentedButton<SalesStoreFilter>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: SalesStoreFilter.yoaron,
                        label: Text('Yoáron'),
                        icon: Icon(Icons.storefront_outlined, size: 18),
                      ),
                      ButtonSegment(
                        value: SalesStoreFilter.bvs,
                        label: Text('BVS'),
                        icon: Icon(Icons.store_outlined, size: 18),
                      ),
                      ButtonSegment(
                        value: SalesStoreFilter.all,
                        label: Text('Összes'),
                      ),
                    ],
                    selected: {_storeFilter},
                    onSelectionChanged: (selection) {
                      if (selection.isEmpty) return;
                      setState(() => _storeFilter = selection.first);
                    },
                  ),
                  const SizedBox(height: 14),
                  _MonthStats(
                    monthLabel: _formatMonthYear(_displayedMonth),
                    revenue: _money(monthRevenue),
                    saleCount: monthSales.length,
                    itemCount: monthItems,
                  ),
                  const SizedBox(height: 16),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _InlineError(message: _error!),
                    ),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final calendar = _CalendarPanel(
                        month: _displayedMonth,
                        monthTitle: _formatMonthYear(_displayedMonth),
                        selectedDate: _selectedDate,
                        dateKey: _dateKey,
                        summaryFor: _daySummary,
                        onPrevious: () => _changeMonth(-1),
                        onNext: () => _changeMonth(1),
                        onToday: _jumpToToday,
                        onSelect: (date) =>
                            setState(() => _selectedDate = date),
                      );
                      final log = _DailySalesPanel(
                        dateTitle: _formatDayHeading(_selectedDate),
                        sales: selectedSales,
                        itemsFor: _itemsFor,
                        saleTotal: _saleTotal,
                        money: _money,
                        onEdit: _editSale,
                        onDelete: _deleteSale,
                        onExport: _exportDailySales,
                      );

                      if (constraints.maxWidth >= 900) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 5, child: calendar),
                            const SizedBox(width: 16),
                            Expanded(flex: 4, child: log),
                          ],
                        );
                      }
                      return Column(
                        children: [calendar, const SizedBox(height: 16), log],
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
    );
  }

  Future<void> _editSale(Map<String, dynamic> sale) async {
    if (_isSavingEdit) return;
    final items = _itemsFor(
      sale,
    ).map((item) => Map<String, dynamic>.from(item as Map)).toList();
    if (items.isEmpty) return;

    final editItems = items
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final detailControllers = <dynamic, Map<String, TextEditingController>>{
      for (final item in editItems)
        item['id']: {
          'name': TextEditingController(
            text: item['item_name']?.toString() ?? '',
          ),
          'brand': TextEditingController(text: item['brand']?.toString() ?? ''),
          'category': TextEditingController(
            text: item['category']?.toString() ?? '',
          ),
          'size': TextEditingController(text: item['size']?.toString() ?? ''),
          'price': TextEditingController(
            text: _asDouble(item['actual_price']).toStringAsFixed(0),
          ),
        },
    };
    final notesController = TextEditingController(
      text: sale['notes']?.toString() ?? '',
    );
    var soldAt = DateTime.parse(sale['sold_at'].toString()).toLocal();
    var location = sale['location']?.toString() ?? 'Csengery';
    var paymentMethod = sale['payment_method']?.toString() ?? 'cash';
    String? validationError;

    Map<String, dynamic>? edit;
    try {
      edit = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Eladás szerkesztése'),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Az eltávolított tételek mentéskor visszakerülnek az eladatlan készletbe.',
                      style: TextStyle(
                        color: context.palette.inkMuted,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final item in editItems) ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item['item_name']?.toString() ?? 'Termék',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          IconButton(
                            tooltip: 'Tétel eltávolítása',
                            onPressed: editItems.length <= 1
                                ? null
                                : () => setDialogState(() {
                                    editItems.removeWhere(
                                      (entry) => entry['id'] == item['id'],
                                    );
                                  }),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                        ],
                      ),
                      TextField(
                        controller: detailControllers[item['id']]!['name'],
                        decoration: const InputDecoration(
                          labelText: 'Termék neve',
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller:
                                  detailControllers[item['id']]!['brand'],
                              decoration: const InputDecoration(
                                labelText: 'Márka',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller:
                                  detailControllers[item['id']]!['category'],
                              decoration: const InputDecoration(
                                labelText: 'Kategória',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller:
                                  detailControllers[item['id']]!['size'],
                              decoration: const InputDecoration(
                                labelText: 'Méret',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller:
                                  detailControllers[item['id']]!['price'],
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: const InputDecoration(
                                labelText: 'Eladási ár (Ft)',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 24),
                    ],
                    DropdownButtonFormField<String>(
                      key: ValueKey(location),
                      initialValue: location,
                      decoration: const InputDecoration(labelText: 'Üzlet'),
                      items: const ['Csengery', 'Astoria']
                          .map(
                            (value) => DropdownMenuItem(
                              value: value,
                              child: Text(
                                '${AppFormat.salesStoreLabel(value)} ($value)',
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setDialogState(() => location = value);
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      key: ValueKey(paymentMethod),
                      initialValue: paymentMethod,
                      decoration: const InputDecoration(
                        labelText: 'Fizetési mód',
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'cash',
                          child: Text('Készpénz'),
                        ),
                        DropdownMenuItem(value: 'card', child: Text('Kártya')),
                        DropdownMenuItem(
                          value: 'mixed',
                          child: Text('Készpénz + kártya'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setDialogState(() => paymentMethod = value);
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Eladás időpontja'),
                      subtitle: Text(_formatDateTime(soldAt)),
                      trailing: const Icon(Icons.edit_calendar_outlined),
                      onTap: () async {
                        final date = await showDatePicker(
                          context: dialogContext,
                          initialDate: soldAt,
                          firstDate: DateTime(2000),
                          lastDate: DateTime.now().add(
                            const Duration(days: 365),
                          ),
                        );
                        if (date == null || !dialogContext.mounted) return;
                        final time = await showTimePicker(
                          context: dialogContext,
                          initialTime: TimeOfDay.fromDateTime(soldAt),
                        );
                        if (time == null) return;
                        setDialogState(() {
                          soldAt = DateTime(
                            date.year,
                            date.month,
                            date.day,
                            time.hour,
                            time.minute,
                          );
                        });
                      },
                    ),
                    TextField(
                      controller: notesController,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        labelText: 'Megjegyzés',
                      ),
                    ),
                    if (validationError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        validationError!,
                        style: TextStyle(color: context.palette.brick),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Mégse'),
              ),
              FilledButton(
                onPressed: () {
                  final parsedPrices = editItems
                      .map(
                        (item) => double.tryParse(
                          detailControllers[item['id']]!['price']!.text
                              .trim()
                              .replaceAll(',', '.'),
                        ),
                      )
                      .toList();
                  final prices = parsedPrices.whereType<double>().toList();
                  if (prices.length != editItems.length ||
                      prices.any((price) => !price.isFinite || price < 0)) {
                    setDialogState(
                      () => validationError =
                          'Adj meg érvényes, nem negatív árat minden tételhez.',
                    );
                    return;
                  }
                  Navigator.pop(dialogContext, {
                    'location': location,
                    'payment_method': paymentMethod,
                    'sold_at': soldAt.toUtc().toIso8601String(),
                    'notes': notesController.text.trim(),
                    'items': [
                      for (var index = 0; index < editItems.length; index++)
                        {
                          'sale_item_id': editItems[index]['id'],
                          'actual_price': prices[index],
                          'item_name':
                              detailControllers[editItems[index]['id']]!['name']!
                                  .text
                                  .trim(),
                          'brand':
                              detailControllers[editItems[index]['id']]!['brand']!
                                  .text
                                  .trim(),
                          'category':
                              detailControllers[editItems[index]['id']]!['category']!
                                  .text
                                  .trim(),
                          'size':
                              detailControllers[editItems[index]['id']]!['size']!
                                  .text
                                  .trim(),
                        },
                    ],
                  });
                },
                style: FilledButton.styleFrom(
                  backgroundColor: context.palette.olive,
                  foregroundColor: Theme.of(context).colorScheme.onTertiary,
                ),
                child: const Text('Mentés'),
              ),
            ],
          ),
        ),
      );
    } finally {
      for (final controllers in detailControllers.values) {
        for (final controller in controllers.values) {
          controller.dispose();
        }
      }
      notesController.dispose();
    }

    if (edit == null || !mounted) return;
    setState(() => _isSavingEdit = true);
    try {
      await Supabase.instance.client.rpc(
        'update_sale',
        params: {
          'p_sale_id': sale['id'],
          'p_sold_at': edit['sold_at'],
          'p_location': edit['location'],
          'p_payment_method': edit['payment_method'],
          'p_notes': edit['notes'],
          'p_items': edit['items'],
        },
      );
      if (!mounted) return;
      final editedDate = DateTime.parse(edit['sold_at'] as String).toLocal();
      setState(() {
        _selectedDate = editedDate;
        _displayedMonth = DateTime(editedDate.year, editedDate.month);
        _isSavingEdit = false;
      });
      widget.onInventoryChanged?.call();
      await _loadMonth();
    } catch (error) {
      if (!mounted) return;
      setState(() => _isSavingEdit = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Nem sikerült módosítani az eladást: $error',
            style: TextStyle(color: Theme.of(context).colorScheme.onError),
          ),
          backgroundColor: context.palette.brick,
        ),
      );
    }
  }

  Future<void> _deleteSale(Map<String, dynamic> sale) async {
    if (_isSavingEdit) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Eladás törlése?'),
        content: const Text(
          'Ez törli az eladási bejegyzést, és a tételek visszakerülnek az eladatlan készletbe.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Mégse'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: context.palette.brick,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Törlés'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isSavingEdit = true);
    try {
      await Supabase.instance.client.rpc(
        'delete_sale',
        params: {'p_sale_id': sale['id']},
      );
      if (!mounted) return;
      setState(() => _isSavingEdit = false);
      widget.onInventoryChanged?.call();
      await _loadMonth();
    } catch (error) {
      if (!mounted) return;
      setState(() => _isSavingEdit = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Nem sikerült törölni az eladást: $error',
            style: TextStyle(color: Theme.of(context).colorScheme.onError),
          ),
          backgroundColor: context.palette.brick,
        ),
      );
    }
  }
}

class _MonthStats extends StatelessWidget {
  const _MonthStats({
    required this.monthLabel,
    required this.revenue,
    required this.saleCount,
    required this.itemCount,
  });

  final String monthLabel;
  final String revenue;
  final int saleCount;
  final int itemCount;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        final cards = [
          _StatCard(
            label: '$monthLabel bevétel',
            value: revenue,
            icon: Icons.payments_outlined,
            accentColor: p.olive,
            tintColor: p.oliveSoft,
          ),
          _StatCard(
            label: 'Eladások',
            value: '$saleCount db',
            icon: Icons.receipt_long_outlined,
            accentColor: p.accent,
            tintColor: p.accentSoft,
          ),
          _StatCard(
            label: 'Eladott ruhák',
            value: '$itemCount db',
            icon: Icons.checkroom_outlined,
            accentColor: p.ink,
            tintColor: p.surfaceMuted,
          ),
        ];

        if (compact) {
          return Column(
            children: [
              cards[0],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: cards[1]),
                  const SizedBox(width: 10),
                  Expanded(child: cards[2]),
                ],
              ),
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: cards[0]),
            const SizedBox(width: 12),
            Expanded(child: cards[1]),
            const SizedBox(width: 12),
            Expanded(child: cards[2]),
          ],
        );
      },
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.accentColor,
    required this.tintColor,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color accentColor;
  final Color tintColor;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: tintColor,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, color: accentColor, size: 21),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CalendarPanel extends StatelessWidget {
  const _CalendarPanel({
    required this.month,
    required this.monthTitle,
    required this.selectedDate,
    required this.dateKey,
    required this.summaryFor,
    required this.onPrevious,
    required this.onNext,
    required this.onToday,
    required this.onSelect,
  });

  final DateTime month;
  final String monthTitle;
  final DateTime selectedDate;
  final String Function(DateTime) dateKey;
  final Map<String, dynamic> Function(DateTime) summaryFor;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onToday;
  final ValueChanged<DateTime> onSelect;

  String _compactRevenue(double value) {
    if (value >= 1000) {
      final thousands = value / 1000;
      final formatted = thousands == thousands.roundToDouble()
          ? thousands.toStringAsFixed(0)
          : thousands.toStringAsFixed(1);
      return '${formatted}e';
    }
    return '${value.round()}';
  }

  @override
  Widget build(BuildContext context) {
    final daysInMonth = DateUtils.getDaysInMonth(month.year, month.month);
    final offset = DateTime(month.year, month.month, 1).weekday - 1;

    final now = DateTime.now();
    final isViewingToday =
        dateKey(selectedDate) == dateKey(now) &&
        month.year == now.year &&
        month.month == now.month;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Előző hónap',
                  onPressed: onPrevious,
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: Text(
                    monthTitle,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (!isViewingToday)
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: onToday,
                    child: const Text('Ma'),
                  ),
                IconButton(
                  tooltip: 'Következő hónap',
                  onPressed: onNext,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: ['H', 'K', 'Sze', 'Cs', 'P', 'Szo', 'V']
                  .map(
                    (day) => Expanded(
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text(
                            day,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: context.palette.inkMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: 42,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 7,
                mainAxisSpacing: 5,
                crossAxisSpacing: 5,
                childAspectRatio: 0.92,
              ),
              itemBuilder: (context, index) {
                final day = index - offset + 1;
                if (day < 1 || day > daysInMonth) return const SizedBox();

                final p = context.palette;
                final date = DateTime(month.year, month.month, day);
                final summary = summaryFor(date);
                final saleCount = summary['count'] as int;
                final revenue = (summary['revenue'] as num).toDouble();
                final selected = dateKey(date) == dateKey(selectedDate);
                final today = dateKey(date) == dateKey(DateTime.now());
                final background = selected
                    ? p.accent
                    : saleCount > 0
                    ? p.accentSoft
                    : Colors.transparent;
                final onAccent = Theme.of(context).colorScheme.onSecondary;
                final foreground = selected ? onAccent : p.ink;

                return Material(
                  color: background,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => onSelect(date),
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: today && !selected
                            ? Border.all(color: p.accent, width: 1.4)
                            : null,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '$day',
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 13,
                              color: foreground,
                              fontWeight: selected || saleCount > 0
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                            ),
                          ),
                          if (saleCount > 0) ...[
                            const SizedBox(height: 1),
                            Text(
                              _compactRevenue(revenue),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: selected
                                    ? onAccent.withValues(alpha: 0.92)
                                    : p.accent,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DailySalesPanel extends StatelessWidget {
  const _DailySalesPanel({
    required this.dateTitle,
    required this.sales,
    required this.itemsFor,
    required this.saleTotal,
    required this.money,
    required this.onEdit,
    required this.onDelete,
    required this.onExport,
  });

  final String dateTitle;
  final List<Map<String, dynamic>> sales;
  final List<dynamic> Function(Map<String, dynamic>) itemsFor;
  final double Function(Map<String, dynamic>) saleTotal;
  final String Function(double) money;
  final ValueChanged<Map<String, dynamic>> onEdit;
  final ValueChanged<Map<String, dynamic>> onDelete;
  final VoidCallback onExport;

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    final dayRevenue = sales.fold<double>(
      0,
      (sum, sale) => sum + saleTotal(sale),
    );
    final dayItemCount = sales.fold<int>(
      0,
      (sum, sale) => sum + itemsFor(sale).length,
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    dateTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                TextButton.icon(
                  onPressed: sales.isEmpty ? null : onExport,
                  icon: const Icon(Icons.ios_share, size: 18),
                  label: const Text('Export'),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              '${money(dayRevenue)} · ${sales.length} eladás · $dayItemCount termék',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const Divider(height: 22),
            if (sales.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Text(
                  'Ezen a napon nem volt rögzített eladás.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.palette.inkMuted),
                ),
              )
            else
              ...sales.map((sale) {
                final soldAt = DateTime.parse(
                  sale['sold_at'].toString(),
                ).toLocal();
                final recorderName = sale['recorded_by_name']?.toString();
                final recorderEmail = sale['recorded_by_email']?.toString();
                final recorder = (recorderName?.isNotEmpty ?? false)
                    ? recorderName!
                    : recorderEmail ??
                          sale['recorded_by']?.toString() ??
                          'Ismeretlen';
                final items = itemsFor(sale);
                final paymentLabel = AppFormat.paymentMethod(
                  sale['payment_method']?.toString(),
                );

                return ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  childrenPadding: const EdgeInsets.only(bottom: 10),
                  leading: CircleAvatar(
                    backgroundColor: context.palette.surfaceMuted,
                    foregroundColor: context.palette.ink,
                    child: const Icon(Icons.receipt_long_outlined, size: 20),
                  ),
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          localizations.formatTimeOfDay(
                            TimeOfDay.fromDateTime(soldAt),
                            alwaysUse24HourFormat: true,
                          ),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        money(saleTotal(sale)),
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: context.palette.olive,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  subtitle: Text(
                    '${AppFormat.salesStoreLabel(sale['location']?.toString())} · $paymentLabel · $recorder',
                    style: TextStyle(
                      fontSize: 12,
                      color: context.palette.inkMuted,
                    ),
                  ),
                  children: [
                    Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        spacing: 8,
                        children: [
                          TextButton.icon(
                            onPressed: () => onEdit(sale),
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            label: const Text('Szerkesztés'),
                          ),
                          TextButton.icon(
                            onPressed: () => onDelete(sale),
                            icon: Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: context.palette.brick,
                            ),
                            label: Text(
                              'Törlés',
                              style: TextStyle(color: context.palette.brick),
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (final item in items)
                      ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.only(left: 8),
                        leading: _saleItemThumbnail(context, item),
                        onTap: _saleItemImageUrl(item) == null
                            ? null
                            : () => _showSaleItemImage(context, item),
                        title: Text(
                          item['item_name']?.toString() ?? 'Termék',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          [
                                item['brand']?.toString(),
                                item['category']?.toString(),
                                item['size']?.toString(),
                                money(_readPrice(item['actual_price'])),
                              ]
                              .whereType<String>()
                              .where((value) => value.isNotEmpty)
                              .join(' · '),
                        ),
                      ),
                    if ((sale['notes']?.toString() ?? '').trim().isNotEmpty)
                      ListTile(
                        dense: true,
                        leading: Icon(
                          Icons.notes,
                          color: context.palette.inkMuted,
                        ),
                        title: Text(sale['notes'].toString()),
                      ),
                  ],
                );
              }),
          ],
        ),
      ),
    );
  }

  double _readPrice(dynamic value) => value is num
      ? value.toDouble()
      : double.tryParse(value?.toString() ?? '') ?? 0;

  String? _saleItemImageUrl(dynamic value) {
    if (value is! Map) return null;
    final inventory = value['inventory'];
    if (inventory is! Map) return null;
    final url = inventory['image_url']?.toString().trim();
    return url == null || url.isEmpty ? null : url;
  }

  Widget _saleItemThumbnail(BuildContext context, dynamic item) {
    final p = context.palette;
    final imageUrl = _saleItemImageUrl(item);
    if (imageUrl == null) {
      return Container(
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          color: p.surfaceMuted,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(
          Icons.checkroom_outlined,
          size: 20,
          color: p.inkMuted,
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: CachedRemoteImage(
        imageUrl,
        width: 46,
        height: 46,
        fit: BoxFit.cover,
        thumbnail: true,
        errorBuilder: (context, error, stackTrace) => const SizedBox(
          width: 46,
          height: 46,
          child: Icon(Icons.broken_image_outlined),
        ),
      ),
    );
  }

  void _showSaleItemImage(BuildContext context, dynamic item) {
    final imageUrl = _saleItemImageUrl(item);
    if (imageUrl == null) return;
    showFullScreenImageDialog(context, imageUrl: imageUrl);
  }
}

class _ErrorPanel extends StatelessWidget {
  const _ErrorPanel({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline, size: 42, color: context.palette.brick),
          const SizedBox(height: 12),
          const Text(
            'Nem sikerült betölteni az eladási naplót.',
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 14),
          FilledButton(onPressed: onRetry, child: const Text('Újrapróbálás')),
        ],
      ),
    ),
  );
}

class _InlineError extends StatelessWidget {
  const _InlineError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Material(
      color: p.brickSoft,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(message, style: TextStyle(color: p.brick)),
      ),
    );
  }
}
