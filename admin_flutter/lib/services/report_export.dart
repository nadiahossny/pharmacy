import '../widgets/managed_dialog.dart';
import 'dart:convert';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../core/app_identity.dart';

class ReportExport {
  static Future<void> printRange(
    BuildContext context,
    String title,
    List<String> headers,
    List<List<String>> rows, {
    bool arabic = true,
  }) async {
    if (rows.isEmpty) return;
    final start = TextEditingController(text: '1'),
        end = TextEditingController(
          text: '${rows.length < 250 ? rows.length : 250}',
        );
    String? error;
    final range = await showDialog<(int, int)>(
      context: context,
      builder: (ctx) => ManagedDialog(
        controllers: [start, end],
        child: StatefulBuilder(
          builder: (ctx, set) => AlertDialog(
            title: Text(arabic ? 'اختار صفوف الطباعة' : 'Choose print rows'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${rows.length} ${arabic ? 'صف، بحد أقصى ١٠٠٠ صف في المرة' : 'rows; maximum 1000 per print job'}',
                  ),
                  TextField(
                    controller: start,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: arabic ? 'من صف' : 'From row',
                    ),
                  ),
                  TextField(
                    controller: end,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: arabic ? 'لحد صف' : 'To row',
                    ),
                  ),
                  if (error != null) Text(error!),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(arabic ? 'إلغاء' : 'Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  final a = int.tryParse(start.text) ?? 0,
                      b = int.tryParse(end.text) ?? 0;
                  if (a < 1 || b < a || b > rows.length || b - a >= 1000) {
                    set(
                      () => error = arabic
                          ? 'راجع مدى الصفوف'
                          : 'Check row range',
                    );
                    return;
                  }
                  Navigator.pop(ctx, (a - 1, b));
                },
                child: Text(arabic ? 'طباعة' : 'Print'),
              ),
            ],
          ),
        ),
      ),
    );
    if (range != null) {
      await printRows(
        title,
        headers,
        rows.sublist(range.$1, range.$2),
        arabic: arabic,
      );
    }
  }

  static Uint8List csv(List<String> headers, List<List<String>> rows) {
    String safe(String v) =>
        RegExp(r'^[\s]*[=+@\-\t\r]').hasMatch(v) && num.tryParse(v) == null
        ? "'$v"
        : v;
    return Uint8List.fromList(
      utf8.encode(
        '\uFEFF${const ListToCsvConverter().convert([headers.map(safe).toList(), ...rows.map((r) => r.map(safe).toList())])}',
      ),
    );
  }

  /// Asks where to save a CSV (opens in Excel). Returns the saved path, or
  /// null when the user cancels.
  static Future<String?> save(
    String title,
    List<String> headers,
    List<List<String>> rows, {
    String fileName = 'pharmacy-report.csv',
  }) async {
    final uri = await FilePicker.saveFile(
      dialogTitle: title,
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: ['csv'],
      bytes: csv(headers, rows),
    );
    if (uri == null) return null;
    return uri.isScheme('file') ? uri.toFilePath() : uri.toString();
  }

  static Future<Uint8List> pdf(
    String title,
    List<String> headers,
    List<List<String>> rows, {
    bool arabic = true,
  }) async {
    final font = pw.Font.ttf(await rootBundle.load(AppIdentity.receiptFont));
    final doc = pw.Document(
      theme: pw.ThemeData.withFont(base: font, bold: font),
    );
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        maxPages: 500,
        textDirection: arabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        header: (_) => pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 12),
          child: pw.Text(title, style: pw.TextStyle(fontSize: 16)),
        ),
        footer: (c) => pw.Text('${c.pageNumber} / ${c.pagesCount}'),
        build: (_) => [
          pw.TableHelper.fromTextArray(
            headers: arabic ? headers.reversed.toList() : headers,
            data: arabic ? rows.map((r) => r.reversed.toList()).toList() : rows,
            cellAlignment: arabic
                ? pw.Alignment.centerRight
                : pw.Alignment.centerLeft,
            headerDirection: arabic
                ? pw.TextDirection.rtl
                : pw.TextDirection.ltr,
            tableDirection: arabic
                ? pw.TextDirection.rtl
                : pw.TextDirection.ltr,
            cellStyle: const pw.TextStyle(fontSize: 8),
            headerStyle: pw.TextStyle(
              fontSize: 9,
              fontWeight: pw.FontWeight.bold,
            ),
            cellPadding: const pw.EdgeInsets.all(5),
          ),
        ],
      ),
    );
    return doc.save();
  }

  static Future<void> printRows(
    String title,
    List<String> headers,
    List<List<String>> rows, {
    bool arabic = true,
  }) async {
    final bytes = await pdf(title, headers, rows, arabic: arabic);
    await Printing.layoutPdf(name: title, onLayout: (_) => bytes);
  }
}
