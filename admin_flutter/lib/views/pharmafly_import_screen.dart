import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/constants.dart';
import '../core/session_controller.dart';
import '../data/pharmafly_importer.dart';
import '../data/pharmacy_repository.dart';
import '../data/pharmacy_rules.dart';
import '../providers/app_provider.dart';

class PharmaflyImportScreen extends StatefulWidget {
  const PharmaflyImportScreen({super.key});

  @override
  State<PharmaflyImportScreen> createState() => _PharmaflyImportScreenState();
}

class _PharmaflyImportScreenState extends State<PharmaflyImportScreen> {
  PharmaflyEntityType? _overrideType;
  bool _busy = false;
  PharmaflyImportProgress? _progress;
  String? _syncStatus;
  String? _errorMessage;
  // Files in the batch that were recognised but deliberately not imported.
  final List<String> _skipped = [];
  final List<PharmaflyImportResult> _results = [];

  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;

  String _typeLabel(PharmaflyEntityType type) => switch (type) {
    PharmaflyEntityType.items => t('تقرير الأصناف (takreer el asnaf)', 'Items / Catalog (takreer el asnaf)'),
    PharmaflyEntityType.stock => t('تقرير المخزون (tkreer el makhzoon)', 'Inventory / Stock (tkreer el makhzoon)'),
    PharmaflyEntityType.expiry => t('تقرير الصلاحية (enteha2 el sala7eiia)', 'Expiry & Batches (enteha2 el sala7eiia)'),
    PharmaflyEntityType.sales => t('تقرير المبيعات (el mabee3at)', 'Sales & Returns (el mabee3at)'),
    PharmaflyEntityType.purchases => t('تقرير المشتريات (takrer moshtaraiat)', 'Purchases (takrer moshtaraiat)'),
  };

  Future<void> _pickAndImport() async {
    final session = context.read<SessionController>();
    final repo = session.repository;
    if (repo == null || !repo.owner) return;

    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
    );
    if (files.isEmpty || !mounted) return;

    setState(() {
      _busy = true;
      _errorMessage = null;
      _skipped.clear();
      _syncStatus = null;
      _progress = null;
    });

