import 'package:file_picker/file_picker.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/session_controller.dart';
import '../../data/offer_matcher.dart';
import '../../services/supplier_offer_parser.dart';
import '../../services/invoice_ocr_service.dart';
import '../../services/xlsx_writer.dart';
import '../../services/smart_invoice_parser.dart';
import 'package:uuid/uuid.dart';

class OffersComparatorScreen extends StatefulWidget {
  const OffersComparatorScreen({super.key});
  @override
  State<OffersComparatorScreen> createState() => _OffersComparatorScreenState();
}

class _OffersComparatorScreenState extends State<OffersComparatorScreen> {
  final targets = <NawakesTarget>[];
  final offers = <ExtractedOffer>[];
  final failedImages = <(String, Uint8List)>[];
  bool busy = false;
  bool dragging = false;
  String status = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final repo = context.read<SessionController>().repository;
      if (repo != null && mounted) {
        setState(() => targets.addAll(currentNawakes(repo.drafts)));
      }
    });
  }

  Future<void> _addScreenshots() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return;
    final inputs = <(String, Uint8List)>[];
    for (final file in files) {
      inputs.add((file.name, await file.readAsBytes()));
    }
    await _analyze(inputs);
  }

  Future<void> _analyze(List<(String, Uint8List)> inputs) async {
    if (inputs.isEmpty) return;
    final firstNewOffer = offers.length;
    // Read before the long analysis await so results are saved even if the
    // screen was closed meanwhile.
    final repo = context.read<SessionController>().repository;
    setState(() {
      busy = true;
      status = 'جاري تحليل 0 من ${inputs.length}…';
    });
    var done = 0;
    for (var i = 0; i < inputs.length; i += 3) {
      final chunk = inputs.skip(i).take(3).toList();
      final results = await Future.wait(
        chunk.map((entry) async {
          try {
            return await SupplierOfferParser.parseImage(entry.$1, entry.$2);
          } catch (e) {
            return e;
          }
        }),
      );
      for (var j = 0; j < results.length; j++) {
        final result = results[j];
        if (result is OfferExtraction) {
          offers.addAll(result.offers);
        } else {
          if (!failedImages.any((entry) => entry.$1 == chunk[j].$1)) {
            failedImages.add(chunk[j]);
          }
        }
        done++;
      }
      if (mounted) {
        setState(() => status = 'جاري تحليل $done من ${inputs.length}…');
      }
    }
    if (repo != null) {
      final batchId = const Uuid().v4();
      final successful = offers.skip(firstNewOffer).toList();
      if (successful.isNotEmpty) {
        try {
          await repo.saveSupplierOffers(
            batchId,
            successful
                .map(
                  (o) => {
                    'drug_name': o.drugName,
                    'normalized_name': normalizeOfferText(
                      o.drugNameEn.isEmpty ? o.drugName : o.drugNameEn,
                    ),
                    'supplier_name': o.supplier,
                    'source_app': o.sourceApp,
                    'discount_percentage': o.discount,
                    'net_price': o.netPrice,
                    'public_price': o.publicPrice,
                    'bonus_offer': o.bonusOffer,
                    'effective_net_price': o.effectiveNet,
                    'confidence': o.confidence,
                  },
                )
                .toList(),
            sourceSummary: 'دفعة صور',
          );
        } catch (e) {
          if (mounted) {
            setState(() => status = 'العروض اتحللت، بس السجل ماتحفظش: $e');
          }
        }
      }
    }
    if (mounted) {
      setState(() {
        busy = false;
        if (!status.startsWith('Offers analyzed')) {
          status = failedImages.isEmpty
              ? 'اتحلل ${offers.length} عرض.'
              : 'اتحلل ${offers.length} عرض. فشل: ${failedImages.map((file) => file.$1).join(', ')}';
        }
      });
    }
  }

  Future<void> _retryFailed() async {
    final retry = List<(String, Uint8List)>.from(failedImages);
    failedImages.clear();
    await _analyze(retry);
  }

  Future<void> _pasteNawakes() async {
    final c = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('الصق قائمة النواقص'),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: c,
            minLines: 6,
            maxLines: 12,
            decoration: const InputDecoration(
              hintText: 'PANADOL EXTRA 24TAB x3',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text),
            child: const Text('إضافة'),
          ),
        ],
      ),
    );
    if (text == null) return;
    setState(() {
      for (final line in text.split(RegExp(r'[\r\n\t]+'))) {
        final value = line.trim();
        if (value.isEmpty) continue;
        final parsed = RegExp(
          r'^(.*?)(?:\s+(?:x|×)\s*(\d+))?$',
        ).firstMatch(value)!;
        targets.add(
          NawakesTarget(
            id: 'paste-${DateTime.now().microsecondsSinceEpoch}-${targets.length}',
            name: parsed[1]!.trim(),
            quantity: int.tryParse(parsed[2] ?? '') ?? 1,
          ),
        );
      }
    });
  }

  Future<void> _addNawakesSheet() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'xls', 'csv'],
    );
    if (files.isEmpty) return;
    final file = files.first;
    try {
      final parsed = SmartInvoiceParser.parseSpreadsheet(
        fileName: file.name,
        bytes: await file.readAsBytes(),
      );
      setState(
        () => targets.addAll(
          parsed.ocrRows.map(
            (row) => NawakesTarget(
              id: 'sheet-${DateTime.now().microsecondsSinceEpoch}-${targets.length}',
              name: row.itemName,
              quantity: row.quantity.round(),
            ),
          ),
        ),
      );
      setState(
        () => status =
            'اتحمل ${parsed.ocrRows.length} صنف نواقص من ${file.name}.',
      );
    } catch (e) {
      if (mounted) setState(() => status = 'مقدرناش نقرا ${file.name}: $e');
    }
  }

  Future<void> _addOfferSheet() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'xls', 'csv'],
    );
    if (files.isEmpty) return;
    final file = files.first;
    try {
      final parsed = SmartInvoiceParser.parseSpreadsheet(
        fileName: file.name,
        bytes: await file.readAsBytes(),
      );
      final extracted = parsed.ocrRows
          .map(
            (row) => ExtractedOffer(
              id: 'sheet-${DateTime.now().microsecondsSinceEpoch}-${offers.length}',
              drugName: row.itemName,
              drugNameEn: row.itemName,
              supplier: row.vendor.isEmpty ? file.name : row.vendor,
              sourceApp: row.vendor.isEmpty ? file.name : row.vendor,
              discount: row.discountPct,
              netPrice: row.netUnitCost,
              publicPrice: row.publicPrice,
              bonusOffer: row.bonus > 0
                  ? '${row.quantity.round()}+${row.bonus}'
                  : '',
              confidence: .8,
            ),
          )
          .toList();
      setState(() {
        offers.addAll(extracted);
        status = 'اتحمل ${extracted.length} عرض من ${file.name}.';
      });
      await _saveHistory(extracted, file.name);
    } catch (e) {
      if (mounted) setState(() => status = 'مقدرناش نقرا ${file.name}: $e');
    }
  }

  Future<void> _saveHistory(List<ExtractedOffer> values, String source) async {
    final repo = context.read<SessionController>().repository;
    if (repo == null || values.isEmpty) return;
    await repo.saveSupplierOffers(
      const Uuid().v4(),
      values
          .map(
            (o) => {
              'drug_name': o.drugName,
              'normalized_name': normalizeOfferText(
                o.drugNameEn.isEmpty ? o.drugName : o.drugNameEn,
              ),
              'supplier_name': o.supplier,
              'source_app': o.sourceApp,
              'discount_percentage': o.discount,
              'net_price': o.netPrice,
              'public_price': o.publicPrice,
              'bonus_offer': o.bonusOffer,
              'effective_net_price': o.effectiveNet,
              'confidence': o.confidence,
            },
          )
          .toList(),
      sourceSummary: source,
    );
  }

  Future<void> _addManual() async {
    final name = TextEditingController(),
        supplier = TextEditingController(),
        price = TextEditingController(),
        discount = TextEditingController(),
        bonus = TextEditingController();
    final result = await showDialog<ExtractedOffer>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إضافة عرض'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              const SizedBox(height: 4),
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'اسم الصنف'),
              ),
              TextField(
                controller: supplier,
                decoration: const InputDecoration(
                  labelText: 'المورد / التطبيق',
                ),
              ),
              TextField(
                controller: price,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'السعر الصافي (ج.م)',
                ),
              ),
              TextField(
                controller: discount,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'الخصم %'),
              ),
              TextField(
                controller: bonus,
                decoration: const InputDecoration(labelText: 'البونص (10+1)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              ctx,
              ExtractedOffer(
                id: 'manual-${DateTime.now().microsecondsSinceEpoch}',
                drugName: name.text,
                drugNameEn: name.text,
                supplier: supplier.text,
                netPrice: double.tryParse(price.text),
                discount: double.tryParse(discount.text),
                bonusOffer: bonus.text,
              ),
            ),
            child: const Text('إضافة'),
          ),
        ],
      ),
    );
    if (result != null && result.drugName.isNotEmpty) {
      setState(() => offers.add(result));
    }
  }

  Future<void> _pasteScreenshot() async {
    final payload = await InvoiceOcrService.readClipboardPayload();
    if (payload.imageBytes != null) {
      await _analyze([
        (payload.fileName ?? 'pasted-offer.png', payload.imageBytes!),
      ]);
    } else if (payload.tableText != null && mounted) {
      setState(() {
        for (final line in payload.tableText!.split(RegExp(r'[\r\n]+'))) {
          final cells = line.split('\t').map((cell) => cell.trim()).toList();
          if (cells.isNotEmpty && cells.first.isNotEmpty) {
            targets.add(
              NawakesTarget(
                id: 'paste-${DateTime.now().microsecondsSinceEpoch}-${targets.length}',
                name: cells.first,
              ),
            );
          }
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final matches = OfferMatcher.match(
      targets,
      offers.map((o) => o.value).toList(),
    );
    final history =
        context.read<SessionController>().repository?.supplierOffers ??
        const <Map<String, dynamic>>[];
    // The page frame (openPharmacyPage) already shows the title bar.
    return Scaffold(
      body: DropTarget(
        onDragEntered: (_) => setState(() => dragging = true),
        onDragExited: (_) => setState(() => dragging = false),
        onDragDone: (details) async {
          setState(() => dragging = false);
          final inputs = <(String, Uint8List)>[];
          for (final file in details.files) {
            if (RegExp(
              r'\.(png|jpe?g|webp)$',
              caseSensitive: false,
            ).hasMatch(file.name)) {
              inputs.add((file.name, await file.readAsBytes()));
            }
          }
          await _analyze(inputs);
        },
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyV, control: true):
                _pasteScreenshot,
          },
          child: Focus(
            autofocus: true,
            child: Container(
              decoration: dragging
                  ? BoxDecoration(
                      border: Border.all(
                        color: Theme.of(context).colorScheme.primary,
                        width: 2,
                      ),
                    )
                  : null,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: busy
                              ? null
                              : () => setState(
                                  () => targets.addAll(
                                    currentNawakes(
                                      context
                                              .read<SessionController>()
                                              .repository
                                              ?.drafts ??
                                          [],
                                    ),
                                  ),
                                ),
                          icon: const Icon(Icons.refresh),
                          label: const Text('تحميل نواقص البرنامج الحالية'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _pasteNawakes,
                          icon: const Icon(Icons.content_paste),
                          label: const Text('لصق النواقص'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _pasteScreenshot,
                          icon: const Icon(Icons.paste),
                          label: const Text('لصق صورة (Ctrl+V)'),
                        ),
                        OutlinedButton.icon(
                          onPressed: busy ? null : _addScreenshots,
                          icon: const Icon(Icons.image),
                          label: const Text('إضافة صور العروض'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _addManual,
                          icon: const Icon(Icons.add),
                          label: const Text('عرض يدوي'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final text = offers
                                .map(
                                  (o) =>
                                      '${o.drugName} | ${o.supplier} | ${o.effectiveNet ?? '-'} EGP',
                                )
                                .join('\n');
                            await Clipboard.setData(ClipboardData(text: text));
                          },
                          icon: const Icon(Icons.copy),
                          label: const Text('نسخ العروض'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final grouped = <String, List<String>>{};
                            for (final row in matches) {
                              final offer = row.winner;
                              if (offer == null) continue;
                              final lines = grouped.putIfAbsent(
                                offer.supplier,
                                () => [],
                              );
                              lines.add(
                                '${lines.length + 1}) ${row.target.name} — ${row.target.quantity} علبة${offer.discount == null ? '' : ' (${offer.discount}% discount)'}${offer.bonusOffer.isEmpty ? '' : ' (${offer.bonusOffer})'}',
                              );
                            }
                            final text = grouped.entries
                                .map(
                                  (entry) =>
                                      '*طلبية من ${entry.key}*\n${entry.value.join('\n')}',
                                )
                                .join('\n\n');
                            await Clipboard.setData(ClipboardData(text: text));
                            if (mounted) {
                              setState(() => status = 'الطلبية اتنسخت.');
                            }
                          },
                          icon: const Icon(Icons.chat_outlined),
                          label: const Text('نسخ للواتساب'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final rows = <List<Object?>>[
                              [
                                'المورد',
                                'الصنف',
                                'Quantity',
                                'السعر الصافي',
                                'الخصم %',
                                'البونص',
                                'الصافي الفعلي',
                              ],
                              for (final row in matches)
                                if (row.winner != null)
                                  [
                                    row.winner!.supplier,
                                    row.target.name,
                                    row.target.quantity,
                                    row.winner!.netPrice ?? '',
                                    row.winner!.discount ?? '',
                                    row.winner!.bonusOffer,
                                    row.winner!.effectiveNet,
                                  ],
                            ];
                            final bytes = XlsxWriter.write(
                              rows,
                              rightToLeft: targets.any(
                                (t) =>
                                    RegExp(r'[\u0600-\u06ff]').hasMatch(t.name),
                              ),
                            );
                            await FilePicker.saveFile(
                              fileName: 'supplier-orders.xlsx',
                              bytes: bytes,
                              mimeType:
                                  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
                              type: FileType.custom,
                              allowedExtensions: ['xlsx'],
                            );
                          },
                          icon: const Icon(Icons.download_outlined),
                          label: const Text('تصدير إكسل'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _addNawakesSheet,
                          icon: const Icon(Icons.table_view),
                          label: const Text('رفع ملف نواقص (إكسل / CSV)'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _addOfferSheet,
                          icon: const Icon(Icons.upload_file_outlined),
                          label: const Text('رفع ملف عروض (إكسل / CSV)'),
                        ),
                      ],
                    ),
                  ),
                  if (dragging)
                    const Padding(
                      padding: EdgeInsets.all(8),
                      child: Text('اسحب صور عروض الموردين هنا'),
                    ),
                  if (status.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(status),
                    ),
                  if (failedImages.isNotEmpty)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: busy ? null : _retryFailed,
                        icon: const Icon(Icons.refresh),
                        label: Text(
                          'إعادة المحاولة لـ ${failedImages.length} صورة',
                        ),
                      ),
                    ),
                  if (busy) const LinearProgressIndicator(),
                  Expanded(
                    child: ListView(
                      children: [
                        if (targets.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text(
                              'ضيف أصناف النواقص علشان تقارن عروض الموردين.',
                            ),
                          ),
                        ...matches.map(
                          (row) => Card(
                            margin: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 5,
                            ),
                            child: ExpansionTile(
                              title: Text(
                                '${row.target.name} · ${row.target.quantity}',
                              ),
                              subtitle: Text(() {
                                if (row.winner != null) {
                                  return 'أفضل عرض · ${row.winner!.supplier} · ${row.winner!.effectiveNet.toStringAsFixed(2)} ج.م';
                                }
                                final earlier =
                                    history
                                        .where(
                                          (h) => OfferMatcher.namesMatch(
                                            '${h['normalized_name'] ?? h['drug_name']}',
                                            row.target.name,
                                          ),
                                        )
                                        .toList()
                                      ..sort(
                                        (a, b) => '${b['recorded_at'] ?? ''}'
                                            .compareTo(
                                              '${a['recorded_at'] ?? ''}',
                                            ),
                                      );
                                if (earlier.isEmpty) return 'مفيش عرض مطابق';
                                final last = earlier.first;
                                return 'آخر أفضل عرض: ${last['supplier_name'] ?? last['source_app'] ?? ''} · ${last['effective_net_price'] ?? ''} ج.م · ${last['recorded_at'] ?? ''}';
                              }()),
                              leading: Icon(
                                row.winner == null
                                    ? Icons.remove_circle_outline
                                    : Icons.verified,
                                color: row.winner == null
                                    ? Colors.grey
                                    : Colors.green,
                              ),
                              children: row.offers
                                  .map(
                                    (o) => ListTile(
                                      title: Text(o.supplier),
                                      subtitle: Text(
                                        '${o.discount == null ? '' : '${o.discount}% · '}${o.bonusOffer}',
                                      ),
                                      trailing: Text(
                                        o.effectiveNet.isFinite
                                            ? '${o.effectiveNet.toStringAsFixed(2)} ج.م'
                                            : '—',
                                      ),
                                    ),
                                  )
                                  .toList(),
                            ),
                          ),
                        ),
                        if (offers.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(
                              'عروض مش متطابقة: ${offers.where((o) => !matches.any((m) => m.offers.any((v) => v.id == o.id))).map((o) => o.drugName).join(', ')}',
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
