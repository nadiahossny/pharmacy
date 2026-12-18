import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:csv/csv.dart';
import 'package:archive/archive.dart';
import 'package:xml/xml.dart';
import 'ledger.dart';
import 'excel_dates.dart';

enum ImportKind {
  products,
  stockSnapshot,
  suppliers,
  customers,
  openingBalances,
  history,
}

class ImportRow {
  final int number;
  final Json source, value;
  final List<String> issues;
  final List<String> candidates;
  // null = undecided; 'new' = explicitly a different product; UUID = same product.
  String? decision;
  ImportRow(this.number, this.source, this.value, this.issues, this.candidates);
}

class ImportPreview {
  final String name, checksum;
  final Uint8List bytes;
  final ImportKind kind;
  final Map<String, String> mapping;
  final List<ImportRow> rows;
  ImportPreview(
    this.name,
    this.checksum,
    this.bytes,
    this.kind,
    this.mapping,
    this.rows,
  );
  bool get ready =>
      rows.isNotEmpty &&
      rows.every(
        (r) =>
            r.issues.isEmpty &&
            r.decision != 'defer' &&
            (r.candidates.isEmpty || r.decision != null),
      );
}

class ImportService {
  static const fields = [
    'source_id',
    'name',
    'name_ar',
    'barcode',
    'strength',
    'dosage_form',
    'manufacturer',
    'pack_units',
    'strip_units',
    'price',
    'pack_price',
    'strip_price',
    'cost',
    'quantity',
    'expiry_date',
    'batch_number',
    'supplier',
    'reference',
    'date',
    'amount',
    'party_id',
    'party_type',
    'phone',
    'address',
  ];
  static List<List<String>> read(
    String name,
    Uint8List bytes, {
    String? sheet,
    bool decodeExcelDates = false,
    void Function(String reference, String raw)? onExcelDateDecoded,
  }) {
    if (bytes.length > 20 * 1024 * 1024) {
      throw ArgumentError('أقصى حجم 20 ميجا. قسّم الملف الكبير.');
    }
    if (name.toLowerCase().endsWith('.csv')) {
      final text = utf8.decode(bytes).replaceFirst('\uFEFF', '');
      final delimiter = text.split('\n').first.contains(';') ? ';' : ',';
      return CsvToListConverter(
            shouldParseNumbers: false,
            fieldDelimiter: delimiter,
            eol: text.contains('\r\n') ? '\r\n' : '\n',
          )
          .convert(text)
          .map((r) => r.map((v) => v.toString().trim()).toList())
          .toList();
    }
    if (!name.toLowerCase().endsWith('.xlsx')) {
      throw ArgumentError('استخدم ملف CSV بترميز UTF-8 أو XLSX.');
    }
    // Bound inflated ZIP size before decoding untrusted spreadsheet contents.
    final view = ByteData.sublistView(bytes);
    var inflated = 0;
    for (var i = 0; i + 46 < bytes.length; i++) {
      if (view.getUint32(i, Endian.little) == 0x02014b50) {
        final size = view.getUint32(i + 24, Endian.little);
        inflated += size;
        if (size > 32 * 1024 * 1024 || inflated > 100 * 1024 * 1024) {
          throw ArgumentError('الشيت أكبر من الحد الآمن للاستيراد.');
        }
      }
    }
    final archive = ZipDecoder().decodeBytes(bytes);
    String content(String path) {
      final entry = archive.findFile(path);
      return entry == null ? '' : utf8.decode(entry.content as List<int>);
    }

    final worksheets = archive.files
        .where((f) => RegExp(r'^xl/worksheets/sheet\d+\.xml$').hasMatch(f.name))
        .toList();
    var candidates = worksheets
        .where(
          (f) => XmlDocument.parse(content(f.name))
              .findAllElements('c')
              .any(
                (c) =>
                    (c.getElement('v')?.innerText ??
                            c
                                .findAllElements('t')
                                .map((t) => t.innerText)
                                .join())
                        .trim()
                        .isNotEmpty,
              ),
        )
        .toList();
    if (sheet != null) {
      final book = XmlDocument.parse(content('xl/workbook.xml'));
      final rels = XmlDocument.parse(content('xl/_rels/workbook.xml.rels'));
      final selected = book
          .findAllElements('sheet')
          .where((s) => s.getAttribute('name') == sheet)
          .firstOrNull;
      final rel = rels
          .findAllElements('Relationship')
          .where((r) => r.getAttribute('Id') == selected?.getAttribute('r:id'))
          .firstOrNull;
      final target = rel
          ?.getAttribute('Target')
          ?.replaceFirst(RegExp(r'^/'), '');
      candidates = worksheets
          .where((f) => f.name == target || f.name == 'xl/$target')
          .toList();
    }
    if (candidates.isEmpty) return [];
    if (candidates.length != 1) {
      throw ArgumentError(
        'Choose one populated worksheet. / اختار ورقة واحدة فيها بيانات.',
      );
    }
    final stringsXml = content('xl/sharedStrings.xml');
    final strings = stringsXml.isEmpty
        ? <String>[]
        : XmlDocument.parse(stringsXml)
              .findAllElements('si')
              .map((s) => s.findAllElements('t').map((t) => t.innerText).join())
              .toList();
    final dates = decodeExcelDates
        ? ExcelDates(content('xl/styles.xml'), content('xl/workbook.xml'))
        : null;
    final rows = <List<String>>[];
    for (final row in XmlDocument.parse(
      content(candidates.single.name),
    ).findAllElements('row')) {
      final sourceRow =
          int.tryParse(row.getAttribute('r') ?? '') ?? rows.length + 1;
      if (sourceRow <= rows.length || sourceRow > 1048576) {
        throw ArgumentError('مكان الصف في الشيت غير صحيح.');
      }
      while (rows.length < sourceRow - 1) {
        rows.add(<String>[]);
      }
      final cells = <String>[];
      for (final cell in row.findElements('c')) {
        final reference = cell.getAttribute('r') ?? '';
        final letters = RegExp(r'^[A-Z]+').stringMatch(reference) ?? '';
        var column = 0;
        for (final c in letters.codeUnits) {
          column = column * 26 + c - 64;
        }
        if (column <= 0 || column > 512) {
          throw ArgumentError('أعمدة الشيت كتير أو مش صحيحة.');
        }
        while (cells.length < column) {
          cells.add('');
        }
        final raw = cell.getElement('v')?.innerText ?? '';
        final type = cell.getAttribute('t');
        if (cell.getElement('f') != null) {
          throw ArgumentError('صدّر القيم بس؛ المعادلات مش مقبولة.');
        }
        cells[column - 1] = type == 's'
            ? strings[int.parse(raw)]
            : type == 'inlineStr'
            ? cell.findAllElements('t').map((t) => t.innerText).join()
            : raw;
        if (dates != null && (type == null || type == 'n')) {
          final decoded = dates.decode(
            raw,
            int.tryParse(cell.getAttribute('s') ?? '') ?? 0,
          );
          if (decoded != null) {
            cells[column - 1] = decoded;
            onExcelDateDecoded?.call(reference, raw);
          }
        }
      }
      rows.add(cells);
    }
    if (rows.isEmpty) return rows;
    final width = rows.first.length;
    return rows
        .map(
          (r) => List.generate(width, (i) => i < r.length ? r[i].trim() : ''),
        )
        .toList();
  }