    final batchResults = <PharmaflyImportResult>[];
    final failures = <String>[];
    try {
      // Catalog first so stock/expiry convert packs:units with the real pack size.
      final ordered = [...files]
        ..sort((a, b) => importOrder(a.name).compareTo(importOrder(b.name)));
      for (final f in ordered) {
        final length = await f.length();
        if (length != null && length > 20 * 1024 * 1024) {
          throw ArgumentError(
            t('حجم الملف يتجاوز ٢٠ ميجابايت: ${f.name}', 'File exceeds 20 MB limit: ${f.name}'),
          );
        }
        final bytes = await f.readAsBytes();
        // One file failing must not stop the rest of the batch: the files
        // already imported are saved, so show them and keep going.
        try {
          final res = await PharmaflyImporter.importFile(
            fileName: f.name,
            bytes: bytes,
            repo: repo,
            overrideType: _overrideType,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
          );
          batchResults.add(res);
        } on PharmaflySkipped catch (e) {
          _skipped.add('${f.name}: ${e.message}');
        } catch (e) {
          failures.add('${f.name}: ${userErrorText(e)}');
        }
      }

      if (!mounted) return;
      setState(() {
        _results.insertAll(0, batchResults);
        _progress = null;
        if (failures.isNotEmpty) _errorMessage = failures.join('\n');
      });

      if (!session.demo && batchResults.isNotEmpty) {
        setState(() {
          _syncStatus = t('جاري رفع البيانات للسحابة...', 'Syncing imported records to cloud...');
        });
        await session.sync();
        if (mounted) {
          setState(() {
            _syncStatus = session.online
                ? t('تمت المزامنة مع السحابة بنجاح.', 'Synced to cloud successfully.')
                : t(
                    'تم الحفظ محلياً؛ سيتم الرفع للسحابة تلقائياً عند توفر الاتصال.',
                    'Saved locally; will sync to cloud automatically when online.',
                  );
          });
        }
      }
    } catch (e) {
      if (mounted) setState(() => _errorMessage = userErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _downloadErrors(PharmaflyImportResult result) async {
    final csv = result.toErrorCsv();
    await FilePicker.saveFile(
      fileName: '${result.fileName}_errors.csv',
      bytes: Uint8List.fromList(utf8.encode(csv)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    final colors = Theme.of(context).colorScheme;
    final brightness = Theme.of(context).brightness;

    if (!session.isOwner) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            t(
              'هذه الصفحة متاحة لمدير الصيدلية فقط.',
              'This page is restricted to the Pharmacy Manager.',
            ),
          ),
        ),
      );
    }

    final totalImported = _results.fold<int>(0, (s, r) => s + r.importedCount);
    final totalUpdated = _results.fold<int>(0, (s, r) => s + r.updatedCount);
    final totalErrors = _results.fold<int>(0, (s, r) => s + r.errors.length);

    return Scaffold(
      appBar: AppBar(
        title: Text(t('استيراد بيانات فارمافلاي', 'Import PharmaFly Data')),
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 600 ? 16 : 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: colors.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        t(
                          'استيراد بضغطة واحدة مع مزامنة سحابية تلقائية',
                          'One-Click Import with Automatic Cloud Sync',
                        ),
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        t(
                          'ارفع ملفات .xlsx أو .csv من فارمافلاي (الأصناف، المخزون، الصلاحية، المبيعات، المشتريات). يتم اكتشاف الأعمدة العربية والإنجليزية تلقائياً وتحديث السجلات الحالية بدون تكرار.',
                          'Upload PharmaFly .xlsx or .csv files (Items, Stock, Expiry, Sales, Purchases). Arabic & English headers are detected automatically and existing records are upserted without duplicates.',
                        ),
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: 300,
                            child: DropdownButtonFormField<PharmaflyEntityType?>(
                              initialValue: _overrideType,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: t('نوع التقرير', 'Report Type'),
                              ),
                              items: [
                                DropdownMenuItem(
                                  value: null,
                                  child: Text(
                                    t('اكتشاف تلقائي من الأعمدة', 'Auto-detect from headers'),
                                  ),
                                ),
                                for (final type in PharmaflyEntityType.values)
                                  DropdownMenuItem(
                                    value: type,
                                    child: Text(_typeLabel(type)),
                                  ),
                              ],
                              onChanged: _busy
                                  ? null
                                  : (v) => setState(() => _overrideType = v),
                            ),
                          ),
                          FilledButton.icon(
                            key: const ValueKey('one-click-pharmafly-upload'),
                            onPressed: _busy ||
                                    session.repository?.counter != true
                                ? null
                                : _pickAndImport,
                            icon: _busy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.cloud_upload_outlined),
                            label: Text(
                              _busy
                                  ? t('جاري الاستيراد...', 'Importing...')
                                  : t('اختيار ورفع ملفات فارمافلاي', 'Select & Import PharmaFly Files'),
                            ),
                          ),
                        ],
                      ),
                      if (session.repository?.counter != true) ...[
                        const SizedBox(height: 12),
                        Text(
                          t(
                            'الاستيراد بيغيّر المخزون، فلازم يتعمل من جهاز متفعّل ككاشير. الجهاز ده للمراجعة بس دلوقتي: فعّله من الإعدادات ← أجهزة الكاشير.',
                            'Imports change stock, so run them on a counter device. This device is review-only: activate it in Settings → Counter devices.',
                          ),
                          key: const ValueKey('pharmafly-import-counter-hint'),
                          style: TextStyle(color: colors.error),
                        ),
                      ],
                      if (undatedItemCount(session.repository) > 0 && !_busy) ...[
                        const SizedBox(height: 12),
                        Text(
                          t(
                            '${undatedItemCount(session.repository)} صنف ليهم رصيد من غير تاريخ صلاحية. هيتباعوا عادي بس محتاجين مراجعة: استورد تقرير انتهاء الصلاحية، أو سجل التاريخ من المخزون.',
                            '${undatedItemCount(session.repository)} items have stock with no expiry date. They can still be sold but need review: import the expiry report, or enter the date from Inventory.',
                          ),
                          key: const ValueKey('pharmafly-import-undated-hint'),
                          style: TextStyle(color: colors.tertiary),
                        ),
                      ],
                      if (_progress != null) ...[
                        const SizedBox(height: 16),
                        LinearProgressIndicator(value: _progress!.fraction),
                        const SizedBox(height: 8),
                        Text(
                          '${_progress!.fileName} · ${_typeLabel(_progress!.entityType)} · ${_progress!.processedRows} / ${_progress!.totalRows} (${(_progress!.fraction * 100).toStringAsFixed(0)}%)',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                      if (_syncStatus != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.statusPalette(
                              session.online ? AppColors.statusDelivered : AppColors.statusNew,
                              brightness,
                            ).background,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _syncStatus!,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppColors.statusPalette(
                                session.online ? AppColors.statusDelivered : AppColors.statusNew,
                                brightness,
                              ).foreground,
                            ),
                          ),
                        ),
                      ],
                      if (_skipped.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          key: const ValueKey('pharmafly-import-skipped'),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: colors.tertiaryContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _skipped.join('\n'),
                            style: TextStyle(color: colors.onTertiaryContainer),
                          ),
                        ),
                      ],
                      if (_errorMessage != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: colors.errorContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _errorMessage!,
                            style: TextStyle(color: colors.onErrorContainer),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (_results.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _statCard(
                        context,
                        t('سجلات جديدة', 'New Imported'),
                        '$totalImported',
                        AppColors.statusDelivered,
                      ),
                      _statCard(
                        context,
                        t('تم تحديثها (Upsert)', 'Updated (Upsert)'),
                        '$totalUpdated',
                        AppColors.primary,
                      ),
                      _statCard(
                        context,
                        t('صفوف بها أخطاء', 'Failed Rows'),
                        '$totalErrors',
                        totalErrors > 0 ? AppColors.statusCancelled : AppColors.statusDelivered,
                      ),
                    ],
                  ),
                  if (session.repository != null) ...[
                    const SizedBox(height: 16),
                    Builder(
                      builder: (context) {
                        final repo = session.repository!;
                        final now = repo.clock();
                        final validProducts = repo.products
                            .where(
                              (p) =>
                                  p.data['is_active'] != false &&
                                  isValidProductName(p.name),
                            )
                            .toList();
                        final inStockCount = validProducts
                            .where((p) => p.usable(now) > 0)
                            .length;
                        final undatedCount = undatedItemCount(repo);
                        final docsCount = repo.documents.length;
                        return Container(
                          key: const ValueKey('pharmafly-live-summary'),
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: colors.outlineVariant),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                t(
                                  'ملخص بيانات الصيدلية الحالية على الجهاز',
                                  'Current Pharmacy Data Summary on Device',
                                ),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                t(
                                  'إجمالي الأصناف: ${validProducts.length} · أصناف برصيد متاح: $inStockCount · بدون صلاحية: $undatedCount · إجمالي الفواتير: $docsCount',
                                  'Products: ${validProducts.length} · In stock: $inStockCount · Undated: $undatedCount · Documents: $docsCount',
                                ),
                                style: TextStyle(color: colors.onSurfaceVariant),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                  const SizedBox(height: 20),
                  for (final r in _results)
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colors.outlineVariant),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    r.fileName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15,
                                    ),
                                  ),
                                  Text(
                                    '${_typeLabel(r.entityType)} · ${t('إجمالي الصفوف', 'Total')}: ${r.totalRows} · ${t('جديد', 'New')}: ${r.importedCount} · ${t('محدّث', 'Updated')}: ${r.updatedCount} · ${t('أخطاء', 'Errors')}: ${r.errors.length}',
                                    style: TextStyle(color: colors.onSurfaceVariant),
                                  ),
                                ],
                              ),
                              if (r.errors.isNotEmpty)
                                OutlinedButton.icon(
                                  onPressed: () => _downloadErrors(r),
                                  icon: const Icon(Icons.download),
                                  label: Text(
                                    t('تحميل سجل الأخطاء (CSV)', 'Download Error Log'),
                                  ),
                                ),
                            ],
                          ),
                          if (r.errors.isNotEmpty) ...[
                            const Divider(height: 20),
                            for (final e in r.errors.take(25))
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                child: Text(
                                  '${t('صف', 'Row')} ${e.rowNumber} [${e.identifier}]: ${e.reason}',
                                  style: TextStyle(
                                    color: colors.error,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            if (r.errors.length > 25)
                              Text(
                                t(
                                  '... و ${r.errors.length - 25} خطأ إضافي (حمّل ملف CSV للتفاصيل الكاملة)',
                                  '... and ${r.errors.length - 25} more errors (download CSV for full log)',
                                ),
                                style: TextStyle(color: colors.onSurfaceVariant),
                              ),
                          ],
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statCard(
    BuildContext context,
    String label,
    String value,
    Color color,
  ) {
    final palette = AppColors.status(context, color);
    return Container(
      width: 200,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: palette.foreground,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
              color: palette.foreground,
              fontWeight: FontWeight.w700,
              fontSize: 22,
            ),
          ),
        ],
      ),
    );
  }
}

/// Import order for a multi-file pick: catalog → stock → expiry → sales →
/// purchases, matched on the standard PharmaFly export file names.
int importOrder(String fileName) {
  final n = fileName.toLowerCase();
  if (n.contains('asnaf') && !n.contains('matba3')) return 0;
  if (n.contains('makhzoon')) return 1;
  if (n.contains('sala7')) return 2;
  if (n.contains('mabee3')) return 3;
  if (n.contains('moshtar')) return 4;
  return 5;
}

/// How many catalog items hold stock whose expiry date is still unknown.
int undatedItemCount(PharmacyRepository? repo) =>
    repo?.products
        .where(
          (p) =>
              p.data['is_active'] != false &&
              p.batches.any(
                (b) =>
                    b['expiry_date'] == null &&
                    ((b['quantity'] as num?) ?? 0) > 0,
              ),
        )
        .length ??
    0;
