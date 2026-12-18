import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../core/supabase_service.dart';
import '../data/document_labels.dart';
import '../data/import_service.dart';
import '../data/ledger.dart';
import '../data/pharmacy_repository.dart';
import '../data/pharmacy_rules.dart';
import '../providers/app_provider.dart';
import '../services/receipt_service.dart';
import '../services/daily_backup_service.dart';
import '../core/workflow_guide.dart';
import '../widgets/counter_controls.dart';
import '../services/smart_invoice_parser.dart';
import '../widgets/pharmacy_shortcuts.dart';
import 'pharmafly_import_screen.dart';
import 'purchase_invoice_screen.dart';
import 'smart_invoice_importer_screen.dart';
import 'supplier_offers/offers_comparator_screen.dart';

class WorkbenchScreen extends StatefulWidget {
  final WorkbenchSection initialSection;
  const WorkbenchScreen({
    super.key,
    this.initialSection = WorkbenchSection.invoices,
  });
  @override
  State<WorkbenchScreen> createState() => _WorkbenchScreenState();
}

class _WorkbenchScreenState extends State<WorkbenchScreen> {
  bool working = false;
  String search = '';
  String _invoiceFilter = 'all'; // all | sales | purchases | other
  int _invoicePage = 0;
  static const int _invoicePageSize = 50;
  int _mirrorLimit = 50;
  String archiveSearch = '';

  // Cached lookup maps & memoized computations so 22k products / 69k docs stay instant.
  List<Product>? _choicesProducts;
  Map<String, String> _choicesCache = const {};
  Map<String, String> _productNamesCache = const {};

  List<Json>? _invDocsSource;
  int _invDocsLen = -1;
  String? _invSearchKey;
  String? _invFilterKey;
  List<Json> _invFilteredCache = const [];

  List<Json>? _shortageDocsSource;
  int _shortageDocsLen = -1;
  Map<String, List<({DateTime at, int units})>> _saleEventsByProduct = const {};
  Map<String, DateTime> _firstSaleByProduct = const {};

  List<Json>? _reportsDocsSource;
  int _reportsDocsLen = -1;
  List<Product>? _reportsProductsSource;
  ({
    Map<String, int> totals,
    num margin,
    int unknown,
    num stockCostValue,
    int unknownCostUnits,
  })?
  _reportsCache;

  void _ensureProductCaches() {
    final products = repo.products;
    if (identical(_choicesProducts, products)) return;
    _choicesProducts = products;
    final unitWord = t('وحدة', 'units');
    _choicesCache = {
      for (final p in products)
        p.id: '${p.name} · ${p.data['strength'] ?? ''} · ${p.pack} $unitWord',
    };
    _productNamesCache = {for (final p in products) p.id: p.name};
  }

  String _productName(Object? id) {
    _ensureProductCaches();
    return _productNamesCache['$id'] ?? 'صنف';
  }

  List<Json> _filteredInvoices(List<Json> docs) {
    if (identical(_invDocsSource, docs) &&
        _invDocsLen == docs.length &&
        _invSearchKey == search &&
        _invFilterKey == _invoiceFilter) {
      return _invFilteredCache;
    }
    final q = normalize(search);
    final result = <Json>[];
    for (var i = docs.length - 1; i >= 0; i--) {
      final d = docs[i];
      final type = '${d['type'] ?? ''}';
      final okFilter = switch (_invoiceFilter) {
        'sales' => type == 'sale' || type == 'pharmafly_sale',
        'purchases' =>
          type == 'purchase' ||
              type == 'pharmafly_purchase' ||
              type == 'stock_receipt',
        'other' =>
          type != 'sale' &&
              type != 'pharmafly_sale' &&
              type != 'purchase' &&
              type != 'pharmafly_purchase' &&
              type != 'stock_receipt',
        _ => true,
      };
      if (!okFilter) continue;
      if (q.isNotEmpty) {
        final lineNames = d['lines'] is List
            ? (d['lines'] as List)
                  .whereType<Map>()
                  .map((l) => '${l['name'] ?? _productNamesCache[l['product_id']] ?? ''}')
                  .join(' ')
            : '';
        final haystack = normalize(
          '${documentTitle(d)} ${shortDocumentRef(d)} ${d['supplier_name'] ?? ''} '
          '${d['customer_name'] ?? ''} ${d['customer_phone'] ?? ''} '
          '${d['invoice_date'] ?? ''} ${d['sale_date'] ?? ''} '
          '${d['reason'] ?? ''} $lineNames',
        );
        if (!haystack.contains(q)) continue;
      }
      result.add(d);
    }
    _invDocsSource = docs;
    _invDocsLen = docs.length;
    _invSearchKey = search;
    _invFilterKey = _invoiceFilter;
    return _invFilteredCache = result;
  }

  void _ensureShortageIndex() {
    final docs = repo.documents;
    if (identical(_shortageDocsSource, docs) && _shortageDocsLen == docs.length) {
      return;
    }
    final events = <String, List<({DateTime at, int units})>>{};
    final firstSale = <String, DateTime>{};
    final docsById = <String, Json>{};
    for (final d in docs) {
      final id = '${d['id'] ?? ''}';
      if (id.isNotEmpty) docsById[id] = d;
    }
    for (final d in docs) {
      final type = d['type'];
      if (type == 'sale') {
        final at = DateTime.tryParse('${d['at'] ?? d['sale_date'] ?? ''}');
        if (at == null) continue;
        for (final l in (d['lines'] as List? ?? const []).whereType<Map>()) {
          final pid = '${l['product_id'] ?? ''}';
          if (pid.isEmpty) continue;
          final units =
              ((l['quantity'] as num?)?.toInt() ?? 0) *
              ((l['unit_size'] as num?)?.toInt() ?? 1);
          events.putIfAbsent(pid, () => []).add((at: at, units: units));
          final prev = firstSale[pid];
          if (prev == null || at.isBefore(prev)) firstSale[pid] = at;
        }
      } else if (type == 'customer_return') {
        final at = DateTime.tryParse('${d['at'] ?? ''}');
        final original = docsById['${d['original_id'] ?? ''}'];
        final lines = original?['lines'];
        final idx = d['line_index'] as int?;
        if (at == null ||
            lines is! List ||
            idx == null ||
            idx < 0 ||
            idx >= lines.length) {
          continue;
        }
        final pid = '${(lines[idx] as Map)['product_id'] ?? ''}';
        if (pid.isEmpty) continue;
        final qty = (d['quantity'] as num?)?.toInt() ?? 0;
        events.putIfAbsent(pid, () => []).add((at: at, units: -qty));
      }
    }
    _shortageDocsSource = docs;
    _shortageDocsLen = docs.length;
    _saleEventsByProduct = events;
    _firstSaleByProduct = firstSale;
  }

