import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:yoaron_app/constants/categories.dart';
import 'package:yoaron_app/models/batch_image_queue.dart';

import '../services/inventory_search.dart';
import '../theme/app_theme.dart';
import '../widgets/cached_remote_image.dart';

class InventoryScreen extends StatefulWidget {
  const InventoryScreen({
    super.key,
    this.onOpenAccount,
    this.onInventoryChanged,
    this.initialQueue,
    this.onUploadItem,
  });

  final VoidCallback? onOpenAccount;
  final VoidCallback? onInventoryChanged;
  final BatchImageQueue? initialQueue;
  final Future<void> Function(Map<String, dynamic> payload)? onUploadItem;

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen> {
  final _formKey = GlobalKey<FormState>();
  BatchImageQueue? _queue;
  final ImagePicker _picker = ImagePicker();
  final List<({dynamic id, Uint8List bytes, String mimeType})>
  _pendingEmbeddingRetries = [];
  bool _isRunningBackgroundAnalysis = false;
  bool _isRetryingEmbeddings = false;

  bool _isUploading = false;
  bool _isEditing = false;

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _brandController = TextEditingController();
  final TextEditingController _priceController = TextEditingController();
  final TextEditingController _colorController = TextEditingController();
  final TextEditingController _patternController = TextEditingController();
  final TextEditingController _sizeController = TextEditingController();
  final TextEditingController _conditionController = TextEditingController();

  static const _lastUsedSizeKey = 'inventory_last_used_size';
  String _lastUsedSize = '';
  bool _sizePreferenceLoaded = false;

  String? _selectedCategory = defaultClothingCategory;
  String _selectedGender = defaultClothingGender;
  String _selectedLocation = 'Csengery';

  static const _locations = InventorySearch.storeLocations;

  Future<void> _loadLastUsedSize() async {
    if (_sizePreferenceLoaded) return;
    final preferences = await SharedPreferences.getInstance();
    _lastUsedSize = preferences.getString(_lastUsedSizeKey) ?? '';
    _sizePreferenceLoaded = true;
  }

  void _rememberSize(String value) {
    _lastUsedSize = value.trim();
    SharedPreferences.getInstance().then((preferences) {
      preferences.setString(_lastUsedSizeKey, _lastUsedSize);
    });
  }

  @override
  void initState() {
    super.initState();
    final initial = widget.initialQueue;
    if (initial != null && initial.hasNext) {
      _queue = initial;
      if (initial.current.isReady) {
        _populateControllers(initial.current);
      }
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _brandController.dispose();
    _priceController.dispose();
    _colorController.dispose();
    _patternController.dispose();
    _sizeController.dispose();
    _conditionController.dispose();
    super.dispose();
  }

  Future<void> _pickSingleImageCamera() async {
    try {
      await _loadLastUsedSize();
      final XFile? pickedFile = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 80,
        maxWidth: 1600,
      );

      if (pickedFile != null) {
        _initializeQueue([pickedFile]);
      }
    } catch (e) {
      _showSnackBar('Kép kiválasztási hiba: $e', isError: true);
    }
  }

  Future<void> _pickGalleryImages() async {
    try {
      await _loadLastUsedSize();
      final List<XFile> pickedFiles = await _picker.pickMultiImage(
        imageQuality: 80,
        maxWidth: 1600,
      );

      if (pickedFiles.isNotEmpty) {
        _initializeQueue(pickedFiles);
      }
    } catch (e) {
      _showSnackBar('Képek kiválasztási hiba: $e', isError: true);
    }
  }

  void _initializeQueue(List<XFile> files) {
    _pendingEmbeddingRetries.clear();
    setState(() {
      _queue = BatchImageQueue(files.map((f) => QueueItem(f)).toList());
      _isEditing = false;
    });
    _startBackgroundAnalysis();
  }

  Future<void> _startBackgroundAnalysis() async {
    if (_isRunningBackgroundAnalysis) return;
    _isRunningBackgroundAnalysis = true;
    try {
      while (mounted && _queue != null && _queue!.hasNext) {
        final queue = _queue!;
        QueueItem? nextPending;
        for (var i = queue.currentIndex; i < queue.items.length; i++) {
          final candidate = queue.items[i];
          if (!candidate.isReady && !candidate.isAnalyzing) {
            nextPending = candidate;
            break;
          }
        }
        if (nextPending == null) break;
        await _analyzeItem(queue, nextPending);
      }
    } finally {
      _isRunningBackgroundAnalysis = false;
    }
  }

  Future<void> _analyzeItem(BatchImageQueue queue, QueueItem item) async {
    item.isAnalyzing = true;
    item.analysisAttempts++;
    if (identical(_queue, queue) &&
        queue.hasNext &&
        identical(queue.current, item) &&
        mounted) {
      setState(() {});
    }

    var shouldDelayRetry = false;
    try {
      final imageBytes = await item.bytes;
      final result = await Supabase.instance.client.functions.invoke(
        'gemini-vision',
        body: {
          'task': 'inventory',
          'imageBase64': base64Encode(imageBytes),
          'mimeType': 'image/jpeg',
        },
      );
      if (result.status != 200 || result.data is! Map) {
        throw Exception('AI status ${result.status}');
      }
      final responseData = Map<String, dynamic>.from(result.data as Map);
      if (responseData['result'] is Map) {
        item.aiResult = Map<String, dynamic>.from(
          responseData['result'] as Map,
        );
        item.aiModel = responseData['model']?.toString();
      } else {
        item.aiModel =
            responseData['_model']?.toString() ??
            responseData['model']?.toString();
        item.aiResult = Map<String, dynamic>.from(responseData)
          ..remove('_model')
          ..remove('model');
      }
      item.isReady = true;
    } catch (e) {
      if (item.analysisAttempts < QueueItem.maxAnalysisAttempts) {
        // Put the failed item back at the end of the queue to retry later.
        final movedBehindOthers = queue.requeueItem(item);
        if (!movedBehindOthers) {
          shouldDelayRetry = true;
        }
      } else {
        item.aiResult = {};
        item.isReady = true;
        item.failedAfterRetries = true;
        _showSnackBar(
          'Az AI elemzés ${QueueItem.maxAnalysisAttempts} próba után sikertelen volt — töltsd ki kézzel az adatokat.',
          isError: true,
        );
      }
    } finally {
      item.isAnalyzing = false;
      if (mounted && identical(_queue, queue) && queue.hasNext) {
        final current = queue.current;
        if (current.isReady && !_isEditing) {
          _populateControllers(current);
        } else {
          setState(() {});
        }
      }
    }

    if (shouldDelayRetry && mounted && identical(_queue, queue)) {
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    }
  }

  void _populateControllers(QueueItem item) {
    if (item.aiResult == null) return;
    final aiResult = item.aiResult!;

    setState(() {
      _nameController.text = aiResult['name']?.toString() ?? '';
      _brandController.text = aiResult['brand']?.toString() ?? '';
      _priceController.text = aiResult['price']?.toString() ?? '0';
      _colorController.text = aiResult['color']?.toString() ?? '';
      _patternController.text = aiResult['pattern']?.toString() ?? '';
      final aiSize = aiResult['size']?.toString().trim() ?? '';
      _sizeController.text = aiSize.isNotEmpty ? aiSize : _lastUsedSize;
      if (aiSize.isNotEmpty) _rememberSize(aiSize);
      _conditionController.text = aiResult['condition']?.toString() ?? '';

      final aiCategory = aiResult['category'];
      final aiGender = aiResult['gender'];
      _selectedGender = genderOptions.contains(aiGender)
          ? aiGender.toString()
          : genderOptions.contains(aiCategory)
          ? aiCategory.toString()
          : defaultClothingGender;
      _selectedCategory = clothingCategories.contains(aiCategory)
          ? aiCategory.toString()
          : defaultClothingCategory;

      _isEditing = true;
    });
  }

  Map<String, dynamic> _aiValuesForReview(QueueItem item) {
    final result = item.aiResult;
    if (result == null) return {};

    const fields = [
      'name',
      'brand',
      'price',
      'category',
      'gender',
      'color',
      'pattern',
      'size',
      'condition',
    ];
    return {
      for (final field in fields)
        if (result.containsKey(field) && result[field] != null)
          field: result[field],
    };
  }

  Map<String, dynamic> _finalValuesForReview() => {
    'name': _nameController.text.trim(),
    'brand': _brandController.text.trim(),
    'price': InventorySearch.parsePrice(_priceController.text) ?? 0.0,
    'category': _selectedCategory,
    'gender': _selectedGender,
    'color': _colorController.text.trim(),
    'pattern': _patternController.text.trim(),
    'size': _sizeController.text.trim(),
    'condition': _conditionController.text.trim(),
  };

  bool _auditValuesDiffer(String field, dynamic aiValue, dynamic finalValue) {
    if (field == 'price') {
      final aiPrice = double.tryParse(aiValue.toString());
      final finalPrice = double.tryParse(finalValue.toString());
      return aiPrice != finalPrice;
    }
    return aiValue?.toString().trim().toLowerCase() !=
        finalValue?.toString().trim().toLowerCase();
  }

  Future<void> _writeAiIntakeReview({
    required dynamic inventoryId,
    required QueueItem item,
    required Map<String, dynamic> aiValues,
    required Map<String, dynamic> finalValues,
  }) async {
    try {
      final changedFields = aiValues.keys
          .where(
            (field) =>
                _auditValuesDiffer(field, aiValues[field], finalValues[field]),
          )
          .toList();
      await Supabase.instance.client.from('ai_intake_reviews').insert({
        'inventory_id': inventoryId,
        'model': item.aiModel,
        'ai_values': aiValues,
        'final_values': {
          for (final field in aiValues.keys) field: finalValues[field],
        },
        'changed_fields': changedFields,
      });
    } catch (error) {
      debugPrint('Could not record AI intake review: $error');
    }
  }

  Future<void> _finalUpload() async {
    if (_queue == null || _isUploading) return;
    if (!(_formKey.currentState?.validate() ?? true)) return;
    final parsedPrice = InventorySearch.parsePrice(_priceController.text);
    if (parsedPrice == null || parsedPrice < 0) return;

    setState(() => _isUploading = true);

    try {
      final currentItem = _queue!.current;
      final secondaryCategories =
          (currentItem.aiResult?['secondary_categories'] as List? ?? [])
              .whereType<String>()
              .where(
                (category) =>
                    clothingCategories.contains(category) &&
                    category != _selectedCategory,
              )
              .toSet()
              .toList();

      if (widget.onUploadItem != null) {
        await widget.onUploadItem!({
          'name': _nameController.text.trim(),
          'brand': _brandController.text.trim(),
          'price_est': parsedPrice,
          'category': _selectedCategory,
          'secondary_categories': secondaryCategories,
          'gender': _selectedGender,
          'location': _selectedLocation,
          'color': _colorController.text.trim(),
          'pattern': _patternController.text.trim(),
          'size': _sizeController.text.trim(),
          'condition': _conditionController.text.trim(),
          'is_sold': false,
        });
        widget.onInventoryChanged?.call();
        _showSnackBar('Termék sikeresen mentve a készletbe!');
        _moveToNextItemInQueue();
        return;
      }

      final fileName = '${DateTime.now().millisecondsSinceEpoch}.jpg';
      final imageBytes = await currentItem.bytes;

      List<num>? embedding;
      try {
        final embeddingResponse = await Supabase.instance.client.functions
            .invoke(
              'image-embedding',
              body: {
                'imageBase64': base64Encode(imageBytes),
                'mimeType': currentItem.image.mimeType ?? 'image/jpeg',
              },
            );
        if (embeddingResponse.status != 200) {
          throw Exception('Image embedding failed: ${embeddingResponse.data}');
        }
        embedding =
            (Map<String, dynamic>.from(
                      embeddingResponse.data as Map,
                    )['embedding']
                    as List)
                .cast<num>();
      } catch (error) {
        _showSnackBar(
          'A termék mentése sikerült, de vektor nélkül: $error',
          isError: true,
        );
      }

      await Supabase.instance.client.storage
          .from('clothes-images')
          .uploadBinary(fileName, imageBytes);

      final imageUrl = Supabase.instance.client.storage
          .from('clothes-images')
          .getPublicUrl(fileName);

      final aiValues = _aiValuesForReview(currentItem);
      final finalValues = _finalValuesForReview();
      final currentUser = Supabase.instance.client.auth.currentUser;
      final userMeta = currentUser?.userMetadata ?? const <String, dynamic>{};
      final uploaderEmail = currentUser?.email?.trim();
      final uploaderName =
          (userMeta['display_name'] ??
                  userMeta['full_name'] ??
                  userMeta['name'] ??
                  uploaderEmail)
              ?.toString()
              .trim();
      final insertedItem = await Supabase.instance.client
          .from('inventory')
          .insert({
            'name': _nameController.text.trim(),
            'brand': _brandController.text.trim(),
            'price_est': parsedPrice,
            'category': _selectedCategory,
            'secondary_categories': secondaryCategories,
            'gender': _selectedGender,
            'location': _selectedLocation,
            'image_url': imageUrl,
            'embedding': ?embedding,
            'uploaded_by': ?currentUser?.id,
            if (uploaderEmail != null && uploaderEmail.isNotEmpty)
              'uploaded_by_email': uploaderEmail,
            if (uploaderName != null && uploaderName.isNotEmpty)
              'uploaded_by_name': uploaderName,
            'color': _colorController.text.trim(),
            'pattern': _patternController.text.trim(),
            'size': _sizeController.text.trim(),
            'condition': _conditionController.text.trim(),
            'is_sold': false,
          })
          .select('id')
          .single();

      if (embedding == null) {
        _pendingEmbeddingRetries.add((
          id: insertedItem['id'],
          bytes: imageBytes,
          mimeType: currentItem.image.mimeType ?? 'image/jpeg',
        ));
      }

      if (currentItem.aiModel != null && aiValues.isNotEmpty) {
        unawaited(
          _writeAiIntakeReview(
            inventoryId: insertedItem['id'],
            item: currentItem,
            aiValues: aiValues,
            finalValues: finalValues,
          ),
        );
      }

      widget.onInventoryChanged?.call();
      _showSnackBar('Termék sikeresen mentve a készletbe!');
      _moveToNextItemInQueue();
    } catch (e) {
      setState(() => _isUploading = false);
      _showSnackBar('Mentési hiba: $e', isError: true);
    }
  }

  Future<void> _retryMissingBatchEmbeddings() async {
    if (_isRetryingEmbeddings || _pendingEmbeddingRetries.isEmpty) return;
    _isRetryingEmbeddings = true;
    final itemsToRetry = List.of(_pendingEmbeddingRetries);
    _pendingEmbeddingRetries.clear();

    var fixed = 0;
    try {
      for (final entry in itemsToRetry) {
        try {
          final response = await Supabase.instance.client.functions.invoke(
            'image-embedding',
            body: {
              'imageBase64': base64Encode(entry.bytes),
              'mimeType': entry.mimeType,
            },
          );
          if (response.status != 200 || response.data is! Map) continue;
          final embedding =
              (Map<String, dynamic>.from(response.data as Map)['embedding']
                      as List)
                  .cast<num>();
          await Supabase.instance.client
              .from('inventory')
              .update({'embedding': embedding})
              .eq('id', entry.id)
              .isFilter('embedding', null);
          fixed++;
        } catch (error) {
          debugPrint('Post-batch embedding retry failed for ${entry.id}: $error');
        }
      }
      if (mounted) {
        if (fixed > 0) {
          _showSnackBar(
            'Hiányzó vizuális vektorok pótolva ($fixed/${itemsToRetry.length}).',
          );
        } else {
          _showSnackBar(
            'A hiányzó vizuális vektorok pótlása nem sikerült. Később a Készlet menüből újrafuttatható.',
            isError: true,
          );
        }
      }
    } finally {
      _isRetryingEmbeddings = false;
    }
  }

  void _moveToNextItemInQueue() {
    _nameController.clear();
    _brandController.clear();
    _priceController.clear();
    _colorController.clear();
    _patternController.clear();
    _sizeController.clear();
    _conditionController.clear();
    _selectedCategory = defaultClothingCategory;
    _selectedGender = defaultClothingGender;
    _isEditing = false;
    _isUploading = false;

    var finishedBatch = false;
    setState(() {
      _queue!.moveNext();
      if (!_queue!.hasNext) {
        _queue = null;
        finishedBatch = true;
      } else if (_queue!.current.isReady) {
        _populateControllers(_queue!.current);
      }
    });

    if (finishedBatch && _pendingEmbeddingRetries.isNotEmpty) {
      unawaited(_retryMissingBatchEmbeddings());
    }
  }

  void _discardCurrentItem() {
    _moveToNextItemInQueue();
  }

  Future<void> _confirmCancelEntireBatch() async {
    final remaining = _queue == null ? 0 : _queue!.total - _queue!.currentIndex;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Köteg megszakítása?'),
        content: Text(
          'Még $remaining nem mentett fotó van a sorban. Biztosan megszakítod a feltöltést?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Maradok'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: context.palette.brick,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Megszakítás'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _queue = null;
      _isEditing = false;
      _isUploading = false;
      _nameController.clear();
      _brandController.clear();
      _priceController.clear();
      _colorController.clear();
      _patternController.clear();
      _sizeController.clear();
      _conditionController.clear();
      _selectedCategory = defaultClothingCategory;
      _selectedGender = defaultClothingGender;
    });
  }

