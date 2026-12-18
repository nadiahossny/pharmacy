import 'dart:io';
import 'dart:math';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/import_service.dart';
import '../data/ledger.dart';
import '../data/pharmacy_repository.dart';
import '../data/smart_catalog_matcher.dart';
import '../providers/app_provider.dart';
import '../services/invoice_ocr_service.dart';
import '../services/smart_invoice_parser.dart';

enum _RowFilter { all, needsReview, newItem, matched, priceChanged, shortDated }

class SmartInvoiceImporterScreen extends StatefulWidget {
  final SmartImportMode initialMode;

  /// Optional override for testing OCR without network calls.
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> payload)?
  ocrOverride;

  const SmartInvoiceImporterScreen({
    super.key,
    this.initialMode = SmartImportMode.vendorInvoice,
    this.ocrOverride,
  });

  @override
  State<SmartInvoiceImporterScreen> createState() =>
      _SmartInvoiceImporterScreenState();
}

class _SmartInvoiceImporterScreenState
    extends State<SmartInvoiceImporterScreen> {
  late SmartImportMode _mode = widget.initialMode;
  ParsedInvoiceDocument? _document;
  List<SmartReviewRow> _rows = [];
  _RowFilter _filter = _RowFilter.all;
  int _activeRowIndex = 0;
  double _splitRatio = 0.40;
  int _compactTab = 1; // 0 = Source Preview, 1 = Verification Grid

  // Image viewer controls
  final TransformationController _zoomCtrl = TransformationController();
  int _rotationQuarterTurns = 0;
  bool _highContrastReceipt = false;
  double _brightnessOffset = 0.0; // -0.3 .. +0.3
  double _contrastScale = 1.0; // 0.8 .. 2.0

  // Header metadata controls
  final TextEditingController _vendorCtrl = TextEditingController();
  final TextEditingController _invoiceRefCtrl = TextEditingController();
  final TextEditingController _invoiceDateCtrl = TextEditingController(
    text: DateTime.now().toIso8601String().substring(0, 10),
  );
  final TextEditingController _paidCtrl = TextEditingController(text: '0');
  bool _paidInFullCash = false;

  // Row focus nodes for keyboard-first Enter navigation
  final Map<int, FocusNode> _rowPrimaryFocus = {};
  final ScrollController _gridScrollCtrl = ScrollController();

  bool _parsing = false;
  bool _committing = false;
  String? _errorBanner;
  String? _successBanner;

  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;

  @override
  void dispose() {
    _zoomCtrl.dispose();
    _vendorCtrl.dispose();
    _invoiceRefCtrl.dispose();
    _invoiceDateCtrl.dispose();
    _paidCtrl.dispose();
    _gridScrollCtrl.dispose();
    for (final f in _rowPrimaryFocus.values) {
      f.dispose();
    }
    super.dispose();
  }

  FocusNode _focusForRow(int index) =>
      _rowPrimaryFocus.putIfAbsent(index, () => FocusNode());

  // ---------------------------------------------------------------------------
  // File / Image / Clipboard Ingestion
  // ---------------------------------------------------------------------------
  Future<void> _pickFile() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const [
        'xlsx',
        'xls',
        'csv',
        'png',
        'jpg',
        'jpeg',
        'webp',
      ],
    );
    if (files.isEmpty || !mounted) return;
    final picked = files.first;
    final bytes = await picked.readAsBytes();
    await ingestBytes(fileName: picked.name, bytes: bytes);
  }

  Future<void> _pickCameraPhoto() async {
    try {
      final picker = ImagePicker();
      final photo = await picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 90,
      );
      if (photo == null) return;
      final bytes = await photo.readAsBytes();
      await ingestBytes(fileName: photo.name, bytes: bytes);
    } catch (e) {
      if (mounted) {
        setState(() => _errorBanner = userErrorText(e));
      }
    }
  }

  Future<void> _handleClipboardPaste() async {
    setState(() {
      _parsing = true;
      _errorBanner = null;
      _successBanner = null;
    });
    try {
      final clip = await InvoiceOcrService.readClipboardPayload();
      if (clip.imageBytes != null && clip.fileName != null) {
        await ingestBytes(fileName: clip.fileName!, bytes: clip.imageBytes!);
        return;
      }
      if (clip.tableText != null && clip.tableText!.trim().isNotEmpty) {
        final doc = SmartInvoiceParser.parseClipboardTable(clip.tableText!);
        _applyParsedDocument(doc);
        return;
      }
      setState(() {
        _errorBanner = t(
          'الحافظة فارغة. انسخ صورة فاتورة أو جدول أصناف (Ctrl+C) ثم اضغط Ctrl+V.',
          'Clipboard is empty. Copy a receipt photo or spreadsheet rows first, then press Ctrl+V.',
        );
      });
    } catch (e) {
      if (mounted) {
        setState(() => _errorBanner = _cleanErr(e));
      }
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  Future<void> ingestBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    setState(() {
      _parsing = true;
      _errorBanner = null;
      _successBanner = null;
    });
    try {
      final lower = fileName.toLowerCase();
      final isImage =
          lower.endsWith('.png') ||
          lower.endsWith('.jpg') ||
          lower.endsWith('.jpeg') ||
          lower.endsWith('.webp');

      late final ParsedInvoiceDocument doc;
      if (isImage) {
        doc = await InvoiceOcrService.parseInvoiceImage(
          fileName: fileName,
          bytes: bytes,
          mode: _mode,
          vendorHint: _vendorCtrl.text,
          edgeOverride: widget.ocrOverride,
        );
      } else {
        doc = SmartInvoiceParser.parseSpreadsheet(
          fileName: fileName,
          bytes: bytes,
        );
      }
      _applyParsedDocument(doc);
    } catch (e) {
      if (mounted) {
        setState(() => _errorBanner = _cleanErr(e));
      }
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  void _applyParsedDocument(ParsedInvoiceDocument doc) {
    final repo = context.read<SessionController>().repository!;
    final matcher = SmartCatalogMatcher(repo.products);
    final effectiveVendor = doc.detectedVendor.isNotEmpty
        ? doc.detectedVendor
        : _vendorCtrl.text.trim();
    if (doc.detectedVendor.isNotEmpty && _vendorCtrl.text.trim().isEmpty) {
      _vendorCtrl.text = doc.detectedVendor;
    }
    if (doc.detectedReference.isNotEmpty &&
        _invoiceRefCtrl.text.trim().isEmpty) {
      _invoiceRefCtrl.text = doc.detectedReference;
    }
    final detectedDate = ImportService.date(doc.detectedDate.trim());
    if (detectedDate != null) _invoiceDateCtrl.text = detectedDate;

    final matchedRows = matcher.matchExtractedRows(
      doc.activeRows,
      mode: _mode,
      defaultVendor: effectiveVendor,
    );

    for (final f in _rowPrimaryFocus.values) {
      f.dispose();
    }
    _rowPrimaryFocus.clear();

    setState(() {
      _document = doc;
      _rows = matchedRows;
      _filter = _RowFilter.all;
      _activeRowIndex = 0;
      _zoomCtrl.value = Matrix4.identity();
      _rotationQuarterTurns = (doc.suggestedRotationDegrees ~/ 90) % 4;
      _syncPaidIfFullCash();
    });
  }

  void _switchSheet(int sheetIndex) {
    final doc = _document;
    if (doc == null ||
        sheetIndex < 0 ||
        sheetIndex >= doc.sheets.length ||
        sheetIndex == doc.activeSheetIndex) {
      return;
    }
    final nextDoc = ParsedInvoiceDocument(
      fileName: doc.fileName,
      sourceKind: doc.sourceKind,
      rawBytes: doc.rawBytes,
      sheets: doc.sheets,
      activeSheetIndex: sheetIndex,
      detectedVendor: doc.sheets[sheetIndex].detectedVendor,
      detectedReference: doc.sheets[sheetIndex].detectedReference,
    );
    _applyParsedDocument(nextDoc);
  }

  void _switchMode(SmartImportMode nextMode) {
    if (_mode == nextMode) return;
    final session = context.read<SessionController>();
    if (nextMode == SmartImportMode.vendorInvoice && !session.isOwner) {
      setState(() {
        _errorBanner = t(
          'استلام فواتير المشتريات يتطلب صلاحية مدير الصيدلية.',
          'Vendor purchase invoice restock requires Owner permission.',
        );
      });
      return;
    }
    setState(() {
      _mode = nextMode;
      _errorBanner = null;
      _syncPaidIfFullCash();
    });
  }

  void _syncPaidIfFullCash() {
    if (_paidInFullCash) {
      _paidCtrl.text = _totalNetEgp.toStringAsFixed(2);
    }
  }

  // ---------------------------------------------------------------------------
  // Fast Verification & Keyboard Workflow
  // ---------------------------------------------------------------------------
  void _approveAllHighConfidence() {
    final repo = context.read<SessionController>().repository!;
    final now = repo.clock();
    var approved = 0;
    setState(() {
      for (final r in _rows) {
        final st = r.currentStatus(_mode, now);
        if (st == SmartRowStatus.matched && r.isReadyToCommit(_mode, now)) {
          r.confirmed = true;
          approved++;
        }
      }
      _successBanner = t(
        'تم اعتماد $approved صنف مطابق بثقة عالية.',
        'Approved $approved high-confidence matched items.',
      );
    });
  }

  void _confirmRowAndJumpNext(SmartReviewRow row) {
    final repo = context.read<SessionController>().repository!;
    final now = repo.clock();

    setState(() {
      if (row.matchedProduct == null &&
          !row.autoCreateNewProduct &&
          row.candidates.isNotEmpty) {
        row.selectProduct(row.candidates.first.product);
      }
      if (row.isReadyToCommit(_mode, now)) {
        row.confirmed = true;
        _errorBanner = null;
      } else {
        _errorBanner = t(
          'راجع الصنف أو الصلاحية (MM/YYYY) أو السعر قبل تأكيد السطر.',
          'Complete product match / auto-create, valid expiry (MM/YYYY), and price before confirming.',
        );
      }
    });

    if (!row.confirmed) return;

    // Jump to next unconfirmed Amber or Blue row (wrapping around if needed)
    int? nextTarget;
    for (var offset = 1; offset <= _rows.length; offset++) {
      final candidateIdx = (row.index + offset) % _rows.length;
      final candidate = _rows[candidateIdx];
      if (!candidate.confirmed) {
        final st = candidate.currentStatus(_mode, now);
        if (st == SmartRowStatus.needsReview || st == SmartRowStatus.newItem) {
          nextTarget = candidateIdx;
          break;
        }
      }
    }
    // Fallback to any remaining unconfirmed row
    if (nextTarget == null) {
      for (var offset = 1; offset <= _rows.length; offset++) {
        final candidateIdx = (row.index + offset) % _rows.length;
        if (!_rows[candidateIdx].confirmed) {
          nextTarget = candidateIdx;
          break;
        }
      }
    }

    if (nextTarget != null) {
      setState(() {
        _activeRowIndex = nextTarget!;
        if (_filter != _RowFilter.all &&
            !_matchesFilter(_rows[nextTarget], now)) {
          _filter = _RowFilter.all;
        }
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _focusForRow(nextTarget!).requestFocus();
      });
    }
  }

  Future<void> _openFullCatalogPicker(SmartReviewRow row) async {
    final repo = context.read<SessionController>().repository!;
    final searcher = CatalogSearch(repo.products.map((p) => p.data));
    final byId = {for (final p in repo.products) p.id: p};
    var q = row.source.itemName;

    final chosen = await showDialog<Product>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final ids = searcher.search(q, limit: 30);
          final hits = ids.map((id) => byId[id]).whereType<Product>().toList();
          return AlertDialog(
            title: Text(
              t('بحث وربط الصنف بالكتالوج', 'Link to Catalog Product'),
            ),
            content: SizedBox(
              width: 560,
              height: 420,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${t('الاسم بالفاتورة:', 'Invoice text:')} ${row.source.itemName}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    autofocus: true,
                    controller: TextEditingController(text: q)
                      ..selection = TextSelection.collapsed(offset: q.length),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      labelText: t(
                        'ابحث بالاسم أو الكود أو الباركود',
                        'Search by name, code, or barcode',
                      ),
                    ),
                    onChanged: (val) => setDialogState(() => q = val),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: hits.isEmpty
                        ? Center(
                            child: Text(
                              t('لا توجد نتائج مطابقة', 'No matching products'),
                            ),
                          )
                        : ListView.separated(
                            itemCount: hits.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final p = hits[i];
                              final pubPrice = (p.priceFor(p.pack) / 100.0)
                                  .toStringAsFixed(2);
                              return ListTile(
                                dense: true,
                                title: Text(
                                  p.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(
                                  '${t('كود', 'Code')}: ${p.sourceCode} · ${t('سعر الجمهور', 'Public')}: $pubPrice ج.م · ${t('رصيد', 'Stock')}: ${p.currentPacks}p',
                                ),
                                trailing: const Icon(
                                  Icons.check_circle_outline,
                                ),
                                onTap: () => Navigator.pop(ctx, p),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t('إلغاء', 'Cancel')),
              ),
            ],
          );
        },
      ),
    );

    if (chosen != null && mounted) {
      setState(() {
        row.selectProduct(chosen);
        _syncPaidIfFullCash();
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Commit to Ledger + Supabase Sync
  // ---------------------------------------------------------------------------
  Future<void> _confirmAndCommit() async {
    final session = context.read<SessionController>();
    final repo = session.repository!;
    final now = repo.clock();

    final readyRows = _rows
        .where((r) => r.confirmed || r.isReadyToCommit(_mode, now))
        .toList();
    final blockedRows = _rows
        .where((r) => !r.isReadyToCommit(_mode, now))
        .toList();

    if (readyRows.isEmpty) {
      setState(() {
        _errorBanner = t(
          'لا توجد أصناف جاهزة للحفظ. راجع الأصناف الملونة بالأصفر أو الأزرق أولاً.',
          'No rows are ready to commit. Resolve Amber/Blue rows first.',
        );
      });
      return;
    }

    if (blockedRows.isNotEmpty) {
      final proceedPartial = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(t('توجد أصناف غير مكتملة', 'Unresolved Rows Detected')),
          content: Text(
            t(
              'يوجد ${blockedRows.length} سطر غير مكتمل (بدون ربط كتالوج أو بدون صلاحية صالحة). هل تريد حفظ ${readyRows.length} صنف مكتمل فقط وتخطي الباقي؟',
              '${blockedRows.length} row(s) are incomplete (unmatched or missing/expired date). Commit the ${readyRows.length} ready row(s) and skip the rest?',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(t('العودة للمراجعة', 'Review Rows')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                t(
                  'حفظ ${readyRows.length} صنف مكتمل',
                  'Commit ${readyRows.length} Ready Rows',
                ),
              ),
            ),
          ],
        ),
      );
      if (proceedPartial != true) return;
    }

    setState(() {
      _committing = true;
      _errorBanner = null;
      _successBanner = null;
    });

    try {
      final paidEgp = _mode == SmartImportMode.vendorInvoice
          ? (_paidInFullCash
                ? readyRows.fold<double>(0.0, (s, r) => s + r.lineNetTotalEgp)
                : (double.tryParse(_paidCtrl.text.trim()) ?? 0.0))
          : 0.0;
      final paidMinor = max(0, (paidEgp * 100.0).round());

      final result = await repo.commitSmartImport(
        mode: _mode,
        fileName: _document?.fileName ?? 'manual-import',
        sourceKind: _document?.sourceKind ?? SourceDocumentKind.spreadsheet,
        vendorName: _vendorCtrl.text.trim(),
        invoiceReference: _invoiceRefCtrl.text.trim(),
        paidMinor: paidMinor,
        rows: readyRows,
        invoiceDate: ImportService.date(_invoiceDateCtrl.text.trim()),
      );

      // Trigger immediate cloud sync if online; otherwise remains queued in Drift outbox
      if (session.online && !session.demo) {
        try {
          await session.sync();
        } catch (_) {
          // Safe: committed locally and queued in outbox for automatic retry
        }
      }

      if (!mounted) return;
      final syncNote = session.online || session.demo
          ? t('وتمت المزامنة بنجاح.', 'and synchronized.')
          : t(
              'وتم حفظها في طابور عدم الاتصال للمزامنة تلقائياً فور عودة الإنترنت.',
              'and queued offline to sync automatically on reconnect.',
            );

      setState(() {
        _successBanner = _mode == SmartImportMode.nawakes
            ? t(
                'تمت إضافة ${result.committedItems} صنف إلى قائمة النواقص ($syncNote)',
                'Imported ${result.committedItems} items to Nawakes shortages ($syncNote)',
              )
            : t(
                'تم ترحيل فاتورة المشتريات (${result.committedItems} صنف · صافي ${(result.totalNetMinor / 100.0).toStringAsFixed(2)} ج.م · تسوية ${result.nawakesFulfilled} من النواقص) $syncNote',
                'Posted vendor invoice (${result.committedItems} items · ${(result.totalNetMinor / 100.0).toStringAsFixed(2)} ج.م · cleared ${result.nawakesFulfilled} Nawakes) $syncNote',
              );
        _rows = blockedRows;
        if (_rows.isEmpty) {
          _document = null;
          _invoiceRefCtrl.clear();
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _errorBanner = _cleanErr(e));
      }
    } finally {
      if (mounted) setState(() => _committing = false);
    }
  }

  String _cleanErr(Object e) => userErrorText(e);

  // ---------------------------------------------------------------------------
  // Summary Metrics
  // ---------------------------------------------------------------------------
  int get _totalUnits => _rows.fold(0, (s, r) => s + r.quantity.ceil());
  int get _totalBonus => _rows.fold(0, (s, r) => s + r.bonus);
  double get _totalNetEgp => _rows.fold(0.0, (s, r) => s + r.lineNetTotalEgp);
  int get _priceAlertCount => _rows.where((r) => r.hasPriceChange).length;
  int _shortDatedCount(DateTime now) =>
      _rows.where((r) => r.isShortDatedAt(now) || r.isExpiredAt(now)).length;

  bool _matchesFilter(SmartReviewRow r, DateTime now) {
    final st = r.currentStatus(_mode, now);
    switch (_filter) {
      case _RowFilter.all:
        return true;
      case _RowFilter.needsReview:
        return st == SmartRowStatus.needsReview;
      case _RowFilter.newItem:
        return st == SmartRowStatus.newItem;
      case _RowFilter.matched:
        return st == SmartRowStatus.matched;
      case _RowFilter.priceChanged:
        return r.hasPriceChange;
      case _RowFilter.shortDated:
        return r.isShortDatedAt(now) || r.isExpiredAt(now);
    }
  }

  // ---------------------------------------------------------------------------
  // Audit History Dialog
  // ---------------------------------------------------------------------------
  Future<void> _showImportHistoryDialog() async {
    final repo = context.read<SessionController>().repository!;
    final history = repo.invoiceImports;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          t('سجل استيراد الفواتير والنواقص', 'Smart Import Audit Log'),
        ),
        content: SizedBox(
          width: 680,
          height: 420,
          child: history.isEmpty
              ? Center(
                  child: Text(
                    t(
                      'لا توجد عمليات استيراد مسجلة بعد.',
                      'No imports logged yet.',
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: history.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final h = history[i];
                    final isInvoice = h['import_mode'] == 'vendor_invoice';
                    final netEgp = ((h['total_net_minor'] as num? ?? 0) / 100.0)
                        .toStringAsFixed(2);
                    final atStr = '${h['at'] ?? ''}'.length >= 16
                        ? '${h['at']}'.substring(0, 16).replaceFirst('T', ' ')
                        : '${h['at'] ?? ''}';
                    return ListTile(
                      leading: CircleAvatar(
                        child: Icon(
                          isInvoice
                              ? Icons.inventory_rounded
                              : Icons.playlist_add_check_rounded,
                        ),
                      ),
                      title: Text(
                        '${isInvoice ? t('فاتورة مشتريات', 'Vendor Invoice') : t('نواقص', 'Nawakes')} · ${h['vendor_name'] ?? '—'} (${h['file_name'] ?? ''})',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        '$atStr · ${h['total_items']} ${t('صنف', 'items')} (${h['total_units']}+${h['total_bonus']} ${t('بونص', 'bonus')}) · ${t('بواسطة', 'By')}: ${h['imported_by_label'] ?? ''}',
                      ),
                      trailing: isInvoice
                          ? Text(
                              '$netEgp ج.م',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            )
                          : null,
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('إغلاق', 'Close')),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Build UI
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    final repo = session.repository!;
    final now = repo.clock();
    final colors = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 980;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyV, control: true):
            _handleClipboardPaste,
      },
      child: Focus(
        autofocus: _rows.isEmpty,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Padding(
            padding: EdgeInsets.all(width < 600 ? 10 : 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildTopHeaderBar(colors, session, repo),
                if (_errorBanner != null) ...[
                  const SizedBox(height: 8),
                  _buildAlertBanner(
                    _errorBanner!,
                    icon: Icons.error_outline,
                    bg: colors.errorContainer,
                    fg: colors.onErrorContainer,
                    onClose: () => setState(() => _errorBanner = null),
                  ),
                ],
                if (_successBanner != null) ...[
                  const SizedBox(height: 8),
                  _buildAlertBanner(
                    _successBanner!,
                    icon: Icons.check_circle_outline,
                    bg: Colors.green.withValues(alpha: 0.16),
                    fg: Theme.of(context).brightness == Brightness.dark
                        ? Colors.green.shade200
                        : Colors.green.shade900,
                    onClose: () => setState(() => _successBanner = null),
                  ),
                ],
                const SizedBox(height: 10),
                if (_parsing)
                  const Expanded(
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 14),
                          Text(
                            'جاري تحليل الفاتورة ومطابقة الأصناف...',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (_document == null && _rows.isEmpty)
                  Expanded(child: _buildEmptyDropzone(colors))
                else
                  Expanded(
                    child: isWide
                        ? _buildDesktopSplitWorkspace(colors, now)
                        : _buildCompactWorkspace(colors, now),
                  ),
                if (_rows.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _buildSummaryFooter(colors, session, repo, now),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAlertBanner(
    String message, {
    required IconData icon,
    required Color bg,
    required Color fg,
    required VoidCallback onClose,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(icon, color: fg, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: fg, fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onClose,
            icon: Icon(Icons.close, size: 18, color: fg),
          ),
        ],
      ),
    );
  }

  Widget _buildTopHeaderBar(
    ColorScheme colors,
    SessionController session,
    PharmacyRepository repo,
  ) {
    final supplierNames = <String>{
      for (final d in EgyptianDistributors.known) '${d.ar} - ${d.en}',
      for (final s in repo.suppliers)
        if ('${s['name'] ?? ''}'.trim().isNotEmpty) '${s['name']}'.trim(),
    }.toList();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (Navigator.of(context).canPop())
            IconButton(
              tooltip: t('رجوع', 'Back'),
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.arrow_back),
            ),
          SegmentedButton<SmartImportMode>(
            key: const ValueKey('smart-import-mode-selector'),
            segments: [
              ButtonSegment(
                value: SmartImportMode.nawakes,
                icon: const Icon(Icons.playlist_add_rounded, size: 18),
                label: Text(t('استيراد للنواقص', 'Import to Nawakes')),
              ),
              ButtonSegment(
                value: SmartImportMode.vendorInvoice,
                icon: const Icon(Icons.receipt_long_rounded, size: 18),
                label: Text(
                  t('فاتورة مشتريات ومخزون', 'Vendor Restock Invoice'),
                ),
              ),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => _switchMode(s.first),
          ),
          SizedBox(
            width: 240,
            child: Autocomplete<String>(
              optionsBuilder: (val) {
                final q = searchText(val.text);
                if (q.isEmpty) return supplierNames;
                return supplierNames.where((s) => searchText(s).contains(q));
              },
              fieldViewBuilder: (ctx, ctrl, focus, onSubmit) {
                if (ctrl.text != _vendorCtrl.text) {
                  ctrl.value = _vendorCtrl.value;
                }
                return TextField(
                  key: const ValueKey('smart-import-vendor-input'),
                  controller: _vendorCtrl,
                  focusNode: focus,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(
                      Icons.local_shipping_outlined,
                      size: 18,
                    ),
                    labelText: t(
                      'الموزع / المخزن (فارما أوفرسيز، ابن سينا...)',
                      'الموزع / المخزن',
                    ),
                  ),
                );
              },
              onSelected: (v) => setState(() => _vendorCtrl.text = v),
            ),
          ),
          if (_mode == SmartImportMode.vendorInvoice) ...[
            SizedBox(
              width: 155,
              child: TextField(
                key: const ValueKey('smart-import-ref-input'),
                controller: _invoiceRefCtrl,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: t('رقم الفاتورة', 'Invoice #'),
                ),
              ),
            ),
            SizedBox(
              width: 170,
              child: TextField(
                key: const ValueKey('smart-import-date-input'),
                controller: _invoiceDateCtrl,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: t('تاريخ الفاتورة', 'Invoice date'),
                  suffixIcon: IconButton(
                    tooltip: t('اختار من التقويم', 'Pick a date'),
                    icon: const Icon(Icons.calendar_month_outlined, size: 18),
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate:
                            DateTime.tryParse(_invoiceDateCtrl.text) ??
                            DateTime.now(),
                        firstDate: DateTime(2015),
                        lastDate: DateTime.now().add(const Duration(days: 1)),
                      );
                      if (picked != null) {
                        setState(
                          () => _invoiceDateCtrl.text = picked
                              .toIso8601String()
                              .substring(0, 10),
                        );
                      }
                    },
                  ),
                ),
              ),
            ),
            FilterChip(
              selected: _paidInFullCash,
              label: Text(t('سداد نقدي كامل', 'Paid Full Cash')),
              onSelected: (v) => setState(() {
                _paidInFullCash = v;
                if (v) {
                  _paidCtrl.text = _totalNetEgp.toStringAsFixed(2);
                } else {
                  _paidCtrl.text = '0';
                }
              }),
            ),
            if (!_paidInFullCash)
              SizedBox(
                width: 120,
                child: TextField(
                  controller: _paidCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: t('المدفوع (ج.م)', 'Paid (EGP)'),
                  ),
                ),
              ),
          ],
          FilledButton.tonalIcon(
            key: const ValueKey('smart-import-upload-btn'),
            onPressed: _parsing || _committing ? null : _pickFile,
            icon: const Icon(Icons.upload_file_rounded, size: 18),
            label: Text(t('رفع ملف / صورة', 'Upload File / Photo')),
          ),
          OutlinedButton.icon(
            key: const ValueKey('smart-import-paste-btn'),
            onPressed: _parsing || _committing ? null : _handleClipboardPaste,
            icon: const Icon(Icons.content_paste_rounded, size: 18),
            label: Text(t('لصق Ctrl+V', 'Paste Ctrl+V')),
          ),
          IconButton(
            tooltip: t('سجل الاستيراد', 'Import Audit Log'),
            onPressed: _showImportHistoryDialog,
            icon: Badge(
              isLabelVisible: repo.invoiceImports.isNotEmpty,
              label: Text('${repo.invoiceImports.length}'),
              child: const Icon(Icons.history_rounded),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyDropzone(ColorScheme colors) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant, width: 1.5),
      ),
      padding: const EdgeInsets.all(24),
      child: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: colors.primaryContainer.withValues(alpha: 0.65),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.document_scanner_rounded,
                    size: 46,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  t(
                    'الاستيراد الذكي للنواقص وفواتير شركات التوزيع ومخازن الأدوية',
                    'Smart Nawakes & Egyptian Distributor Invoice Importer',
                  ),
                  textAlign: TextAlign.center,
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                Text(
                  t(
                    'ارفع شيت إكسيل (.xlsx, .xls, .csv) أو صورة فاتورة (.png, .jpg, .webp) من فارما أوفرسيز، ابن سينا، إيفا فارما، المتحدة، أو أي مخزن أدوية — أو اضغط Ctrl+V للصق المباشر.',
                    'Upload an Excel/CSV sheet (.xlsx, .xls, .csv) or receipt photo (.png, .jpg, .webp) from Pharma Overseas, Ibn Sina, Eva Pharma, United, or any local Makhzan — or press Ctrl+V to paste directly.',
                  ),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final d in EgyptianDistributors.known)
                      ActionChip(
                        avatar: const Icon(Icons.bolt_rounded, size: 16),
                        label: Text('${d.ar} · ${d.en}'),
                        onPressed: () => setState(
                          () => _vendorCtrl.text = '${d.ar} - ${d.en}',
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 24),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: _pickFile,
                      icon: const Icon(Icons.folder_open_rounded),
                      label: Text(
                        t(
                          'اختيار ملف Excel / CSV أو صورة فاتورة',
                          'Choose Spreadsheet or Receipt Image',
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _handleClipboardPaste,
                      icon: const Icon(Icons.content_paste_go_rounded),
                      label: Text(
                        t(
                          'لصق من الحافظة (Ctrl+V)',
                          'Paste from Clipboard (Ctrl+V)',
                        ),
                      ),
                    ),
                    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS))
                      OutlinedButton.icon(
                        onPressed: _pickCameraPhoto,
                        icon: const Icon(Icons.camera_alt_outlined),
                        label: Text(t('تصوير الفاتورة', 'Take Photo')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Split-Screen Workspace
  // ---------------------------------------------------------------------------
  Widget _buildDesktopSplitWorkspace(ColorScheme colors, DateTime now) {
    return LayoutBuilder(
      builder: (ctx, box) {
        final leftWidth = (box.maxWidth * _splitRatio).clamp(
          300.0,
          box.maxWidth - 460.0,
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: leftWidth, child: _buildSourceViewerPanel(colors)),
            MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (details) {
                  setState(() {
                    final dir = Directionality.of(context) == TextDirection.rtl
                        ? -1.0
                        : 1.0;
                    _splitRatio =
                        ((_splitRatio * box.maxWidth + details.delta.dx * dir) /
                                box.maxWidth)
                            .clamp(0.26, 0.58);
                  });
                },
                child: SizedBox(
                  width: 12,
                  child: Center(
                    child: Container(
                      width: 4,
                      height: 48,
                      decoration: BoxDecoration(
                        color: colors.outlineVariant,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(child: _buildVerificationGridPanel(colors, now)),
          ],
        );
      },
    );
  }

  Widget _buildCompactWorkspace(ColorScheme colors, DateTime now) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<int>(
          segments: [
            ButtonSegment(
              value: 0,
              icon: const Icon(Icons.preview_outlined, size: 18),
              label: Text(t('المستند الأصلي', 'Source Document')),
            ),
            ButtonSegment(
              value: 1,
              icon: const Icon(Icons.fact_check_outlined, size: 18),
              label: Text(
                '${t('جدول المراجعة', 'Verification Grid')} (${_rows.length})',
              ),
            ),
          ],
          selected: {_compactTab},
          onSelectionChanged: (s) => setState(() => _compactTab = s.first),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: _compactTab == 0
              ? _buildSourceViewerPanel(colors)
              : _buildVerificationGridPanel(colors, now),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Left Panel: Source Document Viewer (Image Zoom/Rotate/Contrast OR Raw Sheet)
  // ---------------------------------------------------------------------------
  Widget _buildSourceViewerPanel(ColorScheme colors) {
    final doc = _document;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
            child: Row(
              children: [
                Icon(
                  doc?.sourceKind == SourceDocumentKind.image
                      ? Icons.image_outlined
                      : Icons.table_chart_outlined,
                  size: 18,
                  color: colors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    doc?.fileName ?? t('المستند المرفوع', 'Source Document'),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                if (doc?.sourceKind == SourceDocumentKind.image) ...[
                  IconButton(
                    tooltip: t('تدوير 90° يسار', 'Rotate 90° CCW'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(
                      () => _rotationQuarterTurns =
                          (_rotationQuarterTurns + 3) % 4,
                    ),
                    icon: const Icon(Icons.rotate_left_rounded, size: 19),
                  ),
                  IconButton(
                    tooltip: t('تدوير 90° يمين', 'Rotate 90° CW'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(
                      () => _rotationQuarterTurns =
                          (_rotationQuarterTurns + 1) % 4,
                    ),
                    icon: const Icon(Icons.rotate_right_rounded, size: 19),
                  ),
                  IconButton(
                    tooltip: t(
                      'توضيح الفواتير الباهتة',
                      'Boost Faint Receipt Contrast',
                    ),
                    visualDensity: VisualDensity.compact,
                    isSelected: _highContrastReceipt,
                    onPressed: () => setState(() {
                      _highContrastReceipt = !_highContrastReceipt;
                      _contrastScale = _highContrastReceipt ? 1.55 : 1.0;
                      _brightnessOffset = _highContrastReceipt ? 0.06 : 0.0;
                    }),
                    icon: Icon(
                      Icons.contrast_rounded,
                      size: 19,
                      color: _highContrastReceipt ? colors.primary : null,
                    ),
                  ),
                  IconButton(
                    tooltip: t('إعادة ضبط الزوم', 'Reset Zoom'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () =>
                        setState(() => _zoomCtrl.value = Matrix4.identity()),
                    icon: const Icon(
                      Icons.center_focus_strong_outlined,
                      size: 19,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (doc?.sourceKind == SourceDocumentKind.image &&
              _highContrastReceipt)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  Text(
                    t('التباين', 'Contrast'),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  Expanded(
                    child: Slider(
                      value: _contrastScale,
                      min: 0.8,
                      max: 2.2,
                      onChanged: (v) => setState(() => _contrastScale = v),
                    ),
                  ),
                  Text(
                    t('الإضاءة', 'Brightness'),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  Expanded(
                    child: Slider(
                      value: _brightnessOffset,
                      min: -0.25,
                      max: 0.25,
                      onChanged: (v) => setState(() => _brightnessOffset = v),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: doc == null
                ? Center(child: Text(t('لا يوجد مستند', 'No source document')))
                : doc.sourceKind == SourceDocumentKind.image
                ? _buildInteractiveImageViewer(doc)
                : _buildRawSpreadsheetViewer(doc, colors),
          ),
        ],
      ),
    );
  }

  Widget _buildInteractiveImageViewer(ParsedInvoiceDocument doc) {
    final c = _contrastScale;
    final b = _brightnessOffset * 255.0;
    final tOff = 128.0 * (1.0 - c) + b;
    final matrix = <double>[
      c,
      0,
      0,
      0,
      tOff,
      0,
      c,
      0,
      0,
      tOff,
      0,
      0,
      c,
      0,
      tOff,
      0,
      0,
      0,
      1,
      0,
    ];

    return Container(
      color: Colors.black87,
      child: InteractiveViewer(
        transformationController: _zoomCtrl,
        minScale: 0.5,
        maxScale: 6.0,
        child: Center(
          child: ColorFiltered(
            colorFilter: ColorFilter.matrix(matrix),
            child: RotatedBox(
              quarterTurns: _rotationQuarterTurns,
              child: Image.memory(
                doc.rawBytes,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    t(
                      'تعذر عرض معاينة الصورة',
                      'Unable to render image preview',
                    ),
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRawSpreadsheetViewer(
    ParsedInvoiceDocument doc,
    ColorScheme colors,
  ) {
    final sheet = doc.activeSheet;
    if (sheet == null || sheet.rawRows.isEmpty) {
      return Center(child: Text(t('الجدول فارغ', 'Spreadsheet is empty')));
    }
    final activeSourceRow =
        _activeRowIndex >= 0 && _activeRowIndex < _rows.length
        ? _rows[_activeRowIndex].source.sourceRowNumber
        : -1;
    final previewLimit = min(sheet.rawRows.length, 250);
    final maxCols = sheet.rawRows
        .take(previewLimit)
        .fold<int>(0, (m, r) => max(m, r.length));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (doc.sheets.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                for (var i = 0; i < doc.sheets.length; i++)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: ChoiceChip(
                      label: Text(doc.sheets[i].name),
                      selected: i == doc.activeSheetIndex,
                      onSelected: (_) => _switchSheet(i),
                    ),
                  ),
              ],
            ),
          ),
        if (sheet.headerRowIndex > 0)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            color: colors.primaryContainer.withValues(alpha: 0.4),
            child: Text(
              t(
                'تم اكتشاف صف العناوين تلقائياً عند السطر #${sheet.headerRowIndex + 1} (تم تخطي ${sheet.headerRowIndex} سطر عنوان للشركة)',
                'Auto-detected header at row #${sheet.headerRowIndex + 1} (skipped ${sheet.headerRowIndex} banner rows)',
              ),
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: colors.onPrimaryContainer,
              ),
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowHeight: 34,
                dataRowMinHeight: 30,
                dataRowMaxHeight: 38,
                columnSpacing: 14,
                horizontalMargin: 10,
                columns: [
                  const DataColumn(label: Text('#')),
                  for (var c = 0; c < maxCols; c++)
                    DataColumn(
                      label: Text(
                        sheet.headerRowIndex < sheet.rawRows.length &&
                                c <
                                    sheet
                                        .rawRows[sheet.headerRowIndex]
                                        .length &&
                                sheet
                                    .rawRows[sheet.headerRowIndex][c]
                                    .isNotEmpty
                            ? sheet.rawRows[sheet.headerRowIndex][c]
                            : 'Col ${c + 1}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
                rows: [
                  for (var r = 0; r < previewLimit; r++)
                    DataRow(
                      color: WidgetStatePropertyAll(
                        (r + 1) == activeSourceRow
                            ? colors.primaryContainer.withValues(alpha: 0.55)
                            : r == sheet.headerRowIndex
                            ? colors.secondaryContainer.withValues(alpha: 0.4)
                            : (r < sheet.headerRowIndex
                                  ? colors.surfaceContainerHighest.withValues(
                                      alpha: 0.35,
                                    )
                                  : null),
                      ),
                      cells: [
                        DataCell(
                          Text(
                            '${r + 1}',
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        for (var c = 0; c < maxCols; c++)
                          DataCell(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 180),
                              child: Text(
                                c < sheet.rawRows[r].length
                                    ? sheet.rawRows[r][c]
                                    : '',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: r == sheet.headerRowIndex
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Right Panel: Fast Verification Grid
  // ---------------------------------------------------------------------------
  Widget _buildVerificationGridPanel(ColorScheme colors, DateTime now) {
    final matchedCount = _rows
        .where((r) => r.currentStatus(_mode, now) == SmartRowStatus.matched)
        .length;
    final reviewCount = _rows
        .where((r) => r.currentStatus(_mode, now) == SmartRowStatus.needsReview)
        .length;
    final newCount = _rows
        .where((r) => r.currentStatus(_mode, now) == SmartRowStatus.newItem)
        .length;

    final visibleRows = _rows.where((r) => _matchesFilter(r, now)).toList();

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: 0.4),
              border: Border(bottom: BorderSide(color: colors.outlineVariant)),
            ),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _filterChip(
                  _RowFilter.all,
                  '${t('الكل', 'All')} (${_rows.length})',
                  null,
                ),
                _filterChip(
                  _RowFilter.needsReview,
                  '${t('مراجعة', 'Needs Review')} ($reviewCount)',
                  Colors.amber.shade700,
                ),
                _filterChip(
                  _RowFilter.newItem,
                  '${t('جديد', 'New Item')} ($newCount)',
                  Colors.blue.shade600,
                ),
                _filterChip(
                  _RowFilter.matched,
                  '${t('مطابق', 'Matched')} ($matchedCount)',
                  Colors.green.shade700,
                ),
                if (_priceAlertCount > 0)
                  _filterChip(
                    _RowFilter.priceChanged,
                    '${t('تغير سعر', 'Price Changed')} ($_priceAlertCount)',
                    Colors.deepOrange,
                  ),
                if (_shortDatedCount(now) > 0)
                  _filterChip(
                    _RowFilter.shortDated,
                    '${t('صلاحية قريبة', 'Short Expiry')} (${_shortDatedCount(now)})',
                    Colors.red.shade700,
                  ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  key: const ValueKey('approve-all-high-confidence'),
                  onPressed: matchedCount > 0
                      ? _approveAllHighConfidence
                      : null,
                  icon: const Icon(Icons.done_all_rounded, size: 17),
                  label: Text(
                    t(
                      'اعتماد كل الأصناف المؤكدة',
                      'Approve All High-Confidence Matches',
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            color: colors.surfaceContainerLow,
            child: Text(
              t(
                'اختصار لوحة المفاتيح: اضغط Enter في أي حقل لتأكيد السطر والانتقال فوراً إلى الصنف التالي غير المؤكد (أصفر / أزرق).',
                'Keyboard-first: Press Enter in any cell to confirm the active row and jump to the next unconfirmed Amber/Blue row.',
              ),
              style: TextStyle(fontSize: 11.5, color: colors.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: visibleRows.isEmpty
                ? Center(
                    child: Text(
                      t(
                        'لا توجد أصناف ضمن هذا الفلتر.',
                        'No rows match the selected filter.',
                      ),
                    ),
                  )
                : ListView.separated(
                    controller: _gridScrollCtrl,
                    padding: const EdgeInsets.all(10),
                    itemCount: visibleRows.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final row = visibleRows[idx];
                      return _VerificationRowCard(
                        key: ValueKey('smart-row-${row.index}'),
                        row: row,
                        mode: _mode,
                        now: now,
                        showCosts: context.read<SessionController>().isOwner,
                        isActive: row.index == _activeRowIndex,
                        primaryFocusNode: _focusForRow(row.index),
                        t: t,
                        onActivate: () =>
                            setState(() => _activeRowIndex = row.index),
                        onChanged: () => setState(_syncPaidIfFullCash),
                        onConfirmAndNext: () => _confirmRowAndJumpNext(row),
                        onSearchCatalog: () => _openFullCatalogPicker(row),
                        onRemove: () => setState(() {
                          _rows.remove(row);
                          _syncPaidIfFullCash();
                        }),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(_RowFilter value, String label, Color? dotColor) {
    return ChoiceChip(
      visualDensity: VisualDensity.compact,
      avatar: dotColor == null
          ? null
          : CircleAvatar(radius: 5, backgroundColor: dotColor),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: _filter == value,
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  // ---------------------------------------------------------------------------
  // Summary Footer
  // ---------------------------------------------------------------------------
  Widget _buildSummaryFooter(
    ColorScheme colors,
    SessionController session,
    PharmacyRepository repo,
    DateTime now,
  ) {
    final readyCount = _rows.where((r) => r.isReadyToCommit(_mode, now)).length;
    final shortCount = _shortDatedCount(now);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Wrap(
        spacing: 18,
        runSpacing: 10,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 18,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _footerKpi(
                t('إجمالي الأصناف', 'Total Items'),
                '$readyCount / ${_rows.length}',
                colors.primary,
              ),
              _footerKpi(
                t('العبوات + البونص', 'Units + Bonus'),
                '$_totalUnits + $_totalBonus',
                colors.secondary,
              ),
              _footerKpi(
                t('صافي الفاتورة', 'Total Net Value'),
                '${_totalNetEgp.toStringAsFixed(2)} ج.م',
                Colors.teal.shade700,
              ),
              if (_priceAlertCount > 0)
                _footerKpi(
                  t('سعر الجمهور اتغير', 'Price Alerts'),
                  '$_priceAlertCount',
                  Colors.deepOrange,
                ),
              if (shortCount > 0)
                _footerKpi(
                  t('تنبيهات الصلاحية', 'Expiry Alerts'),
                  '$shortCount',
                  Colors.red.shade700,
                ),
              if (!session.online && !session.demo)
                Chip(
                  avatar: const Icon(Icons.cloud_off, size: 16),
                  label: Text(
                    t('حفظ محلي ومزامنة تلقائية', 'Offline Queue Ready'),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
            ],
          ),
          FilledButton.icon(
            key: const ValueKey('smart-import-commit-btn'),
            onPressed: _committing || readyCount == 0
                ? null
                : _confirmAndCommit,
            icon: _committing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.cloud_upload_rounded),
            label: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
              child: Text(
                _mode == SmartImportMode.nawakes
                    ? t(
                        'تأكيد وإضافة للنواقص ($readyCount)',
                        'Confirm & Commit to Nawakes ($readyCount)',
                      )
                    : t(
                        'تأكيد وترحيل الفاتورة ($readyCount)',
                        'Confirm & Commit Invoice ($readyCount)',
                      ),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _footerKpi(String label, String value, Color accent) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: const TextStyle(fontSize: 11.5)),
        Text(
          value,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w800,
            color: accent,
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// Individual Verification Row Card (Inline Editable + Bilingual + Confidence UI)
// =============================================================================
class _VerificationRowCard extends StatefulWidget {
  final SmartReviewRow row;
  final SmartImportMode mode;
  final DateTime now;
  // Staff never see costs/discounts (the server strips them from their snapshot).
  final bool showCosts;
  final bool isActive;
  final FocusNode primaryFocusNode;
  final String Function(String ar, String en) t;
  final VoidCallback onActivate;
  final VoidCallback onChanged;
  final VoidCallback onConfirmAndNext;
  final VoidCallback onSearchCatalog;
  final VoidCallback? onRemove;

  const _VerificationRowCard({
    super.key,
    required this.row,
    required this.mode,
    required this.now,
    this.showCosts = true,
    required this.isActive,
    required this.primaryFocusNode,
    required this.t,
    required this.onActivate,
    required this.onChanged,
    required this.onConfirmAndNext,
    required this.onSearchCatalog,
    this.onRemove,
  });

  @override
  State<_VerificationRowCard> createState() => _VerificationRowCardState();
}

class _VerificationRowCardState extends State<_VerificationRowCard> {
  late final TextEditingController _qtyCtrl;
  late final TextEditingController _bonusCtrl;
  late final TextEditingController _pubPriceCtrl;
  late final TextEditingController _discCtrl;
  late final TextEditingController _extraCtrl;
  late final TextEditingController _taxCtrl;
  late final TextEditingController _netCostCtrl;
  late final TextEditingController _batchCtrl;
  late final TextEditingController _expiryCtrl;

  @override
  void initState() {
    super.initState();
    _qtyCtrl = TextEditingController(text: _fmtNum(widget.row.quantity));
    _bonusCtrl = TextEditingController(text: '${widget.row.bonus}');
    _pubPriceCtrl = TextEditingController(
      text: widget.row.publicPrice != null
          ? _fmtNum(widget.row.publicPrice!)
          : '',
    );
    _discCtrl = TextEditingController(
      text: widget.row.discountPct != null
          ? _fmtNum(widget.row.discountPct!)
          : '',
    );
    _netCostCtrl = TextEditingController(
      text: widget.row.netUnitCost != null
          ? _fmtNum(widget.row.netUnitCost!)
          : '',
    );
    _extraCtrl = TextEditingController(
      text: _fmtNum(widget.row.extraDiscountPct),
    );
    _taxCtrl = TextEditingController(text: _fmtNum(widget.row.taxPct));
    _batchCtrl = TextEditingController(text: widget.row.batchNumber);
    _expiryCtrl = TextEditingController(text: widget.row.expiry);
  }

  void _syncCalculatedFieldsFromModel() {
    final pText = widget.row.publicPrice != null
        ? _fmtNum(widget.row.publicPrice!)
        : '';
    if (_pubPriceCtrl.text != pText) _pubPriceCtrl.text = pText;
    final dText = widget.row.discountPct != null
        ? _fmtNum(widget.row.discountPct!)
        : '';
    if (_discCtrl.text != dText) _discCtrl.text = dText;
    final nText = widget.row.netUnitCost != null
        ? _fmtNum(widget.row.netUnitCost!)
        : '';
    if (_netCostCtrl.text != nText) _netCostCtrl.text = nText;
  }

  static String _fmtNum(double v) {
    if ((v - v.roundToDouble()).abs() < 1e-6) return '${v.round()}';
    return v
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _bonusCtrl.dispose();
    _pubPriceCtrl.dispose();
    _discCtrl.dispose();
    _extraCtrl.dispose();
    _taxCtrl.dispose();
    _netCostCtrl.dispose();
    _batchCtrl.dispose();
    _expiryCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.row;
    final t = widget.t;
    final colors = Theme.of(context).colorScheme;
    final status = r.currentStatus(widget.mode, widget.now);

    final (statusColor, statusLabel) = switch (status) {
      SmartRowStatus.matched => (
        Colors.green.shade700,
        t('مطابق (مؤكد)', 'Matched'),
      ),
      SmartRowStatus.needsReview => (
        Colors.amber.shade800,
        t('يحتاج مراجعة', 'Needs Review'),
      ),
      SmartRowStatus.newItem => (
        Colors.blue.shade700,
        t('صنف جديد', 'New Item'),
      ),
    };

    final expired = r.isExpiredAt(widget.now);
    final shortDated = r.isShortDatedAt(widget.now);

    return GestureDetector(
      onTap: widget.onActivate,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: widget.isActive
              ? colors.primaryContainer.withValues(alpha: 0.22)
              : colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: widget.isActive
                ? colors.primary
                : statusColor.withValues(alpha: 0.55),
            width: widget.isActive ? 1.8 : 1.1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top Row: Extracted Item Name + Status Badge + Catalog Match Resolver
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: statusColor.withValues(alpha: 0.5),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            r.confirmed
                                ? Icons.verified_rounded
                                : status == SmartRowStatus.matched
                                ? Icons.check_circle_outline
                                : status == SmartRowStatus.needsReview
                                ? Icons.warning_amber_rounded
                                : Icons.fiber_new_rounded,
                            size: 15,
                            color: statusColor,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '#${r.source.sourceRowNumber} · $statusLabel',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: statusColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 340),
                      child: SelectableText(
                        r.source.itemName,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                          backgroundColor: r.source.confidence.itemName < 0.78
                              ? Colors.amber.withValues(alpha: 0.28)
                              : null,
                        ),
                      ),
                    ),
                    if (r.source.confidence.itemName < 0.78)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(start: 4),
                        child: Tooltip(
                          message:
                              'دقة القراءة: ${(r.source.confidence.itemName * 100).round()}%',
                          child: Icon(
                            Icons.visibility_outlined,
                            size: 16,
                            color: Colors.amber.shade800,
                          ),
                        ),
                      ),
                  ],
                ),
                // Safety & Financial Alert Pills
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (r.bonus > 0 && widget.showCosts)
                      _badge(
                        '${t('التكلفة الفعلية:', 'Eff. Cost:')} ${r.effectiveUnitCost.toStringAsFixed(2)} ج.م',
                        Colors.teal.shade700,
                      ),
                    if (r.hasPriceChange)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _badge(
                            'سعر الجمهور اتغير (${r.catalogPublicPrice!.toStringAsFixed(2)} ← ${r.publicPrice!.toStringAsFixed(2)})',
                            Colors.deepOrange,
                          ),
                          if (widget.mode == SmartImportMode.vendorInvoice) ...[
                            const SizedBox(width: 4),
                            FilterChip(
                              visualDensity: VisualDensity.compact,
                              selected: r.updateCatalogPrice,
                              label: Text(
                                t('تحديث السعر', 'Update DB Price'),
                                style: const TextStyle(fontSize: 11),
                              ),
                              onSelected: (v) {
                                r.setManualPriceUpdateToggle(v);
                                widget.onChanged();
                              },
                            ),
                          ],
                        ],
                      ),
                    if (expired)
                      _badge(
                        t('منتهي الصلاحية!', 'EXPIRED!'),
                        Colors.red.shade800,
                      )
                    else if (shortDated)
                      _badge(
                        t('صلاحية قريبة (< 6 شهور)', 'Short-Dated (< 6 mo)'),
                        Colors.orange.shade900,
                      ),
                    IconButton(
                      tooltip: t(
                        'تأكيد والانتقال للتالي (Enter)',
                        'Confirm & Next (Enter)',
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onConfirmAndNext,
                      icon: Icon(
                        r.confirmed
                            ? Icons.check_circle_rounded
                            : Icons.check_circle_outline_rounded,
                        color: r.confirmed
                            ? Colors.green.shade700
                            : colors.primary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            // Say exactly what to review and how to clear it.
            if (status == SmartRowStatus.needsReview)
              Container(
                key: ValueKey('review-reasons-${r.index}'),
                width: double.infinity,
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final reason in r.reviewReasons(
                      widget.mode,
                      widget.now,
                    ))
                      Text(
                        '• $reason',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.amber.shade900,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    const SizedBox(height: 2),
                    Text(
                      'لو كله صح دوسي علامة ✓ اللي في ركن الكارت. لو الصنف غلط دوسي «بحث بالكتالوج» واختاري الصح.',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            // Catalog Match / Candidate Selector / New Item Auto-Create Row
            _buildCatalogMatchBar(colors),
            const SizedBox(height: 8),
            // Inline Editable Fields Row
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _editableCell(
                  width: 82,
                  focusNode: widget.primaryFocusNode,
                  controller: _qtyCtrl,
                  label: t('الكمية', 'Qty'),
                  confidence: r.source.confidence.quantity,
                  numeric: true,
                  onChanged: (v) {
                    final parsed = SmartInvoiceParser.parseNumber(v);
                    if (parsed != null && parsed >= 0) {
                      r.quantity = parsed;
                      widget.onChanged();
                    }
                  },
                ),
                _editableCell(
                  width: 74,
                  controller: _bonusCtrl,
                  label: t('البونص', 'Bonus'),
                  confidence: r.source.confidence.bonus,
                  numeric: true,
                  onChanged: (v) {
                    final parsed = SmartInvoiceParser.parseNumber(v)?.round();
                    if (parsed != null && parsed >= 0) {
                      r.bonus = parsed;
                      widget.onChanged();
                    }
                  },
                ),
                _editableCell(
                  width: 102,
                  controller: _pubPriceCtrl,
                  label: t('سعر الجمهور', 'Public Price'),
                  confidence: r.source.confidence.publicPrice,
                  numeric: true,
                  onChanged: (v) {
                    r.updatePublicPrice(SmartInvoiceParser.parseNumber(v));
                    _syncCalculatedFieldsFromModel();
                    widget.onChanged();
                  },
                ),
                if (widget.showCosts) ...[
                  _editableCell(
                    width: 82,
                    controller: _discCtrl,
                    label: t('الخصم %', 'Disc %'),
                    confidence: r.source.confidence.discountPct,
                    numeric: true,
                    onChanged: (v) {
                      r.updateDiscountPct(SmartInvoiceParser.parseNumber(v));
                      _syncCalculatedFieldsFromModel();
                      widget.onChanged();
                    },
                  ),
                  _editableCell(
                    width: 76,
                    controller: _extraCtrl,
                    label: t('إضافي %', 'Extra %'),
                    confidence: 1,
                    numeric: true,
                    onChanged: (v) {
                      r.updateExtraDiscountPct(
                        SmartInvoiceParser.parseNumber(v),
                      );
                      _syncCalculatedFieldsFromModel();
                      widget.onChanged();
                    },
                  ),
                  _editableCell(
                    width: 76,
                    controller: _taxCtrl,
                    label: t('ضريبة % (0 معفي)', 'Tax % (0 = exempt)'),
                    confidence: 1,
                    numeric: true,
                    onChanged: (v) {
                      r.updateTaxPct(SmartInvoiceParser.parseNumber(v));
                      _syncCalculatedFieldsFromModel();
                      widget.onChanged();
                    },
                  ),
                  _editableCell(
                    width: 102,
                    controller: _netCostCtrl,
                    label: t('سعر الصيدلي', 'Net Cost'),
                    confidence: r.source.confidence.netUnitCost,
                    numeric: true,
                    onChanged: (v) {
                      r.updateNetUnitCost(SmartInvoiceParser.parseNumber(v));
                      _syncCalculatedFieldsFromModel();
                      widget.onChanged();
                    },
                  ),
                ],
                if (widget.mode == SmartImportMode.vendorInvoice) ...[
                  _editableCell(
                    width: 112,
                    controller: _batchCtrl,
                    label: t('التشغيلة', 'Batch'),
                    confidence: r.source.confidence.batchNumber,
                    onChanged: (v) {
                      r.batchNumber = v.trim();
                      widget.onChanged();
                    },
                  ),
                  _editableCell(
                    width: 110,
                    controller: _expiryCtrl,
                    label: t('الصلاحية MM/YYYY', 'Exp MM/YYYY'),
                    confidence: r.source.confidence.expiry,
                    highlightError: r.normalizedIsoExpiry == null || expired,
                    onChanged: (v) {
                      r.expiry = SmartInvoiceParser.normalizeExpiryDisplay(v);
                      widget.onChanged();
                    },
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    '${t('الإجمالي:', 'Line Net:')} ${r.lineNetTotalEgp.toStringAsFixed(2)} ج.م',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                if (widget.onRemove != null)
                  IconButton(
                    key: ValueKey('smart-row-remove-${r.index}'),
                    tooltip: t('حذف السطر ده', 'Remove this row'),
                    icon: const Icon(Icons.delete_outline, size: 20),
                    onPressed: widget.onRemove,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCatalogMatchBar(ColorScheme colors) {
    final r = widget.row;
    final t = widget.t;

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (r.matchedProduct != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.link_rounded,
                  size: 16,
                  color: Colors.green.shade700,
                ),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 290),
                  child: Text(
                    '${r.matchedProduct!.name} (${t('جمهور:', 'Pub:')} ${(r.matchedProduct!.priceFor(r.matchedProduct!.pack) / 100.0).toStringAsFixed(2)} · ${t('رصيد:', 'Stock:')} ${r.matchedProduct!.currentPacks})',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                InkWell(
                  onTap: () {
                    r.selectProduct(null);
                    widget.onChanged();
                  },
                  child: const Icon(Icons.close, size: 15),
                ),
              ],
            ),
          )
        else if (r.candidates.isNotEmpty)
          SizedBox(
            width: 320,
            child: DropdownButtonFormField<String>(
              initialValue: null,
              isDense: true,
              isExpanded: true,
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                labelText: t(
                  'اختر من أقرب ${r.candidates.length} بدائل بالكتالوج',
                  'Select from top ${r.candidates.length} close matches',
                ),
              ),
              items: [
                for (final c in r.candidates)
                  DropdownMenuItem(
                    value: c.product.id,
                    child: Text(
                      '${c.concentrationMismatch ? "⚠️ [تركيز مختلف] " : ""}${c.product.name} (${(c.score * 100).round()}%)',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: c.concentrationMismatch
                            ? Colors.deepOrange
                            : null,
                      ),
                    ),
                  ),
              ],
              onChanged: (id) {
                if (id == null) return;
                final picked = r.candidates
                    .firstWhere((c) => c.product.id == id)
                    .product;
                r.selectProduct(picked);
                _syncCalculatedFieldsFromModel();
                widget.onChanged();
              },
            ),
          ),
        TextButton.icon(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          ),
          onPressed: widget.onSearchCatalog,
          icon: const Icon(Icons.manage_search_rounded, size: 17),
          label: Text(
            t('بحث بالكتالوج', 'Search Catalog'),
            style: const TextStyle(fontSize: 12),
          ),
        ),
        if (r.matchedProduct == null)
          FilterChip(
            key: ValueKey('auto-create-toggle-${r.index}'),
            visualDensity: VisualDensity.compact,
            selected: r.autoCreateNewProduct,
            selectedColor: Colors.blue.withValues(alpha: 0.22),
            avatar: Icon(
              Icons.add_box_outlined,
              size: 16,
              color: Colors.blue.shade700,
            ),
            label: Text(
              t('إنشاء تلقائي كصنف جديد', 'Auto-Create New Product'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            onSelected: (v) {
              r.autoCreateNewProduct = v;
              widget.onChanged();
            },
          ),
      ],
    );
  }

  Widget _editableCell({
    required double width,
    required TextEditingController controller,
    required String label,
    required double confidence,
    required ValueChanged<String> onChanged,
    FocusNode? focusNode,
    bool numeric = false,
    bool highlightError = false,
  }) {
    final lowConf = confidence < 0.80;
    final field = SizedBox(
      width: width,
      child: TextField(
        focusNode: focusNode,
        controller: controller,
        onTap: widget.onActivate,
        keyboardType: numeric
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
        decoration: InputDecoration(
          isDense: true,
          filled: lowConf || highlightError,
          fillColor: highlightError
              ? Colors.red.withValues(alpha: 0.12)
              : (lowConf ? Colors.amber.withValues(alpha: 0.22) : null),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 8,
          ),
          labelText: label,
          labelStyle: const TextStyle(fontSize: 11),
          enabledBorder: (lowConf || highlightError)
              ? OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(
                    color: highlightError
                        ? Colors.red.shade600
                        : Colors.amber.shade800,
                    width: 1.3,
                  ),
                )
              : null,
        ),
        onChanged: onChanged,
        onSubmitted: (_) => widget.onConfirmAndNext(),
      ),
    );

    if (!lowConf) return field;
    return Tooltip(
      message:
          '${widget.t('ثقة القراءة الضوئية منخفضة', 'Low OCR Confidence')}: ${(confidence * 100).round()}% — ${widget.t('يرجى المراجعة', 'Please verify')}',
      child: field,
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