  ({
    Map<String, int> totals,
    num margin,
    int unknown,
    num stockCostValue,
    int unknownCostUnits,
  })
  _computeReportsSummary() {
    final docs = repo.documents;
    final products = repo.products;
    if (identical(_reportsDocsSource, docs) &&
        _reportsDocsLen == docs.length &&
        identical(_reportsProductsSource, products) &&
        _reportsCache != null) {
      return _reportsCache!;
    }
    final returnsByDocLine = <(String, int), List<Json>>{};
    final totals = <String, int>{};
    for (final d in docs) {
      final type = '${d['type'] ?? ''}';
      totals[type] = (totals[type] ?? 0) + ((d['total_minor'] as num?)?.toInt() ?? 0);
      if (type == 'customer_return') {
        final origId = '${d['original_id'] ?? ''}';
        final lineIndex = d['line_index'] as int?;
        if (origId.isNotEmpty && lineIndex != null) {
          returnsByDocLine.putIfAbsent((origId, lineIndex), () => []).add(d);
        }
      }
    }
    num margin = 0;
    var unknown = 0;
    for (final d in docs) {
      if (d['type'] != 'sale') continue;
      final docId = '${d['id'] ?? ''}';
      final lines = d['lines'] as List? ?? const [];
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i] as Json;
        final value = knownLineMargin(
          l,
          returnsByDocLine[(docId, i)] ?? const [],
        );
        if (value == null) {
          unknown++;
        } else {
          margin += value;
        }
      }
    }
    num stockCostValue = 0;
    var unknownCostUnits = 0;
    for (final p in products) {
      for (final b in p.batches) {
        final qty = (b['quantity'] as num?)?.toInt() ?? 0;
        final cost = b['cost_minor'] as num?;
        if (cost == null) {
          unknownCostUnits += qty;
        } else {
          stockCostValue += qty * cost;
        }
      }
    }
    _reportsDocsSource = docs;
    _reportsDocsLen = docs.length;
    _reportsProductsSource = products;
    return _reportsCache = (
      totals: totals,
      margin: margin,
      unknown: unknown,
      stockCostValue: stockCostValue,
      unknownCostUnits: unknownCostUnits,
    );
  }
  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;
  String fieldLabel(String key) {
    final labels = key.split(' / ');
    if (labels.length != 2) return key;
    var arabic = labels.last;
    if (labels.first.contains('YYYY-MM-DD')) arabic += ' (YYYY-MM-DD)';
    if (labels.first.contains('EGP')) arabic += ' (جنيه)';
    return t(arabic, labels.first);
  }

  PharmacyRepository get repo => context.read<SessionController>().repository!;
  Future<void> run(Future<void> Function() action) async {
    if (working) return;
    setState(() => working = true);
    try {
      await action();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(t('تم الحفظ', 'Saved'))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userErrorText(e))));
      }
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<Map<String, String>?> form(
    String title,
    Map<String, String> fields, {
    Map<String, Map<String, String>> choices = const {},
  }) async {
    final controllers = {
      for (final e in fields.entries)
        e.key: TextEditingController(text: e.value),
    };
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final e in controllers.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: choices.containsKey(e.key)
                        ? DropdownButtonFormField<String>(
                            initialValue: e.value.text.isEmpty
                                ? null
                                : e.value.text,
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: fieldLabel(e.key),
                            ),
                            items: choices[e.key]!.entries
                                .map(
                                  (o) => DropdownMenuItem(
                                    value: o.key,
                                    child: Text(
                                      o.value,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (v) => e.value.text = v ?? '',
                          )
                        : TextField(
                            controller: e.value,
                            obscureText:
                                e.key.contains('password') ||
                                e.key.contains('كلمة'),
                            decoration: InputDecoration(
                              labelText: fieldLabel(e.key),
                            ),
                            maxLines: e.key.contains('lines') ? 5 : 1,
                          ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('إلغاء', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, {
              for (final e in controllers.entries)
                e.key: _numericOrText(e.value.text.trim()),
            }),
            child: Text(t('مراجعة وحفظ', 'Review and save')),
          ),
        ],
      ),
    );
    for (final c in controllers.values) {
      c.dispose();
    }
    return result;
  }

  String _cleanNum(String raw) => raw
      .replaceAllMapped(
        RegExp('[٠-٩]'),
        (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
      )
      .replaceAll('٫', '.')
      .replaceAll(',', '')
      .trim();

  /// Numbers typed with Arabic digits («٣», «١٢٫٥») become «3», «12.5» so
  /// every form field parses them; other text is kept as typed.
  String _numericOrText(String raw) {
    final cleaned = _cleanNum(raw);
    return RegExp(r'^-?\d+(\.\d+)?$').hasMatch(cleaned) ? cleaned : raw;
  }

  int _parseInt(String? v, String fieldName) {
    final cleaned = _cleanNum(v ?? '');
    final parsed = int.tryParse(cleaned);
    if (parsed == null) {
      throw ArgumentError('اكتب عدد صحيح في خانة $fieldName.');
    }
    return parsed;
  }

  int amount(String? v) {
    final cleaned = _cleanNum(v ?? '');
    final n = num.tryParse(cleaned);
    if (n == null) throw ArgumentError('اكتب مبلغ صحيح.');
    return piastres(n);
  }
  Future<void> saveFile(String name, List<int> bytes) async {
    final path = await FilePicker.saveFile(
      fileName: name,
      bytes: Uint8List.fromList(bytes),
    );
    if (path == null) {
      throw StateError(t('تم إلغاء التصدير', 'Export cancelled'));
    }
  }

  String money(num n) => '${(n / 100).toStringAsFixed(2)} ج.م';
  Map<String, String> get productChoices {
    _ensureProductCaches();
    return _choicesCache;
  }
  Future<void> supplier() async {
    final f = await form(t('مورد جديد', 'New supplier'), {
      'Name / الاسم': '',
      'Phone / هاتف': '',
      'Representative / المندوب': '',
    });
    if (f == null) return;
    await repo.saveSupplier({
      'id': repo.uuid(),
      'name': f.values.first,
      'phone': f.values.elementAt(1),
      'representative': f.values.last,
    });
  }

  Future<void> product({Json? photo}) async {
    final fields = Map<String, dynamic>.from(photo?['fields'] as Map? ?? {});
    final recognized =
        fields['Recognized lines / النص المستخرج'] as String? ?? '';
    final barcode = fields['Barcode / باركود'] as String? ?? '';
    if (barcode.isNotEmpty &&
        repo.products.any((p) => p.data['barcode'] == barcode) &&
        mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t(
              'ملحوظة: الباركود ده متسجل على صنف تاني. هيتحفظ عادي، وعند السكان هتختاري الصنف من قائمة.',
              'Note: this barcode is already used by another item. It will be saved; scanning will ask which item.',
            ),
          ),
        ),
      );
    }
    final f = await form(
      t('صنف جديد — بدون مخزون', 'New product — no opening stock'),
      {
        'Name / الاسم': recognized.split('\n').first,
        'Arabic name / الاسم العربي': '',
        'Barcode / باركود': barcode,
        'Strength / التركيز': '',
        'Form / الشكل': '',
        'Manufacturer / الشركة': '',
        'Pack units / وحدات العلبة': '1',
        'Strip units / وحدات الشريط': '',
        'Price per base unit / سعر الوحدة': '',
        'Minimum units / حد الطلب': '5',
        'Target units / المخزون المستهدف': '10',
        'Exact pack price EGP / سعر العلبة (اختياري)': '',
        'Exact strip price EGP / سعر الشريط (اختياري)': '',
      },
    );
    if (f == null) return;
    final v = f.values.toList();
    await repo.saveProduct({
      'id': repo.uuid(),
      'name': v[0],
      'name_ar': v[1],
      'barcode': v[2],
      'strength': v[3],
      'dosage_form': v[4],
      'manufacturer': v[5],
      'pack_units': int.parse(v[6]),
      'strip_units': v[7].isEmpty ? null : int.parse(v[7]),
      'price_minor': amount(v[8]),
      'min_stock_alert': int.parse(v[9]),
      'target_units': int.parse(v[10]),
      if (v[11].isNotEmpty) 'pack_price_minor': amount(v[11]),
      if (v[12].isNotEmpty) 'strip_price_minor': amount(v[12]),
    });
  }

  Future<void> purchase({Json? initial}) async {
    if (repo.suppliers.isEmpty || repo.products.isEmpty) {
      throw StateError(
        t('ضيف مورد وصنف الأول', 'Add a supplier and product first.'),
      );
    }
    final supplierLabel = t('المورد', 'Supplier'),
        referenceLabel = t('رقم الفاتورة', 'Invoice reference');
    final f = await form(
      t('فاتورة / طلب شراء', 'Purchase invoice / order'),
      {
        supplierLabel: initial?['party_id'] as String? ?? '',
        referenceLabel: initial?['reference'] as String? ?? '',
        'Invoice discount EGP / خصم':
            '${(initial?['discount_minor'] as int? ?? 0) / 100}',
        'Paid EGP / المدفوع': '${(initial?['paid_minor'] as int? ?? 0) / 100}',
      },
      choices: {
        supplierLabel: {
          for (final s in repo.suppliers)
            s['id'] as String: s['name'] as String,
        },
      },
    );
    if (f == null) return;
    final existingLines = [...(initial?['lines'] as List? ?? []).cast<Json>()];
    final lines = <Json>[];
    var adding = true;
    while (adding && mounted) {
      final pLabel = t('الصنف', 'Product');
      final previous = existingLines.isEmpty
          ? <String, dynamic>{}
          : existingLines.removeAt(0);
      final l = await form(
        t(
          'بند فاتورة — حدد وحدات العلبة أو الشريط صراحة',
          'Invoice line — explicitly specify pack/strip unit size',
        ),
        {
          pLabel: previous['product_id'] as String? ?? '',
          'Purchased units count / عدد عبوات الشراء':
              '${previous['quantity'] ?? ''}',
          'Bonus base units / بونص وحدات': '${previous['bonus'] ?? 0}',
          'Cost per selected unit EGP / سعر وحدة الشراء':
              previous['unit_price_minor'] == null
              ? ''
              : '${(previous['unit_price_minor'] as int) / 100}',
          'Line discount EGP / خصم البند':
              '${(previous['discount_minor'] as int? ?? 0) / 100}',
          'Batch / التشغيلة': previous['batch_number'] as String? ?? '',
          'Expiry YYYY-MM-DD / صلاحية':
              previous['expiry_date'] as String? ?? '',
          'Unit size in base units / وحدات العبوة':
              '${previous['unit_size'] ?? 1}',
        },
        choices: {pLabel: productChoices},
      );
      if (l != null) {
        final v = l.values.toList();
        if (v[0].trim().isEmpty) {
          throw ArgumentError(t('اختار الصنف الأول.', 'Select a product first.'));
        }
        lines.add({
          'product_id': v[0],
          'quantity': _parseInt(v[1], 'الكمية'),
          'bonus': v[2].isEmpty ? 0 : _parseInt(v[2], 'البونص'),
          'unit_price_minor': v[3].isEmpty ? null : amount(v[3]),
          'discount_minor': v[4].isEmpty ? 0 : amount(v[4]),
          'batch_number': v[5],
          'expiry_date': ImportService.date(_cleanNum(v[6])),
          'unit_size': v[7].isEmpty ? 1 : _parseInt(v[7], 'وحدات العبوة'),
        });
      }
      if (existingLines.isNotEmpty) continue;
      if (!mounted) return;
      adding =
          await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(t('بنود الفاتورة', 'Invoice lines')),
              content: Text(
                lines
                    .map(
                      (l) =>
                          '${productChoices[l['product_id']]} × ${l['quantity']} + ${l['bonus']}',
                    )
                    .join('\n'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t('مراجعة وحفظ مسودة', 'Review and save draft')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t('إضافة بند', 'Add line')),
                ),
              ],
            ),
          ) ??
          false;
    }
    if (lines.isEmpty) return;
    await repo.saveDraft({
      'id': initial?['id'] ?? repo.uuid(),
      'type': 'purchase',
      'party_id': f[supplierLabel],
      'reference': f[referenceLabel],
      'discount_minor': amount(f.values.elementAt(2)),
      'paid_minor': amount(f.values.elementAt(3)),
      'lines': lines,
      'attachment_id': initial?['attachment_id'],
      'at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> receive(Json draft) async {
    if ((draft['lines'] as List).any(
      (l) =>
          l['unit_price_minor'] == null ||
          l['expiry_date'] == null ||
          (l['batch_number'] as String? ?? '').isEmpty,
    )) {
      await purchase(initial: draft);
      throw StateError(
        t(
          'كمّل التكلفة ورقم التشغيلة وتاريخ الصلاحية من الفاتورة الأصلية. بعدها اضغط «استلام» تاني.',
          'Complete actual invoice costs, batches and expiry, then select Receive again.',
        ),
      );
    }
    final f = await form(
      t(
        'تأكيد الاستلام الفعلي — اكتب رقم الفاتورة',
        'Confirm physical receipt — enter invoice reference',
      ),
      {'Reference / رقم الفاتورة': ''},
    );
    if (f == null) return;
    if (f.values.first != draft['reference']) {
      throw ArgumentError('رقم الفاتورة مش مطابق.');
    }
    await repo.receivePurchase({
      ...draft,
      'id': repo.fulfillmentId(draft['id'] as String),
      'draft_id': draft['id'],
    });
    // Mark source draft after the immutable receipt is committed.
    await repo.markDraftReceived(draft);
  }

  Future<void> payment() async {
    final type = t('نوع الحركة', 'Movement type');
    final customers = await SupabaseService.instance.fetchCustomers();
    final parties = {
      if (repo.owner)
        'cash': t('نقدية الصيدلية — للمصروف فقط', 'Pharmacy cash — expense only'),
      if (repo.owner)
        for (final s in repo.suppliers)
          s['id'] as String: '${s['name']} · ${t('مورد', 'supplier')}',
      for (final c in customers) c.id: '${c.name} · ${c.phone}',
    };
    final f = await form(
      t('نقدية وحسابات', 'Cash and accounts'),
      {
        type: repo.owner ? 'supplier_payment' : 'customer_payment',
        'Party ID / كود المورد أو العميل': '',
        'Amount EGP / المبلغ': '',
        'Reason / السبب': '',
        'Invoice allocation / فاتورة (اختياري)': '',
      },
      choices: {
        type: repo.owner
            ? {
                'supplier_payment': t('سداد مورد', 'Supplier payment'),
                'customer_payment': t('تحصيل عميل', 'Customer payment'),
                'customer_refund': t('رد نقدية لعميل', 'Customer refund'),
                'supplier_refund': t('استرداد من المورد', 'Supplier refund'),
                'expense': t('مصروف', 'Expense'),
              }
            : {'customer_payment': t('تحصيل عميل', 'Customer payment')},
        'Party ID / كود المورد أو العميل': parties,
        'Invoice allocation / فاتورة (اختياري)': {
          '': t('غير مخصص — حركة حساب', 'Unallocated account movement'),
          for (final d in repo.documents.reversed
              .where(
                (d) => const {
                  'sale',
                  'purchase',
                  'customer_return',
                  'supplier_return',
                }.contains(d['type']),
              )
              .take(200))
            d['id'] as String: documentTitle(d),
        },
      },
    );
    if (f == null) return;
    await repo.recordPayment(
      partyId: f.values.elementAt(1),
      amount: amount(f.values.elementAt(2)),
      type: f.values.first,
      reason: f.values.elementAt(3),
      originalId: f.values.last.isEmpty ? null : f.values.last,
    );
  }

  Future<void> returnDocument(Json doc) async {
    final line = t('بند الفاتورة', 'Invoice line'),
        disposition = t('حالة المرتجع', 'Return disposition'),
        qtyLabel = t(
          'الكمية (بنفس وحدة البيع في الفاتورة)',
          'Quantity (same unit as on the invoice)',
        );
    final docLines = (doc['lines'] as List).cast<Map>();
    int unitSizeOf(String index) =>
        (docLines[int.parse(index)]['unit_size'] as int?) ?? 1;
    final f = await form(
      t('مرتجع مرتبط بالفاتورة', 'Linked return'),
      {
        line: '',
        qtyLabel: '',
        disposition: 'quarantine',
        t('السبب', 'Reason'): '',
      },
      choices: {
        line: {
          for (final e in (doc['lines'] as List).asMap().entries)
            '${e.key}':
                '${e.value['name'] ?? productChoices[e.value['product_id']]} × ${e.value['quantity']}'
                '${((e.value['unit_size'] as int?) ?? 1) > 1 ? ' (${e.value['unit_size']} وحدة في كل واحدة)' : ''}',
        },
        disposition: {
          'saleable': t('صالح للبيع', 'Saleable'),
          'quarantine': t(
            'تالف / عزل / منتهي',
            'Damaged / quarantine / expired',
          ),
        },
      },
    );
    if (f == null) return;
    if (!repo.counter) {
      await repo.saveDraft({
        'id': repo.uuid(),
        'type': 'return_request',
        'original_id': doc['id'],
        'line_index': int.parse(f.values.first),
        'quantity':
            int.parse(f.values.elementAt(1)) * unitSizeOf(f.values.first),
        'saleable': f.values.elementAt(2) == 'saleable',
        'reason': f.values.last,
      });
    } else {
      await repo.postReturn(
        originalId: doc['id'] as String,
        lineIndex: int.parse(f.values.first),
        quantity: int.parse(f.values.elementAt(1)) * unitSizeOf(f.values.first),
        saleable: f.values.elementAt(2) == 'saleable',
        reason: f.values.last,
      );
    }
  }

  Future<void> reprint(Json doc) async {
    final app = context.read<AppProvider>();
    await ReceiptService.printOrderReceipt(
      order: SupabaseService.instance.orderFromDocument(doc),
      pharmacyName: app.pharmacyName,
      pharmacyPhone: app.pharmacyPhone,
      pharmacyAddress: app.pharmacyAddress,
      currency: app.currency,
      paperWidth: app.receiptWidth,
    );
  }

  Future<void> convertPhoto(Json draft) async {
    if (draft['type'] == 'photo_medicine') {
      await product(photo: draft);
      return;
    }
    final fields = Map<String, dynamic>.from(draft['fields'] as Map? ?? {});
    final recognized = normalize(
      fields['Recognized lines / النص المستخرج'] as String? ?? '',
    );
    final candidates = repo.products
        .where((p) => recognized.contains(normalize(p.name)))
        .toList();
    await purchase(
      initial: {
        'id': repo.uuid(),
        'attachment_id': draft['attachment_id'],
        'lines': [
          for (final p in candidates) {'product_id': p.id},
        ],
      },
    );
  }

  Future<void> importFile() async {
    final file = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['csv', 'xlsx'],
    );
    if (file.isEmpty) return;
    final selected = file.single, bytes = await file.single.readAsBytes();
    final type = t('نوع الاستيراد', 'Import type');
    final f = await form(
      t(
        'اختر نوع البيانات — الكميات بوحدات المخزون',
        'Choose data type — quantities in base stock units',
      ),
      {type: 'products'},
      choices: {
        type: {
          'products': t('دليل الأصناف فقط', 'Product catalog only'),
          'stockSnapshot': t(
            'رصيد مخزون افتتاحي قبل التداول',
            'Opening stock before trading',
          ),
          'suppliers': t('دليل الموردين', 'Supplier directory'),
          'customers': t('دليل العملاء', 'Customer directory'),
          'openingBalances': t(
            'أرصدة افتتاحية — بدون حركات مخزون',
            'Opening account balances — no stock movements',
          ),
          'history': t(
            'أرشيف تاريخي قابل للبحث — بدون ترحيل',
            'Searchable historical archive — no posting',
          ),
        },
      },
    );
    if (f == null) return;
    final kind = ImportKind.values.byName(f.values.first);
    final table = ImportService.read(selected.name, bytes);
    if (table.isEmpty) throw ArgumentError('الملف فاضي.');
    final mapping = Map<String, dynamic>.from(
      (await repo.db.get('mapping-${kind.name}'))?['mapping'] as Map? ?? {},
    );
    if (!mounted) return;
    final mapped = await form(
      t(
        'ربط الأعمدة — الأسعار للوحدة الأساسية؛ التواريخ YYYY-MM-DD',
        'Map columns — base-unit prices; YYYY-MM-DD dates',
      ),
      {
        for (final field in ImportService.fields)
          field: table.first.contains(mapping[field])
              ? mapping[field] as String
              : '',
      },
      choices: {
        for (final field in ImportService.fields)
          field: {
            '': t('غير موجود', 'Not exported'),
            for (final h in table.first) h: h,
          },
      },
    );
    if (mapped == null) return;
    final preview = await ImportService.preview(selected.name, bytes, kind, {
      for (final e in mapped.entries)
        if (e.value.isNotEmpty) e.key: e.value,
    }, repo.products);
    final saved = await repo.db.get(
      'import-review-${preview.checksum}-${kind.name}',
    );
    for (final row in preview.rows) {
      final decision =
          (saved?['decisions'] as Map?)?['${row.number}'] as String?;
      if (decision == 'new' ||
          decision == 'defer' ||
          row.candidates.contains(decision)) {
        row.decision = decision;
      }
    }
    if (!mounted) return;
    var page = 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(t('مراجعة الاستيراد', 'Review import')),
          content: SizedBox(
            width: 760,
            height: 480,
            child: Column(
              children: [
                Text(
                  '${preview.rows.length} rows · ${(bytes.length / 1024).toStringAsFixed(0)} KB\n${t('أي تشغيلة من غير تاريخ صلاحية مش هتتباع. استيراد رصيد المخزن مش بيسجّل فاتورة شراء.', 'Missing expiry blocks dispensing. A stock snapshot never becomes a purchase.')}',
                ),
                Expanded(
                  child: ListView(
                    children: preview.rows
                        .skip(page * 50)
                        .take(50)
                        .map(
                          (r) => Card(
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '#${r.number} ${r.value['name'] ?? r.value['reference'] ?? ''}',
                                  ),
                                  if (r.issues.isNotEmpty)
                                    Text(
                                      r.issues.join('\n'),
                                      style: TextStyle(
                                        color: Theme.of(ctx).colorScheme.error,
                                      ),
                                    ),
                                  if (r.candidates.isNotEmpty)
                                    DropdownButtonFormField<String>(
                                      initialValue: r.decision,
                                      isExpanded: true,
                                      decoration: InputDecoration(
                                        labelText: t(
                                          'نفس الصنف أم مختلف؟ القرار للمالك',
                                          'Same product or different? Owner decision',
                                        ),
                                      ),
                                      items: [
                                        DropdownMenuItem(
                                          value: 'defer',
                                          child: Text(
                                            t(
                                              'أقرر لاحقاً — احفظ المراجعة',
                                              'Decide later — save review',
                                            ),
                                          ),
                                        ),
                                        DropdownMenuItem(
                                          value: 'new',
                                          child: Text(
                                            t('صنف مختلف', 'Different product'),
                                          ),
                                        ),
                                        for (final id in r.candidates)
                                          DropdownMenuItem(
                                            value: id,
                                            child: Text(
                                              '${t('نفس', 'Same')}: ${productChoices[id]}',
                                            ),
                                          ),
                                      ],
                                      onChanged: (v) =>
                                          set(() => r.decision = v),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
                Row(
                  children: [
                    IconButton(
                      onPressed: page > 0 ? () => set(() => page--) : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text('${page + 1}/${(preview.rows.length / 50).ceil()}'),
                    IconButton(
                      onPressed: (page + 1) * 50 < preview.rows.length
                          ? () => set(() => page++)
                          : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final report = <List<dynamic>>[
                  ['row', 'issues', 'decision', 'source'],
                  for (final row in preview.rows)
                    [
                      row.number,
                      row.issues.join('; '),
                      row.decision,
                      jsonEncode(row.source),
                    ],
                ];
                await saveFile(
                  'import-review.csv',
                  utf8.encode(const ListToCsvConverter().convert(report)),
                );
              },
              child: Text(t('تصدير تقرير المراجعة', 'Export review report')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(t('احفظ وكمّل بعدين', 'Save for later')),
            ),
            FilledButton(
              onPressed: preview.ready ? () => Navigator.pop(ctx, true) : null,
              child: Text(t('تأكيد الاستيراد', 'Confirm import')),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true) {
      await repo.importReviewed(preview);
    } else {
      await repo.saveImportReview(preview);
    }
  }

  Future<void> photo() async {
    final type = t('نوع الصورة', 'Photo type');
    final f = await form(
      t('التقاط صورة للمراجعة', 'Capture for review'),
      {type: 'medicine'},
      choices: {
        type: {
          'medicine': t('علبة دواء', 'Medicine box'),
          'invoice': t('فاتورة مورد', 'Supplier invoice'),
        },
      },
    );
    if (f == null) return;
    final XFile? image;
    if (Platform.isAndroid) {
      image = await ImagePicker().pickImage(
        source: ImageSource.camera,
        maxWidth: 2000,
        imageQuality: 85,
      );
    } else {
      final picked = await FilePicker.pickFiles(type: FileType.image);
      image = picked.isEmpty || picked.single.path == null
          ? null
          : XFile(picked.single.path!);
    }
    if (image == null) return;
    final bytes = await image.readAsBytes();
    final attachmentId = await repo.attach(bytes, image.name, f.values.first);
    var recognized = '', barcode = '';
    if (!mounted) return;
    final p = repo.products
        .where((p) => p.data['barcode'] == barcode && barcode.isNotEmpty)
        .firstOrNull;
    final reviewed = await form(
      t(
        'مسودة من الصورة — راجع كل القيم؛ العربية تُستكمل يدوياً',
        'Photo draft — verify every value; complete Arabic manually',
      ),
      {
        'Barcode / باركود': barcode,
        'Matched product / الصنف': p?.name ?? '',
        'Recognized lines / النص المستخرج': recognized,
        'Notes / ملاحظات': '',
      },
    );
    if (reviewed == null) return;
    await repo.saveDraft({
      'id': repo.uuid(),
      'type': 'photo_${f.values.first}',
      'fields': reviewed,
      'attachment_id': attachmentId,
      'review_required': true,
      'at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> backup({bool restore = false}) async {
    final f = await form(
      restore
          ? t(
              'استعادة إلى قاعدة فارغة فقط',
              'Restore into an empty database only',
            )
          : t(
              'نسخة احتياطية مشفرة — احتفظ بكلمة المرور',
              'Encrypted backup — retain the password',
            ),
      {'Backup password / كلمة مرور النسخة': ''},
    );
    if (f == null) return;
    if (restore) {
      final picked = await FilePicker.pickFiles();
      if (picked.isEmpty) return;
      final file = picked.single;
      await repo.restore(await file.readAsBytes(), f.values.first);
    } else {
      await saveFile(
        'pharmacy-${DateTime.now().toIso8601String().substring(0, 10)}.pharmacy',
        await repo.backup(f.values.first),
      );
      await repo.db.put('meta', {
        'id': 'backup-meta',
        'at': DateTime.now().toUtc().toIso8601String(),
      });
    }
  }

  Future<void> exportTrial() async {
    final rows = <List<dynamic>>[
      ['id', 'type', 'at', 'total_minor', 'legacy_reference', 'details'],
    ];
    for (final d in repo.documents) {
      final mirror = repo.mirrors
          .where((m) => m['document_id'] == d['id'])
          .firstOrNull;
      rows.add([
        d['id'],
        d['type'],
        d['at'],
        d['total_minor'],
        mirror?['legacy_reference'],
        jsonEncode(d),
      ]);
    }
    final safe = rows
        .map(
          (row) => row
              .map(
                (v) =>
                    v is String && RegExp(r'^[=+@\-]').hasMatch(v) ? "'$v" : v,
              )
              .toList(),
        )
        .toList();
    await saveFile(
      'trial-ledger.csv',
      utf8.encode(const ListToCsvConverter().convert(safe)),
    );
  }

  Future<void> dailyBackup() async {
    final directory = await FilePicker.getDirectoryPath();
    if (directory == null) return;
    final f = await form(
      t(
        'نسخ يومي أثناء فتح تطبيق المالك — احتفظ بكلمة المرور خارج الجهاز',
        'Daily backup while owner app is open — retain password off-device',
      ),
      {'Backup password / كلمة المرور': ''},
    );
    if (f != null) {
      await DailyBackupService.configure(repo, directory, f.values.first);
    }
  }

  Future<void> verifyBatch() async {
    final options = <String, String>{};
    for (final p in repo.products) {
      for (final b in p.batches.where(
        (b) => (b['expiry_date'] as String? ?? '').trim().isEmpty,
      )) {
        options['${p.id}|${b['id']}'] =
            '${p.name} · ${b['batch_number'] ?? ''} · ${b['quantity']} ${t('وحدة', 'units')}';
      }
    }
    if (options.isEmpty) {
      throw StateError(
        t(
          'مفيش تشغيلات من غير تاريخ صلاحية',
          'No batches with unknown expiry.',
        ),
      );
    }
    final batch = t('التشغيلة', 'Batch');
    final f = await form(
      t(
        'تحقق من العبوة الفعلية — لا تخمّن الصلاحية أو التكلفة',
        'Verify actual packaging — never guess expiry or cost',
      ),
      {
        batch: '',
        'Expiry YYYY-MM-DD / الصلاحية': '',
        'Cost per base unit EGP / تكلفة الوحدة (اختياري)': '',
        'Verification reason / سبب التحقق': '',
      },
      choices: {batch: options},
    );
    if (f == null) return;
    final ids = f.values.first.split('|');
    if (ids.length != 2 || ids[0].isEmpty || ids[1].isEmpty) {
      throw ArgumentError(t('اختار التشغيلة الأول.', 'Select a batch first.'));
    }
    final costRaw = _cleanNum(f.values.elementAt(2));
    final cost = costRaw.isEmpty ? null : num.tryParse(costRaw);
    if (costRaw.isNotEmpty && (cost == null || !cost.isFinite || cost < 0)) {
      throw ArgumentError(t('التكلفة غير صحيحة.', 'Invalid cost.'));
    }
    await repo.verifyBatch(
      ids[0],
      ids[1],
      _cleanNum(f.values.elementAt(1)),
      cost == null ? null : cost * 100,
      f.values.last,
    );
  }

  Future<void> reconciliation() async {
    final f =
        await form(t('مطابقة النقدية اليومية', 'Daily cash reconciliation'), {
          'Opening cash EGP / رصيد بداية اليوم': '',
          'Counted cash EGP / النقدية المعدودة': '',
          'Notes / الملاحظات': '',
        });
    if (f != null) {
      await repo.reconcile(
        amount(f.values.first),
        amount(f.values.elementAt(1)),
        f.values.last,
      );
    }
  }

  Future<void> countStock() async {
    final choices = <String, String>{};
    for (final p in repo.products) {
      for (final b in p.batches) {
        choices['${p.id}|${b['id']}'] =
            '${p.name} · ${b['batch_number']} · ${b['quantity']} ${t('وحدة', 'units')}';
      }
    }
    if (choices.isEmpty) {
      throw StateError(t('مفيش تشغيلات متاحة للجرد.', 'No batches to count.'));
    }
    final batch = t('التشغيلة', 'Batch');
    final f = await form(
      t(
        'جرد فعلي / تسوية — بوحدات المخزون',
        'Physical count / adjustment — base stock units',
      ),
      {batch: '', 'Counted units / العدد الفعلي': '', 'Reason / السبب': ''},
      choices: {batch: choices},
    );
    if (f == null) return;
    final ids = f.values.first.split('|');
    if (ids.length != 2 || ids[0].isEmpty || ids[1].isEmpty) {
      throw ArgumentError(t('اختار التشغيلة الأول.', 'Select a batch first.'));
    }
    final counted = int.tryParse(_cleanNum(f.values.elementAt(1)));
    if (counted == null || counted < 0) {
      throw ArgumentError(
        t(
          'اكتب عدد صحيح أكبر من أو يساوي صفر.',
          'Enter a non-negative whole count.',
        ),
      );
    }
    if (f.values.last.trim().isEmpty) {
      throw ArgumentError(t('اكتب سبب التسوية.', 'Enter a reason.'));
    }
    if (repo.counter) {
      await repo.countStock(ids[0], ids[1], counted, f.values.last);
    } else {
      await repo.saveDraft({
        'id': repo.uuid(),
        'type': 'adjustment_request',
        'product_id': ids[0],
        'batch_id': ids[1],
        'counted_quantity': counted,
        'reason': f.values.last,
      });
    }
  }

  Future<void> reorder(Product product, int quantity) async {
    final label = t('المورد', 'Supplier');
    final f = await form(
      t(
        'مسودة طلب شراء — راجع الكمية ولا تُرسل تلقائياً',
        'Purchase order draft — review quantity; never sent automatically',
      ),
      {
        label: '',
        'Order reference / مرجع الطلب': '',
        'Quantity in base units / الكمية': '$quantity',
      },
      choices: {
        label: {
          for (final s in repo.suppliers)
            s['id'] as String: s['name'] as String,
        },
      },
    );
    if (f == null) return;
    await repo.saveDraft({
      'id': repo.uuid(),
      'type': 'purchase',
      'party_id': f.values.first,
      'reference': f.values.elementAt(1),
      'paid_minor': 0,
      'discount_minor': 0,
      'confirmed': false,
      'lines': [
        {
          'product_id': product.id,
          'quantity': int.parse(f.values.last),
          'bonus': 0,
          'unit_price_minor': null,
          'discount_minor': 0,
          'batch_number': '',
          'expiry_date': null,
        },
      ],
      'at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> confirmPhysicalDraft(Json draft) async {
    final f = await form(
      t(
        'تحقق من المرتجع أو الجرد الفعلي قبل التأكيد',
        'Verify the actual return or stock count before confirming',
      ),
      {t('اكتب كلمة «تأكيد»', 'Type CONFIRM'): ''},
    );
    if (f == null) return;
    final typed = f.values.first.trim();
    if (typed != 'تأكيد' && typed.toUpperCase() != 'CONFIRM') {
      throw ArgumentError('اكتب كلمة «تأكيد» بعد ما تتأكد بنفسك.');
    }
    if (draft['type'] == 'return_request') {
      await repo.postReturn(
        originalId: draft['original_id'] as String,
        lineIndex: draft['line_index'] as int,
        quantity: draft['quantity'] as int,
        saleable: draft['saleable'] == true,
        reason: draft['reason'] as String,
        requestId: repo.fulfillmentId(draft['id'] as String),
      );
    } else {
      await repo.countStock(
        draft['product_id'] as String,
        draft['batch_id'] as String,
        draft['counted_quantity'] as int,
        draft['reason'] as String,
        requestId: repo.fulfillmentId(draft['id'] as String),
      );
    }
    await repo.markDraftReceived(draft);
  }

  Widget button(String label, VoidCallback action) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 8, bottom: 8),
    child: OutlinedButton(
      onPressed: working ? null : action,
      child: Text(label),
    ),
  );
  Widget listTile(
    String title,
    String subtitle, {
    Widget? trailing,
    VoidCallback? tap,
  }) => Card(
    child: ListTile(
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: trailing,
      onTap: tap,
    ),
  );
  Widget _detailRow(String label, String value, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 120,
          child: Text(
            label,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 13,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value.isEmpty ? '—' : value,
            style: TextStyle(
              fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
              fontSize: 13.5,
            ),
          ),
        ),
      ],
    ),
  );

  Future<void> _showDocumentDetailDialog(Json d) async {
    _ensureProductCaches();
    final type = '${d['type'] ?? ''}';
    final lines = (d['lines'] as List? ?? const []).whereType<Map>().toList();
    final isPurchase =
        type == 'purchase' ||
        type == 'pharmafly_purchase' ||
        type == 'supplier_return' ||
        type == 'supplier_payment';
    final isSale =
        type == 'sale' ||
        type == 'pharmafly_sale' ||
        type == 'customer_return' ||
        type == 'customer_payment';
    final partyId = '${d['party_id'] ?? ''}'.trim();
    final matchedSupplier = partyId.isEmpty
        ? null
        : repo.suppliers
              .where((s) => '${s['id'] ?? ''}' == partyId)
              .firstOrNull;
    final supplierName = '${d['supplier_name'] ?? matchedSupplier?['name'] ?? ''}'
        .trim();
    final supplierPhone = '${matchedSupplier?['phone'] ?? ''}'.trim();
    final supplierRep = '${matchedSupplier?['representative'] ?? ''}'.trim();
    final customerName = '${d['customer_name'] ?? ''}'.trim();
    final customerPhone = '${d['customer_phone'] ?? ''}'.trim();
    final sellerName = '${d['seller_name'] ?? ''}'.trim();
    final dateText = friendlyDate(d['invoice_date'] ?? d['sale_date'] ?? d['at']);
    final totalMinor =
        (d['total_minor'] as num?) ??
        (d['printed_total_minor'] as num?) ??
        (d['balance_minor'] as num?) ??
        0;
    final discountMinor = (d['discount_minor'] as num?) ?? 0;
    final paidNum = d['paid_minor'] as num?;
    final remainingNum = d['remaining_minor'] as num?;
    final effectiveRemaining =
        remainingNum ?? (paidNum != null ? totalMinor - paidNum : null);

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(documentTitle(d)),
        content: SizedBox(
          width: 620,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                _detailRow(t('نوع المستند', 'Type'), documentTypeLabel(d)),
                _detailRow(t('رقم المرجع', 'Reference'), shortDocumentRef(d)),
                if (dateText.isNotEmpty)
                  _detailRow(t('التاريخ', 'Date'), dateText),
                if (isPurchase) ...[
                  const Divider(height: 16),
                  _detailRow(
                    t('المورد', 'Supplier'),
                    supplierName.isNotEmpty ? supplierName : 'غير محدد',
                    bold: true,
                  ),
                  if (supplierPhone.isNotEmpty)
                    _detailRow(t('هاتف المورد', 'Supplier phone'), supplierPhone),
                  if (supplierRep.isNotEmpty)
                    _detailRow(t('المندوب', 'Representative'), supplierRep),
                  if ('${d['operation_type'] ?? ''}'.trim().isNotEmpty)
                    _detailRow(
                      t('نوع العملية', 'Operation'),
                      '${d['operation_type']}',
                    ),
                ],
                if (isSale) ...[
                  const Divider(height: 16),
                  _detailRow(
                    t('العميل', 'Customer'),
                    customerName.isNotEmpty ? customerName : 'عميل نقدي',
                    bold: true,
                  ),
                  if (customerPhone.isNotEmpty)
                    _detailRow(t('هاتف العميل', 'Phone'), customerPhone),
                  _detailRow(
                    t('طريقة الدفع', 'Payment method'),
                    paymentMethodLabel(d['method'] ?? d['payment_type']),
                  ),
                  if (sellerName.isNotEmpty)
                    _detailRow(t('البائع', 'Seller'), sellerName),
                ],
                if (lines.isNotEmpty) ...[
                  const Divider(height: 20),
                  Text(
                    t('الأصناف', 'Items'),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final l in lines)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: Theme.of(ctx).colorScheme.outlineVariant,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '${l['name'] ?? _productName(l['product_id'])}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Text(
                                money((l['net_minor'] as num?) ?? 0),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              Text(
                                () {
                                  final unitSize =
                                      (l['unit_size'] as num?)?.toInt() ?? 1;
                                  final unitLabel = unitSize > 1
                                      ? 'عبوة ($unitSize وحدة)'
                                      : 'وحدة';
                                  final bonus =
                                      (l['bonus'] as num?)?.toInt() ?? 0;
                                  final bonusText = bonus > 0
                                      ? ' + بونص $bonus'
                                      : '';
                                  return '${t('الكمية', 'Qty')}: ${l['quantity']} $unitLabel$bonusText';
                                }(),
                              ),
                              if (l['unit_price_minor'] != null)
                                Text(
                                  '${t('سعر الوحدة', 'Unit cost')}: ${money(l['unit_price_minor'] as num)}',
                                ),
                              if (((l['discount_minor'] as num?) ?? 0) > 0)
                                Text(
                                  '${t('الخصم', 'Discount')}: ${money(l['discount_minor'] as num)}',
                                ),
                              if ('${l['batch_number'] ?? ''}'.trim().isNotEmpty)
                                Text(
                                  '${t('التشغيلة', 'Batch')}: ${l['batch_number']}',
                                ),
                              if ('${l['expiry_date'] ?? ''}'.trim().isNotEmpty)
                                Text(
                                  '${t('الصلاحية', 'Expiry')}: ${friendlyDate(l['expiry_date'])}',
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ] else if (type == 'pharmafly_purchase') ...[
                  const Divider(height: 16),
                  if (((d['tax_1_pct'] as num?) ?? 0) != 0)
                    _detailRow(t('الضريبة', 'Tax'), '${d['tax_1_pct']}%'),
                  if ('${d['created_by'] ?? ''}'.trim().isNotEmpty)
                    _detailRow(
                      t('سُجلت بواسطة', 'Created by'),
                      '${d['created_by']}',
                    ),
                  const SizedBox(height: 6),
                  Text(
                    t(
                      'تصدير المشتريات من فارمافلاي بيحفظ الإجمالي واسم المورد والرقم فقط بدون تفصيل أصناف؛ فواتير المشتريات المسجلة من PharmaSys بتظهر بكل الأصناف والتشغيلات والصلاحية.',
                      'PharmaFly purchase reports store totals and supplier headers only.',
                    ),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ] else if (type == 'pharmafly_sale') ...[
                  const Divider(height: 16),
                  Text(
                    t(
                      'فاتورة مستوردة من أرشيف مبيعات فارمافلاي (إجمالي بدون تفصيل أصناف).',
                      'Imported from PharmaFly sales archive (header summary only).',
                    ),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (type == 'purchase' && d['voided'] == true) ...[
                  const Divider(height: 16),
                  Text(
                    '${t('الفاتورة دي اتلغت بالكامل', 'This invoice was cancelled')}'
                    '${'${d['voided_by'] ?? ''}'.isEmpty ? '' : ' — ${d['voided_by']}'}'
                    '${'${d['voided_at'] ?? ''}'.isEmpty ? '' : ' · ${friendlyDate(d['voided_at'])}'}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Theme.of(ctx).colorScheme.error,
                    ),
                  ),
                ],
                const Divider(height: 20),
                if (type == 'purchase' &&
                    ((d['tax_total_minor'] as num?) ?? 0) > 0)
                  _detailRow(
                    t('إجمالي الضريبة', 'Total tax'),
                    money(d['tax_total_minor'] as num),
                  ),
                _detailRow(
                  t('الإجمالي', 'Total'),
                  money(totalMinor),
                  bold: true,
                ),
                if (discountMinor > 0)
                  _detailRow(t('الخصم', 'Discount'), money(discountMinor)),
                if (paidNum != null) ...[
                  _detailRow(t('المدفوع', 'Paid'), money(paidNum)),
                  if (effectiveRemaining != null) ...[
                    _detailRow(
                      isPurchase
                          ? t('المتبقي للمورد', 'Remaining due')
                          : t('المتبقي', 'Remaining'),
                      money(effectiveRemaining < 0 ? 0 : effectiveRemaining),
                    ),
                    _detailRow(
                      t('حالة السداد', 'Status'),
                      effectiveRemaining <= 0
                          ? t('مسددة بالكامل', 'Paid in full')
                          : (paidNum > 0
                                ? t('سداد جزئي (آجل)', 'Partially paid')
                                : t('آجل بالكامل', 'Credit / Unpaid')),
                    ),
                  ],
                ],
                if ('${d['reason'] ?? ''}'.trim().isNotEmpty)
                  _detailRow(t('ملاحظات / السبب', 'Notes'), '${d['reason']}'),
              ],
            ),
          ),
        ),
        actions: [
          if (type == 'purchase' &&
              d['voided'] != true &&
              repo.owner &&
              repo.counter) ...[
            TextButton.icon(
              key: const ValueKey('purchase-void-button'),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.error,
              ),
              icon: const Icon(Icons.delete_forever_outlined),
              label: Text(
                t('إلغاء / حذف الفاتورة بالكامل', 'Cancel / delete whole invoice'),
              ),
              onPressed: () async {
                Navigator.pop(ctx);
                await _confirmVoidPurchase(d);
              },
            ),
            OutlinedButton.icon(
              key: const ValueKey('purchase-edit-button'),
              icon: const Icon(Icons.edit_outlined),
              label: Text(t('تعديل الفاتورة', 'Edit invoice')),
              onPressed: () {
                Navigator.pop(ctx);
                openPharmacyPage(
                  context,
                  PurchaseInvoiceScreen(existingInvoice: d),
                  title: t(
                    'تعديل فاتورة مشتريات ${shortDocumentRef(d)}',
                    'Edit purchase invoice ${shortDocumentRef(d)}',
                  ),
                );
              },
            ),
          ],
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('إغلاق', 'Close')),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmVoidPurchase(Json d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t('إلغاء الفاتورة بالكامل؟', 'Cancel the whole invoice?')),
        content: Text(
          t(
            'هيتم إلغاء فاتورة المشتريات ${shortDocumentRef(d)} من «${d['supplier_name'] ?? ''}» بالكامل:\n'
                '• كل الكميات اللي دخلت المخزن منها هتتشال.\n'
                '• قيمتها (${money(d['total_minor'] as num? ?? 0)}) هتتشال من حساب المورد.\n\n'
                'ده مسموح بس لو مفيش أي حاجة اتباعت أو اترجعت منها ومفيش دفعات مسجلة عليها. متأكد؟',
            'This cancels the whole purchase invoice, removes its stock and its amount from the supplier account. Allowed only if nothing was sold or returned from it. Continue?',
          ),
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('لا، رجوع', 'No, go back')),
          ),
          FilledButton(
            key: const ValueKey('purchase-void-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('أيوه، الغي الفاتورة', 'Yes, cancel it')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    String message;
    try {
      await repo.voidPurchase(d['id'] as String);
      message = t(
        'اتلغت الفاتورة، واتشالت كمياتها من المخزن وقيمتها من حساب المورد.',
        'Invoice cancelled; stock and supplier balance reversed.',
      );
    } catch (e) {
      message = userErrorText(e);
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Widget _buildInvoicesTab(BuildContext context) {
    final invoices = _filteredInvoices(repo.documents);
    final totalPages = invoices.isEmpty
        ? 1
        : (invoices.length + _invoicePageSize - 1) ~/ _invoicePageSize;
    final page = _invoicePage.clamp(0, totalPages - 1);
    final start = page * _invoicePageSize;
    final end = (start + _invoicePageSize) > invoices.length
        ? invoices.length
        : (start + _invoicePageSize);
    final shown = start < end ? invoices.sublist(start, end) : const <Json>[];

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: shown.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                children: [
                  button(
                    t('نقدية / سداد', 'Cash / payment'),
                    () => run(payment),
                  ),
                  if (repo.owner) ...[
                    button(t('إضافة صنف', 'Add product'), () => run(product)),
                    button(
                      t('تحقق من صلاحية مستوردة', 'Verify imported expiry'),
                      () => run(verifyBatch),
                    ),
                    button(
                      t('جرد / تسوية', 'Count / adjustment'),
                      () => run(countStock),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final (value, label) in [
                    ('all', t('الكل', 'All')),
                    ('sales', t('مبيعات', 'Sales')),
                    ('purchases', t('مشتريات واستلام', 'Purchases')),
                    ('other', t('مرتجعات وحركات', 'Returns & cash')),
                  ])
                    ChoiceChip(
                      key: ValueKey('invoice-filter-$value'),
                      label: Text(label),
                      selected: _invoiceFilter == value,
                      onSelected: (_) => setState(() {
                        _invoiceFilter = value;
                        _invoicePage = 0;
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                decoration: InputDecoration(
                  labelText: t(
                    'بحث في الفواتير والمراجع',
                    'Search invoices and references',
                  ),
                ),
                onChanged: (v) => setState(() {
                  search = v;
                  _invoicePage = 0;
                }),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      invoices.isEmpty
                          ? t('مفيش مستندات مطابقة', 'No matching documents')
                          : '${t('عرض', 'Showing')} ${start + 1}–$end ${t('من', 'of')} ${invoices.length}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (totalPages > 1) ...[
                    IconButton(
                      tooltip: t('الصفحة السابقة', 'Previous page'),
                      onPressed: page > 0
                          ? () => setState(() => _invoicePage = page - 1)
                          : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                    Text('${page + 1} / $totalPages'),
                    IconButton(
                      tooltip: t('الصفحة التالية', 'Next page'),
                      onPressed: page + 1 < totalPages
                          ? () => setState(() => _invoicePage = page + 1)
                          : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
            ],
          );
        }
        final d = shown[index - 1];
        return listTile(
          documentTitle(d),
          documentSubtitle(d, money),
          trailing: PopupMenuButton<String>(
            onSelected: (v) =>
                run(() => v == 'return' ? returnDocument(d) : reprint(d)),
            itemBuilder: (_) => [
              if (d['type'] == 'sale' || (d['type'] == 'purchase' && repo.owner))
                PopupMenuItem(
                  value: 'return',
                  child: Text(t('مرتجع مرتبط', 'Linked return')),
                ),
              if (d['type'] == 'sale')
                PopupMenuItem(
                  value: 'print',
                  child: Text(t('إعادة طباعة', 'Reprint')),
                ),
            ],
          ),
          tap: () => _showDocumentDetailDialog(d),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>(),
        repository = session.repository!;
    return ListenableBuilder(
      listenable: repository,
      builder: (context, _) {
        final sections = {
          WorkbenchSection.invoices: t('الفواتير', 'Invoices'),
          WorkbenchSection.purchases: t(
            'مسودات ومشتريات',
            'Drafts / purchases',
          ),
          WorkbenchSection.shortages: t('النواقص', 'Shortages'),
          if (repo.owner) ...{
            WorkbenchSection.suppliers: t('الموردون', 'Suppliers'),
            WorkbenchSection.imports: t('استيراد وأرشيف', 'Imports / archive'),
            WorkbenchSection.reports: t('تقارير', 'Reports'),
          },
          WorkbenchSection.sync: t('التجربة والمزامنة', 'Trial / sync'),
          if (repo.owner)
            WorkbenchSection.backups: t('النسخ الاحتياطي', 'Backups'),
        };
        final initialIndex = sections.keys.toList().indexOf(
          widget.initialSection,
        );
        return DefaultTabController(
          length: sections.length,
          initialIndex: initialIndex < 0 ? 0 : initialIndex,
          child: Column(
            children: [
              if (working || repo.busy) const LinearProgressIndicator(),
              TabBar(
                isScrollable: true,
                tabs: sections.values.map((n) => Tab(text: n)).toList(),
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    _buildInvoicesTab(context),
                    ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        Wrap(
                          children: [
                            if (repo.owner) ...[
                              button(
                                t(
                                  'فاتورة مشتريات سريعة (Ctrl+B)',
                                  'Fast purchase invoice (Ctrl+B)',
                                ),
                                () => openPharmacyPage(
                                  context,
                                  const PurchaseInvoiceScreen(),
                                  title: t(
                                    'فاتورة مشتريات (Ctrl+B)',
                                    'Purchase Invoice (Ctrl+B)',
                                  ),
                                ),
                              ),
                              button(
                                t(
                                  'استيراد ذكي للفواتير والنواقص',
                                  'Smart Invoice & Nawakes Importer',
                                ),
                                () => openPharmacyPage(
                                  context,
                                  const SmartInvoiceImporterScreen(
                                    initialMode: SmartImportMode.vendorInvoice,
                                  ),
                                  title: t(
                                    'الاستيراد الذكي للفواتير والنواقص',
                                    'Smart Invoice & Nawakes Importer',
                                  ),
                                ),
                              ),
                              button(
                                t(
                                  'فاتورة / طلب شراء',
                                  'Purchase invoice / order',
                                ),
                                () => run(() => purchase()),
                              ),
                            ],
                            if (repo.owner)
                              button(
                                t(
                                  'صورة دواء أو فاتورة',
                                  'Medicine / invoice photo',
                                ),
                                () => run(photo),
                              ),
                          ],
                        ),
                        Text(
                          t(
                            '١. اختار المورد وضيف الأصناف.\n٢. راجع الكميات والتكلفة والتشغيلة والصلاحية، واحفظ المسودة.\n٣. لما البضاعة توصل، افتح المسودة من جهاز الكاشير واضغط «استلام».\nحفظ المسودة لوحده مش بيغيّر المخزون.',
                            '1. Choose the supplier and add products.\n2. Check quantities, costs, batches and expiry dates; save the draft.\n3. When goods arrive, open the draft at the counter and select Receive.\nSaving a draft does not change stock.',
                          ),
                        ),
                        for (final d in repo.drafts.where(
                          (d) => d['received'] != true,
                        ))
                          listTile(
                            draftTitleLabel(d),
                            d['fields'] != null
                                ? (d['fields'] as Map).values.join('\n')
                                : '${(d['lines'] as List? ?? []).length} ${t('بند', 'lines')}',
                            trailing: d['type'] == 'purchase'
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (repo.owner)
                                        IconButton(
                                          tooltip: t(
                                            'تأكيد الطلب الوارد',
                                            'Confirm incoming order',
                                          ),
                                          icon: Icon(
                                            d['confirmed'] == true
                                                ? Icons.check_circle
                                                : Icons.check_circle_outline,
                                          ),
                                          onPressed: () => run(
                                            () => repo.saveDraft({
                                              ...d,
                                              'confirmed':
                                                  d['confirmed'] != true,
                                            }),
                                          ),
                                        ),
                                      if (repo.counter && repo.owner)
                                        IconButton(
                                          tooltip: t('استلام', 'Receive'),
                                          onPressed: () =>
                                              run(() => receive(d)),
                                          icon: const Icon(
                                            Icons.inventory_2_outlined,
                                          ),
                                        ),
                                    ],
                                  )
                                : d['type'].toString().startsWith('photo_') &&
                                      repo.owner
                                ? IconButton(
                                    tooltip: t(
                                      'تحويل لمسودة بعد مراجعة القيم',
                                      'Convert after reviewing all fields',
                                    ),
                                    icon: const Icon(Icons.edit_note),
                                    onPressed: () => run(() => convertPhoto(d)),
                                  )
                                : [
                                        'return_request',
                                        'adjustment_request',
                                      ].contains(d['type']) &&
                                      repo.owner &&
                                      repo.counter
                                ? IconButton(
                                    tooltip: t(
                                      'تأكيد فعلي',
                                      'Physical confirmation',
                                    ),
                                    icon: const Icon(Icons.fact_check),
                                    onPressed: () =>
                                        run(() => confirmPhysicalDraft(d)),
                                  )
                                : null,
                            tap: d['type'] == 'purchase' && repo.owner
                                ? () => openPharmacyPage(
                                    context,
                                    PurchaseInvoiceScreen(initialDraft: d),
                                    title: t(
                                      'مسودة فاتورة مشتريات',
                                      'Purchase invoice draft',
                                    ),
                                  )
                                : d['attachment_id'] != null
                                ? () => run(() async {
                                    final bytes = await SupabaseService.instance
                                        .attachmentBytes(
                                          d['attachment_id'] as String,
                                        );
                                    if (!context.mounted) return;
                                    await showDialog<void>(
                                      context: context,
                                      builder: (ctx) => Dialog(
                                        child: InteractiveViewer(
                                          child: Image.memory(bytes),
                                        ),
                                      ),
                                    );
                                  })
                                : null,
                          ),
                      ],
                    ),
                    _shortages(),
                    if (repo.owner) ...[
                      ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          button(
                            t('مورد جديد', 'New supplier'),
                            () => run(supplier),
                          ),
                          for (final s in repo.suppliers)
                            listTile(
                              '${s['name'] ?? 'مورد'}',
                              [
                                if ('${s['phone'] ?? ''}'.trim().isNotEmpty)
                                  '${s['phone']}',
                                if ('${s['representative'] ?? ''}'
                                    .trim()
                                    .isNotEmpty)
                                  '${t('المندوب', 'Rep')}: ${s['representative']}',
                                '${t('الرصيد المستحق', 'Balance due')}: ${money(repo.balance(s['id'] as String, supplier: true))}',
                              ].join('\n'),
                            ),
                        ],
                      ),
                      ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              button(
                                t(
                                  'استيراد بيانات فارمافلاي (سحابي)',
                                  'Import PharmaFly Data (Cloud)',
                                ),
                                () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) =>
                                        const PharmaflyImportScreen(),
                                  ),
                                ),
                              ),
                              button(
                                t('استيراد Excel / CSV', 'Import Excel / CSV'),
                                () => run(importFile),
                              ),
                            ],
                          ),
                          Text(
                            t(
                              '١. اختار ملف Excel أو CSV ونوع البيانات.\n٢. اربط الأعمدة وراجع الأصناف المتشابهة والأخطاء.\n٣. اضغط «تأكيد الاستيراد» بعد المراجعة، أو «احفظ وكمّل بعدين».\nالملف وقراراتك بيتحفظوا. الأرشيف القديم مش بيغيّر الحسابات أو المخزون.',
                              '1. Choose an Excel or CSV file and its data type.\n2. Map columns; review product matches and errors.\n3. Select Confirm import after review, or Save for later.\nThe file and your decisions are saved. Historical archives do not change balances or stock.',
                            ),
                          ),
                          for (final review in repo.importReviews)
                            listTile(
                              '${t('مراجعة معلقة', 'Pending review')}: ${review['name']}',
                              t(
                                'افتح نفس الملف عشان تكمّل المراجعة من آخر نقطة. الملف محفوظ ومشفّر جوّه النسخة الاحتياطية.',
                                'Reopen the same file to resume saved decisions. The encrypted source is retained in backups.',
                              ),
                              trailing: IconButton(
                                icon: const Icon(Icons.download),
                                onPressed: () => run(
                                  () => saveFile(
                                    review['name'] as String,
                                    base64Decode(review['bytes'] as String),
                                  ),
                                ),
                              ),
                            ),
                          for (final i in repo.imports)
                            listTile(
                              '${i['name']} · ${importKindLabel(i['kind'] as String?)}',
                              '${friendlyDate(i['at'])}\n${t('حقول لم تُصدّر', 'Not exported')}: ${(i['missing'] as List).join(', ')}',
                              trailing: IconButton(
                                icon: const Icon(Icons.download),
                                onPressed: () => run(
                                  () => saveFile(
                                    i['name'] as String,
                                    base64Decode(i['bytes'] as String),
                                  ),
                                ),
                              ),
                            ),
                          TextField(
                            decoration: InputDecoration(
                              labelText: t(
                                'بحث في الأرشيف والمراجع',
                                'Search archive and references',
                              ),
                            ),
                            onChanged: (v) => setState(() => archiveSearch = v),
                          ),
                          for (final d in repo.documents
                              .where((d) {
                                if (d['type'] != 'historical_archive') {
                                  return false;
                                }
                                final q = normalize(archiveSearch);
                                if (q.isEmpty) return true;
                                return normalize(
                                  '${d['reference'] ?? ''} ${d['date'] ?? ''} ${d['party_id'] ?? ''}',
                                ).contains(q);
                              })
                              .take(100))
                            listTile(
                              '${d['reference'] ?? shortDocumentRef(d)}',
                              '${friendlyDate(d['date'])} · ${d['party_id'] ?? '—'} · ${money((d['balance_minor'] as num?) ?? 0)}\n${d['reconciliation_required'] == true ? t('تتطلب مطابقة يدوية — أرشيف فقط', 'Manual reconciliation required — archive only') : '${t('حركة تجربة مطابقة', 'Matched trial transaction')}: ${(d['trial_document_ids'] as List? ?? []).length}'}',
                              tap: () => _showDocumentDetailDialog(d),
                            ),
                        ],
                      ),
                      _reports(),
                    ],
                    ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        Text(
                          t(
                            'المزامنة بترفع المبيعات والحركات اللي اتسجلت بدون إنترنت إلى السحابة (Supabase) تلقائياً أول ما النت يرجع.\nاضغط «مزامنة» لو عايز ترفع فوراً، وراجع أي حركة مكتوب عليها «محتاج مراجعة».',
                            'Sync automatically uploads offline transactions to Supabase. Press Synchronize anytime to force an immediate upload and review any rows marked Needs attention.',
                          ),
                        ),
                        SelectableText(
                          '${t('معرّف الجهاز', 'Device')}: ${session.deviceId.length > 12 ? session.deviceId.substring(0, 12) : session.deviceId}',
                        ),
                        Wrap(
                          children: [
                            if (repo.owner)
                              button(
                                t('تصدير دفتر التجربة', 'Export trial ledger'),
                                () => run(exportTrial),
                              ),
                            button(
                              t('مزامنة', 'Synchronize'),
                              () => run(session.sync),
                            ),
                          ],
                        ),
                        if (session.message != null)
                          Text(
                            session.message!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        if (session.backupMessage != null)
                          Text(
                            session.backupMessage!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        if (repo.owner) ...[
                          const SizedBox(height: 16),
                          const CounterControls(),
                        ],
                        for (final row in repo.queue.where(
                          (r) => r['state'] != 'synced',
                        ))
                          listTile(
                            '${row['state'] == 'attention' ? t('محتاج مراجعة', 'Needs attention') : t('محفوظ على الجهاز — مستني المزامنة', 'Saved locally — pending sync')} · ${shortDocumentRef(row)}',
                            row['error'] as String? ?? '',
                            trailing: row['state'] == 'attention'
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: t(
                                          'إعادة محاولة الرفع',
                                          'Retry upload',
                                        ),
                                        icon: const Icon(Icons.refresh),
                                        onPressed: () => run(
                                          () => session.retryOutboxCommand(
                                            row['id'] as String,
                                          ),
                                        ),
                                      ),
                                      if (repo.owner)
                                        IconButton(
                                          tooltip: t(
                                            'حذف من قائمة الانتظار',
                                            'Dismiss from queue',
                                          ),
                                          icon: const Icon(Icons.delete_outline),
                                          onPressed: () => run(() async {
                                            final ok = await showDialog<bool>(
                                              context: context,
                                              builder: (ctx) => AlertDialog(
                                                title: Text(
                                                  t(
                                                    'حذف الحركة المرفوضة؟',
                                                    'Dismiss rejected command?',
                                                  ),
                                                ),
                                                content: Text(
                                                  t(
                                                    'الحركة دي اترفضت من السيرفر وواقفة في صف الرفع. حذفها من قائمة الانتظار بيسمح لباقي الحركات تترفع.',
                                                    'This command was rejected by the server and blocks subsequent uploads.',
                                                  ),
                                                ),
                                                actions: [
                                                  TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                          ctx,
                                                          false,
                                                        ),
                                                    child: Text(
                                                      t('إلغاء', 'Cancel'),
                                                    ),
                                                  ),
                                                  FilledButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                          ctx,
                                                          true,
                                                        ),
                                                    child: Text(
                                                      t('حذف', 'Dismiss'),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                            if (ok == true) {
                                              await session
                                                  .dismissOutboxCommand(
                                                    row['id'] as String,
                                                  );
                                            }
                                          }),
                                        ),
                                    ],
                                  )
                                : null,
                          ),
                        () {
                          final pendingMirrors = repo.mirrors
                              .where((m) => m['legacy_reference'] == null)
                              .toList();
                          final shownMirrors = pendingMirrors.length > _mirrorLimit
                              ? pendingMirrors.sublist(0, _mirrorLimit)
                              : pendingMirrors;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final m in shownMirrors)
                                listTile(
                                  '${mirrorOperationLabel(m['operation'] as String?)} · ${shortDocumentRef({'id': m['document_id']})}',
                                  friendlyDate(m['at']),
                                  trailing: IconButton(
                                    tooltip: t(
                                      'تسجيل مرجع فارمافلاي',
                                      'Record Pharmafly reference',
                                    ),
                                    icon: const Icon(Icons.link),
                                    onPressed: () => run(() async {
                                      final f = await form(
                                        t(
                                          'تأكيد التسجيل في فارمافلاي',
                                          'Confirm entry in Pharmafly',
                                        ),
                                        {'Reference / المرجع': ''},
                                      );
                                      if (f != null) {
                                        await repo.mirror(
                                          m['document_id'] as String,
                                          f.values.first,
                                        );
                                      }
                                    }),
                                  ),
                                ),
                              if (pendingMirrors.length > shownMirrors.length)
                                Center(
                                  child: TextButton(
                                    onPressed: () => setState(
                                      () => _mirrorLimit += 50,
                                    ),
                                    child: Text(
                                      '${t('عرض المزيد', 'Show more')} (${shownMirrors.length} / ${pendingMirrors.length})',
                                    ),
                                  ),
                                ),
                            ],
                          );
                        }(),
                      ],
                    ),
                    if (repo.owner)
                      ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Text(
                            t(
                              '١. كل يوم، اضغط «تصدير نسخة مشفرة» واحفظها برّه الكمبيوتر.\n٢. جرّب ترجع النسخة على قاعدة فاضية قبل تشغيل النظام، وبعد كده كل شهر.\nالنسخة فيها الصور والمرفقات اللي على الجهاز. بيانات السحابة ليها نسخ احتياطي منفصل.',
                              '1. Each day, select Export encrypted backup and save it off this computer.\n2. Test restoring to an empty database before cutover, then monthly.\nLocal photos and attachments are included. Cloud data needs a separate backup.',
                            ),
                          ),
                          if (repo.owner)
                            Wrap(
                              children: [
                                button(
                                  t(
                                    'تصدير نسخة مشفرة',
                                    'Export encrypted backup',
                                  ),
                                  () => run(() => backup()),
                                ),
                                button(
                                  t('نسخ يومي', 'Daily backup'),
                                  () => run(dailyBackup),
                                ),
                                button(
                                  t(
                                    'استعادة لقاعدة فارغة',
                                    'Restore empty database',
                                  ),
                                  () => run(() => backup(restore: true)),
                                ),
                              ],
                            ),
                          FutureBuilder(
                            future: repo.db.get('backup-meta'),
                            builder: (ctx, s) => Text(
                              '${t('آخر تصدير', 'Last export')}: ${s.data?['at'] ?? '—'}',
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _shortages() {
    _ensureShortageIndex();
    final now = DateTime.now();
    final incomingByProduct = <String, int>{};
    for (final d in repo.drafts) {
      if (d['type'] != 'purchase' ||
          d['confirmed'] != true ||
          d['received'] == true) {
        continue;
      }
      for (final l in (d['lines'] as List? ?? const []).whereType<Map>()) {
        final pid = '${l['product_id'] ?? ''}';
        if (pid.isEmpty) continue;
        incomingByProduct[pid] =
            (incomingByProduct[pid] ?? 0) +
            ((l['quantity'] as num?)?.toInt() ?? 0) *
                ((l['unit_size'] as num?)?.toInt() ?? 1) +
            ((l['bonus'] as num?)?.toInt() ?? 0);
      }
    }
    final products = repo.products
        .where((p) => p.isActive && isValidProductName(p.name))
        .toList();

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: products.length + 1,
      itemBuilder: (ctx, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.icon(
                  onPressed: () => openPharmacyPage(
                    context,
                    const OffersComparatorScreen(),
                    title: t('مقارنة عروض الموردين', 'Compare Supplier Offers'),
                  ),
                  icon: const Icon(Icons.compare_arrows),
                  label: Text(
                    t(
                      'قارن عروض الموردين · Ctrl+Shift+O',
                      'Compare Supplier Offers · Ctrl+Shift+O',
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                t(
                  '١. راجع تواريخ الصلاحية والفترات اللي الصنف كان ناقص فيها.\n٢. عدّل الكمية المقترحة حسب احتياج الصيدلية.\n٣. راجع طلب الشراء قبل اعتماده.\nالكميات اللي من غير تاريخ صلاحية مش داخلة في المتاح للبيع.',
                  'Review expiry and stockout periods before ordering. Unknown-expiry stock is excluded.',
                ),
              ),
              const SizedBox(height: 8),
            ],
          );
        }
        final p = products[index - 1];
        final windowDays = p.data['history_days'] as int? ?? 28;
        final cutoff = now.subtract(Duration(days: windowDays));
        var sold = 0;
        for (final ev in _saleEventsByProduct[p.id] ??
            const <({DateTime at, int units})>[]) {
          if (ev.at.isAfter(cutoff)) sold += ev.units;
        }
        final first = _firstSaleByProduct[p.id];
        final incoming = incomingByProduct[p.id] ?? 0;
        final s = Shortage.calculate(
          product: p,
          sold: sold,
          historyDays: first == null ? 0 : now.difference(first).inDays,
          incoming: incoming,
          now: now,
          lead: p.data['lead_days'] as int? ?? 2,
          review: p.data['review_days'] as int? ?? 7,
          safety: p.data['safety_days'] as int? ?? 3,
          windowDays: windowDays,
        );
        return listTile(
          p.name,
          '${t('متاح', 'Usable')}: ${p.usable(now)} · ${t('كمية مقترحة', 'Suggested units')}: ${s.quantity}\n${s.basis}\n${s.coverageDays != null ? '${s.coverageDays!.toStringAsFixed(1)} ${t('يوم تغطية', 'days coverage')}' : '—'}',
          tap: repo.owner && s.quantity > 0
              ? () => run(() => reorder(p, s.quantity))
              : null,
          trailing: repo.owner
              ? IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => run(() async {
                    final f = await form(
                      t('إعدادات الطلب', 'Reorder settings'),
                      {
                        'Minimum units / حد الطلب': '${p.minimum}',
                        'Target units / المخزون المستهدف':
                            '${p.data['target_units'] ?? p.minimum * 2}',
                        'Lead days / أيام التوريد':
                            '${p.data['lead_days'] ?? 2}',
                        'Review days / أيام المراجعة':
                            '${p.data['review_days'] ?? 7}',
                        'Safety days / أيام الأمان':
                            '${p.data['safety_days'] ?? 3}',
                        'Sales history days / أيام سجل البيع': '$windowDays',
                      },
                    );
                    if (f != null) {
                      final minimum = int.parse(f.values.first);
                      final target = int.parse(f.values.elementAt(1));
                      // Untouched values stay automatic (a week of sales).
                      final manual =
                          p.hasManualMinimum || minimum != p.minimum;
                      await repo.saveProduct({
                        ...p.data,
                        'min_stock_alert': manual
                            ? minimum
                            : (p.data['min_stock_alert'] ?? 5),
                        'min_stock_manual': manual,
                        if (p.data['target_units'] != null ||
                            target != p.minimum * 2)
                          'target_units': target,
                        'lead_days': int.parse(f.values.elementAt(2)),
                        'review_days': int.parse(f.values.elementAt(3)),
                        'safety_days': int.parse(f.values.elementAt(4)),
                        'history_days': int.parse(f.values.elementAt(5)),
                      });
                    }
                  }),
                )
              : null,
        );
      },
    );
  }

  Widget _reports() {
    final summary = _computeReportsSummary();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        button(
          t('مطابقة نقدية اليوم', 'Reconcile today’s cash'),
          () => run(reconciliation),
        ),
        listTile(
          t('صافي الحركات النقدية', 'Net cash movements'),
          money(repo.cashNet(repo.documents)),
        ),
        listTile(
          t(
            'هامش البنود المعروفة التكلفة بعد المرتجعات',
            'Known-cost line margin after returns',
          ),
          '${money(summary.margin)}\n${t('بنود بتكلفة مجهولة مستبعدة', 'Unknown-cost lines excluded')}: ${summary.unknown}',
        ),
        Text(
          t(
            'الأرقام دي من الحركات المؤكدة بس. الحركات المحفوظة على الجهاز ممكن لسه متزامنتش. الربح مش بيتحسب لأي تشغيلة تكلفتها مش معروفة.',
            'Posted documents only. Locally saved transactions may be pending synchronization. Margin is unknown when batch cost is missing.',
          ),
        ),
        for (final e in summary.totals.entries)
          listTile(documentTypeLabel({'type': e.key}), money(e.value)),
        listTile(
          t('قيمة المخزون بالتكلفة', 'Stock value at cost'),
          money(summary.stockCostValue),
        ),
        listTile(
          t('وحدات بتكلفة مجهولة', 'Units with unknown cost'),
          '${summary.unknownCostUnits}',
        ),
        FutureBuilder(
          future: repo.db.get('usage-meta'),
          builder: (context, snapshot) {
            final usage = snapshot.data;
            if (usage == null) {
              return Text(
                t(
                  'سعة السحابة: تظهر بعد المزامنة',
                  'Cloud capacity appears after synchronization.',
                ),
              );
            }
            final database =
                    (usage['database_bytes'] as num) /
                    (usage['database_budget_bytes'] as num),
                storage =
                    (usage['storage_bytes'] as num) /
                    (usage['storage_budget_bytes'] as num);
            return listTile(
              t(
                'حدود الاستضافة المجانية — تحقق من الشروط الحالية',
                'Free hosting budgets — verify current provider terms',
              ),
              '${t('قاعدة البيانات', 'Database')} ${(database * 100).toStringAsFixed(1)}% · ${t('الملفات', 'Files')} ${(storage * 100).toStringAsFixed(1)}%\n${database >= 0.8 || storage >= 0.8 ? t('اقتربت السعة من الحد؛ صدّر الأرشيف قبل الاستمرار', 'Capacity is near its budget; archive/export before continuing.') : ''}',
            );
          },
        ),
      ],
    );
  }
}