  void _showFullPreview(Uint8List bytes) {
    showFullScreenImageDialog(context, bytes: bytes);
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    final p = context.palette;
    final cs = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: TextStyle(color: isError ? cs.onError : cs.onTertiary),
        ),
        backgroundColor: isError ? p.brick : p.olive,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bool hasQueue = _queue != null && _queue!.hasNext;
    final QueueItem? currentItem = hasQueue ? _queue!.current : null;
    final readyCount = hasQueue
        ? _queue!.items.where((item) => item.isReady).length
        : 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Árufelvétel'),
        actions: [
          if (hasQueue && !_isUploading)
            TextButton.icon(
              onPressed: _confirmCancelEntireBatch,
              icon: Icon(Icons.close, size: 18, color: p.brick),
              label: Text('Megszakítás', style: TextStyle(color: p.brick)),
            ),
          if (widget.onOpenAccount != null)
            IconButton(
              tooltip: 'Fiók',
              onPressed: widget.onOpenAccount,
              icon: const Icon(Icons.person_outline),
            ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, viewport) {
          final wideLayout =
              viewport.maxWidth >= 900 && hasQueue && _isEditing && !_isUploading;
          final cs = Theme.of(context).colorScheme;

          Widget buildPhotoPreview({required double height}) => Container(
            key: const ValueKey('intake-photo-preview'),
            height: height,
            decoration: BoxDecoration(
              color: p.surfaceMuted,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.border),
            ),
            child: currentItem != null
                ? FutureBuilder<Uint8List>(
                    future: currentItem.bytes,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Center(
                          child: Icon(
                            Icons.broken_image_outlined,
                            size: 54,
                            color: p.inkMuted,
                          ),
                        );
                      }
                      if (!snapshot.hasData) {
                        return const Center(
                          child: CircularProgressIndicator(),
                        );
                      }
                      return GestureDetector(
                        onTap: () => _showFullPreview(snapshot.data!),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(13),
                              child: Image.memory(
                                snapshot.data!,
                                fit: BoxFit.cover,
                              ),
                            ),
                            const Positioned(
                              right: 10,
                              bottom: 10,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Colors.black54,
                                  borderRadius: BorderRadius.all(
                                    Radius.circular(8),
                                  ),
                                ),
                                child: Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(
                                    Icons.zoom_in,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  )
                : const SizedBox.shrink(),
          );

          Widget buildReviewFormCard() => Card(
            key: const ValueKey('intake-form-card'),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Adatok ellenőrzése',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (currentItem?.failedAfterRetries == true) ...[
                      const SizedBox(height: 12),
                      Container(
                        key: const ValueKey('intake-ai-failed-banner'),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: p.ochreSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: p.ochre.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 20,
                              color: p.ochre,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Az AI elemzés nem sikerült — kérjük, töltsd ki kézzel a termék adatait.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: p.ink,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _nameController,
                      decoration: const InputDecoration(
                        labelText: 'Termék neve',
                        prefixIcon: Icon(Icons.label_outline),
                      ),
                      validator: (value) => value == null || value.trim().isEmpty
                          ? 'Add meg a termék nevét'
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _brandController,
                      decoration: const InputDecoration(
                        labelText: 'Márka',
                        prefixIcon: Icon(Icons.sell_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _priceController,
                            decoration: const InputDecoration(
                              labelText: 'Ár',
                              suffixText: 'Ft',
                              prefixIcon: Icon(Icons.payments_outlined),
                            ),
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            validator: (value) {
                              final parsed = InventorySearch.parsePrice(value);
                              if (parsed == null || parsed < 0) {
                                return 'Adj meg érvényes árat';
                              }
                              return null;
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFormField(
                            controller: _sizeController,
                            onChanged: _rememberSize,
                            decoration: const InputDecoration(
                              labelText: 'Méret',
                              prefixIcon: Icon(Icons.straighten),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      key: ValueKey('intake-cat-$_selectedCategory'),
                      initialValue: _selectedCategory,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Kategória',
                        prefixIcon: Icon(Icons.category_outlined),
                      ),
                      items: clothingCategories
                          .map(
                            (category) => DropdownMenuItem(
                              value: category,
                              child: Text(
                                category,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (val) =>
                          setState(() => _selectedCategory = val),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            key: ValueKey('intake-gen-$_selectedGender'),
                            initialValue: _selectedGender,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Nem',
                              prefixIcon: Icon(Icons.people_outline),
                            ),
                            items: genderOptions
                                .map(
                                  (gender) => DropdownMenuItem(
                                    value: gender,
                                    child: Text(
                                      gender,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) {
                              if (value != null) {
                                setState(() => _selectedGender = value);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            key: ValueKey('intake-loc-$_selectedLocation'),
                            initialValue: _selectedLocation,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Üzlet',
                              prefixIcon: Icon(Icons.storefront_outlined),
                            ),
                            items: _locations
                                .map(
                                  (location) => DropdownMenuItem(
                                    value: location,
                                    child: Text(
                                      location,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) {
                              if (value != null) {
                                setState(() => _selectedLocation = value);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _colorController,
                            decoration: const InputDecoration(
                              labelText: 'Szín',
                              prefixIcon: Icon(Icons.palette_outlined),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFormField(
                            controller: _patternController,
                            decoration: const InputDecoration(
                              labelText: 'Minta',
                              prefixIcon: Icon(Icons.texture),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _conditionController,
                      decoration: const InputDecoration(
                        labelText: 'Állapot',
                        prefixIcon: Icon(Icons.star_outline),
                      ),
                    ),
                    const SizedBox(height: 22),
                    FilledButton.icon(
                      onPressed: _finalUpload,
                      icon: const Icon(Icons.cloud_upload_outlined),
                      label: const Text('Mentés a készletbe'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.all(16),
                        backgroundColor: p.olive,
                        foregroundColor: cs.onTertiary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextButton(
                      onPressed: _discardCurrentItem,
                      child: Text(
                        'Tétel elvetése',
                        style: TextStyle(color: p.brick),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );

          return Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: wideLayout ? 1080 : 680,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasQueue) ...[
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: p.accentSoft,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              '${_queue!.currentNumber} / ${_queue!.total} termék',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                                color: p.accent,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'AI előkészítve: $readyCount / ${_queue!.total}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _queue!.currentNumber / _queue!.total,
                          backgroundColor: p.border,
                          color: p.accent,
                          minHeight: 6,
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (!hasQueue && !_isUploading)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Center(
                                child: Container(
                                  width: 60,
                                  height: 60,
                                  decoration: BoxDecoration(
                                    color: p.accentSoft,
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: Icon(
                                    Icons.add_a_photo_outlined,
                                    size: 30,
                                    color: p.accent,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                'Új ruhák felvétele',
                                textAlign: TextAlign.center,
                                style: Theme.of(context).textTheme.headlineSmall,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Válassz ki egy vagy több fotót — az AI a háttérben automatikusan kitölti a termék adatait.',
                                textAlign: TextAlign.center,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              const SizedBox(height: 22),
                              FilledButton.icon(
                                onPressed: _pickGalleryImages,
                                icon: const Icon(Icons.photo_library_outlined),
                                label: const Text(
                                  'Fotók kiválasztása galériából',
                                ),
                              ),
                              const SizedBox(height: 10),
                              OutlinedButton.icon(
                                onPressed: _pickSingleImageCamera,
                                icon: const Icon(Icons.camera_alt_outlined),
                                label: const Text('Fotózás kamerával'),
                              ),
                            ],
                          ),
                        ),
                      )
                    else if (wideLayout)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 5,
                            child: buildPhotoPreview(height: 460),
                          ),
                          const SizedBox(width: 20),
                          Expanded(flex: 7, child: buildReviewFormCard()),
                        ],
                      )
                    else ...[
                      buildPhotoPreview(height: 280),
                      const SizedBox(height: 18),
                      if (_isUploading ||
                          (currentItem != null && currentItem.isAnalyzing))
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              children: [
                                const CircularProgressIndicator(),
                                const SizedBox(height: 12),
                                Text(
                                  _isUploading
                                      ? 'Feltöltés a készletbe…'
                                      : 'Az AI elemzi a ruhát…',
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (hasQueue && _isEditing && !_isUploading)
                        buildReviewFormCard(),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