  static String? date(String text) {
    if (text.isEmpty) return null;
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) {
      throw ArgumentError('اكتب التاريخ بالشكل YYYY-MM-DD.');
    }
    final parsed = DateTime.tryParse(text);
    if (parsed == null || parsed.toIso8601String().substring(0, 10) != text) {
      throw ArgumentError('التاريخ غير صحيح.');
    }
    return text;
  }

  static Future<ImportPreview> preview(
    String name,
    Uint8List bytes,
    ImportKind kind,
    Map<String, String> mapping,
    List<Product> products,
  ) async {
    final table = read(name, bytes);
    if (table.length < 2 || table.length > 5001) {
      throw ArgumentError('استورد من 1 لـ 5000 صف في المرة.');
    }
    final headers = table.first;
    if (headers.toSet().length != headers.length) {
      throw ArgumentError('عناوين الأعمدة لازم تكون مختلفة عن بعض.');
    }
    final hash = (await Sha256().hash(
      bytes,
    )).bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    final rows = <ImportRow>[], keys = <String>{};
    for (var index = 1; index < table.length; index++) {
      if (table[index].every((s) => s.isEmpty)) continue;
      final source = <String, dynamic>{
        for (var i = 0; i < headers.length; i++)
          headers[i]: i < table[index].length ? table[index][i] : '',
      };
      String field(String key) => source[mapping[key]] as String? ?? '';
      final issues = <String>[], value = <String, dynamic>{};
      final candidates = <String>[];
      try {
        if (kind == ImportKind.suppliers || kind == ImportKind.customers) {
          if (field('source_id').isEmpty || field('name').isEmpty) {
            throw ArgumentError('لازم كود ثابت واسم لكل صنف.');
          }
          value.addAll({
            'source_id': field('source_id'),
            'name': field('name'),
            'phone': field('phone'),
            'address': field('address'),
          });
          if (!keys.add(field('source_id'))) issues.add('Repeated source ID.');
        } else if (kind == ImportKind.history ||
            kind == ImportKind.openingBalances) {
          if (field('reference').isEmpty ||
              field('party_id').isEmpty ||
              !['customer', 'supplier'].contains(field('party_type'))) {
            throw ArgumentError(
              'Reference, party ID and customer/supplier party type are required.',
            );
          }
          final amount = num.tryParse(field('amount'));
          if (amount == null || !amount.isFinite) {
            throw ArgumentError('لازم تكتب المبلغ.');
          }
          value.addAll({
            'reference': field('reference'),
            'party_id': field('party_id'),
            'party_type': field('party_type'),
            'balance_minor': (amount * 100).round(),
            'date': date(field('date')),
          });
          if (!keys.add(
            '${field('party_type')}:${field('party_id')}:${field('reference')}',
          )) {
            issues.add('Repeated reference in this file.');
          }
        } else {
          if (field('name').isEmpty) {
            throw ArgumentError('لازم تكتب اسم الصنف.');
          }
          final price = num.tryParse(field('price'));
          final pack = int.tryParse(field('pack_units'));
          if (price == null || pack == null || pack <= 0) {
            throw ArgumentError('لازم تكتب السعر وعدد وحدات العلبة.');
          }
          final quantity = int.tryParse(field('quantity'));
          if (kind == ImportKind.stockSnapshot &&
              (quantity == null || quantity < 0)) {
            throw ArgumentError(
              'Nonnegative base-unit stock quantity required.',
            );
          }
          final cost = field('cost').isEmpty
              ? null
              : num.parse(field('cost')) * 100;
          if (cost != null && (!cost.isFinite || cost < 0)) {
            throw ArgumentError('تكلفة الشراء غير صحيحة.');
          }
          final expiry = date(field('expiry_date'));
          final strip = field('strip_units').isEmpty
              ? null
              : int.parse(field('strip_units'));
          if (strip != null && (strip <= 0 || pack % strip != 0)) {
            throw ArgumentError('وحدات الشريط لازم تقسم وحدات العلبة من غير باقي.');
          }
          value.addAll({
            'source_id': field('source_id'),
            'name': field('name'),
            'name_ar': field('name_ar'),
            'barcode': field('barcode'),
            'strength': field('strength'),
            'dosage_form': field('dosage_form'),
            'manufacturer': field('manufacturer'),
            'pack_units': pack,
            'strip_units': strip,
            'price_minor': piastres(price),
            'cost_minor': cost,
            'quantity': quantity,
            'expiry_date': expiry,
            'batch_number': field('batch_number'),
            'supplier': field('supplier'),
          });
          if (field('pack_price').isNotEmpty) {
            value['pack_price_minor'] = piastres(
              num.parse(field('pack_price')),
            );
          }
          if (field('strip_price').isNotEmpty) {
            value['strip_price_minor'] = piastres(
              num.parse(field('strip_price')),
            );
          }
          final key = field('source_id').isNotEmpty
              ? 'source:${field('source_id')}'
              : field('barcode').isNotEmpty
              ? 'barcode:${field('barcode')}'
              : 'name:${normalize(field('name'))}:${field('strength')}:$pack:${field('manufacturer')}';
          value['source_key'] = key;
          final rowKey = kind == ImportKind.stockSnapshot
              ? '$key:${field('batch_number')}:${field('expiry_date')}'
              : key;
          if (!keys.add(rowKey)) {
            issues.add('Repeated source product/batch key.');
          }
          for (final p in products) {
            if ((field('barcode').isNotEmpty &&
                    p.data['barcode'] == field('barcode')) ||
                (field('source_id').isNotEmpty &&
                    p.data['source_id'] == field('source_id')) ||
                normalize(p.name).contains(normalize(field('name'))) ||
                _distance(normalize(p.name), normalize(field('name'))) <= 2) {
              candidates.add(p.id);
            }
          }
        }
      } catch (e) {
        issues.add(e.toString());
      }
      rows.add(ImportRow(index + 1, source, value, issues, candidates));
    }
    return ImportPreview(name, hash, bytes, kind, Map.of(mapping), rows);
  }

  static int _distance(String a, String b) {
    if ((a.length - b.length).abs() > 2) return 3;
    var previous = List.generate(b.length + 1, (i) => i);
    for (var i = 0; i < a.length; i++) {
      final current = [i + 1];
      for (var j = 0; j < b.length; j++) {
        final options = [
          current[j] + 1,
          previous[j + 1] + 1,
          previous[j] + (a[i] == b[j] ? 0 : 1),
        ]..sort();
        current.add(options.first);
      }
      previous = current;
    }
    return previous.last;
  }
}
