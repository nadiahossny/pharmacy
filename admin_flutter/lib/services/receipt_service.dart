import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:flutter/services.dart';
import '../models/order_model.dart';
import '../core/app_identity.dart';

class ReceiptService {
  static Future<void> printOrderReceipt({
    required OrderModel order,
    required String pharmacyName,
    required String pharmacyPhone,
    required String pharmacyAddress,
    required String currency,
    double paperWidth = 80,
  }) async {
    final bytes = await buildOrderReceipt(
      order: order,
      pharmacyName: pharmacyName,
      pharmacyPhone: pharmacyPhone,
      pharmacyAddress: pharmacyAddress,
      currency: currency,
      paperWidth: paperWidth,
    );
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: 'Invoice_${order.id}',
    );
  }

  static Future<Uint8List> buildOrderReceipt({
    required OrderModel order,
    required String pharmacyName,
    required String pharmacyPhone,
    required String pharmacyAddress,
    required String currency,
    double paperWidth = 80,
  }) async {
    final doc = pw.Document();

    final dateFormat = DateFormat('yyyy-MM-dd HH:mm');
    final formattedDate = dateFormat.format(order.createdAt);

    // Try to load standard font
    final font = pw.Font.ttf(await rootBundle.load(AppIdentity.receiptFont));
    final fontBold = font;

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(
          paperWidth * PdfPageFormat.mm,
          double.infinity,
        ),
        margin: const pw.EdgeInsets.all(12),
        theme: pw.ThemeData.withFont(base: font, bold: fontBold),
        build: (pw.Context context) {
          return pw.Directionality(
            textDirection: pw.TextDirection.rtl,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                // Pharmacy Header
                pw.Text(
                  pharmacyName,
                  style: pw.TextStyle(
                    fontSize: 16,
                    fontWeight: pw.FontWeight.bold,
                  ),
                  textAlign: pw.TextAlign.center,
                ),
                pw.SizedBox(height: 2),
                pw.Text(
                  pharmacyAddress,
                  style: const pw.TextStyle(fontSize: 9),
                  textAlign: pw.TextAlign.center,
                ),
                pw.Text(
                  'هاتف / دليفري: $pharmacyPhone',
                  style: const pw.TextStyle(fontSize: 9),
                  textAlign: pw.TextAlign.center,
                ),
                pw.Divider(thickness: 1),

                // Order Meta
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'طلب رقم: RX-${order.id.substring(0, order.id.length > 8 ? 8 : order.id.length).toUpperCase()}',
                      style: pw.TextStyle(
                        fontSize: 10,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.Text(
                      formattedDate,
                      style: const pw.TextStyle(fontSize: 8),
                    ),
                  ],
                ),
                pw.SizedBox(height: 4),

                // Customer Details
                pw.Container(
                  width: double.infinity,
                  padding: const pw.EdgeInsets.all(6),
                  decoration: pw.BoxDecoration(
                    color: PdfColors.grey200,
                    borderRadius: pw.BorderRadius.circular(4),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'العميل: ${order.customerName}',
                        style: pw.TextStyle(
                          fontSize: 10,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                      pw.Text(
                        'الهاتف: ${order.phone}',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                      pw.Text(
                        'العنوان: ${order.deliveryAddress}',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                      if (order.assignedDriver != null &&
                          order.assignedDriver!.isNotEmpty)
                        pw.Text(
                          'الطيار: ${order.assignedDriver}',
                          style: pw.TextStyle(
                            fontSize: 9,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.blue800,
                          ),
                        ),
                    ],
                  ),
                ),
                pw.SizedBox(height: 8),

                // Items Table
                pw.Text(
                  'الأدوية المصروفة',
                  style: pw.TextStyle(
                    fontSize: 11,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Table(
                  border: pw.TableBorder.symmetric(
                    inside: const pw.BorderSide(color: PdfColors.grey300),
                  ),
                  columnWidths: {
                    0: const pw.FlexColumnWidth(3),
                    1: const pw.FlexColumnWidth(1),
                    2: const pw.FlexColumnWidth(1.5),
                    3: const pw.FlexColumnWidth(1.5),
                  },
                  children: [
                    pw.TableRow(
                      decoration: const pw.BoxDecoration(
                        color: PdfColors.grey300,
                      ),
                      children: [
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(4),
                          child: pw.Text(
                            'الصنف',
                            style: pw.TextStyle(
                              fontSize: 8,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(4),
                          child: pw.Text(
                            'العدد',
                            style: pw.TextStyle(
                              fontSize: 8,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(4),
                          child: pw.Text(
                            'السعر',
                            style: pw.TextStyle(
                              fontSize: 8,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(4),
                          child: pw.Text(
                            'الإجمالي',
                            style: pw.TextStyle(
                              fontSize: 8,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (order.items.isEmpty)
                      pw.TableRow(
                        children: [
                          pw.Padding(
                            padding: const pw.EdgeInsets.all(4),
                            child: pw.Text(
                              'صرف روشتة / مستلزمات طبية',
                              style: const pw.TextStyle(fontSize: 8),
                            ),
                          ),
                          pw.Padding(
                            padding: const pw.EdgeInsets.all(4),
                            child: pw.Text(
                              '1',
                              style: const pw.TextStyle(fontSize: 8),
                            ),
                          ),
                          pw.Padding(
                            padding: const pw.EdgeInsets.all(4),
                            child: pw.Text(
                              '${order.totalAmount.toStringAsFixed(2)} $currency',
                              style: const pw.TextStyle(fontSize: 8),
                            ),
                          ),
                          pw.Padding(
                            padding: const pw.EdgeInsets.all(4),
                            child: pw.Text(
                              '${order.totalAmount.toStringAsFixed(2)} $currency',
                              style: const pw.TextStyle(fontSize: 8),
                            ),
                          ),
                        ],
                      )
                    else
                      ...order.items.map(
                        (item) => pw.TableRow(
                          children: [
                            pw.Padding(
                              padding: const pw.EdgeInsets.all(3),
                              child: pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Text(
                                    item.medicineName,
                                    style: const pw.TextStyle(fontSize: 8),
                                  ),
                                  if (item.instructions != null &&
                                      item.instructions!.isNotEmpty)
                                    pw.Text(
                                      item.instructions!,
                                      style: const pw.TextStyle(
                                        fontSize: 7,
                                        color: PdfColors.grey700,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            pw.Padding(
                              padding: const pw.EdgeInsets.all(3),
                              child: pw.Text(
                                '${item.quantity}',
                                style: const pw.TextStyle(fontSize: 8),
                              ),
                            ),
                            pw.Padding(
                              padding: const pw.EdgeInsets.all(3),
                              child: pw.Text(
                                item.unitPrice.toStringAsFixed(2),
                                style: const pw.TextStyle(fontSize: 8),
                              ),
                            ),
                            pw.Padding(
                              padding: const pw.EdgeInsets.all(3),
                              child: pw.Text(
                                item.totalPrice.toStringAsFixed(2),
                                style: const pw.TextStyle(fontSize: 8),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                pw.Divider(thickness: 1),

                // Financial Summary
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'المجموع: ',
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                    pw.Text(
                      '${order.totalAmount.toStringAsFixed(2)} $currency',
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ],
                ),
                if (order.deliveryFee > 0)
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'خدمة التوصيل: ',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                      pw.Text(
                        '+${order.deliveryFee.toStringAsFixed(2)} $currency',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                    ],
                  ),
                if (order.discount > 0)
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'الخصم: ',
                        style: const pw.TextStyle(
                          fontSize: 9,
                          color: PdfColors.red700,
                        ),
                      ),
                      pw.Text(
                        '-${order.discount.toStringAsFixed(2)} $currency',
                        style: const pw.TextStyle(
                          fontSize: 9,
                          color: PdfColors.red700,
                        ),
                      ),
                    ],
                  ),
                pw.SizedBox(height: 3),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(
                    vertical: 4,
                    horizontal: 6,
                  ),
                  decoration: pw.BoxDecoration(
                    color: PdfColors.teal50,
                    border: pw.Border.all(color: PdfColors.teal700, width: 1),
                    borderRadius: pw.BorderRadius.circular(4),
                  ),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'المطلوب دفعه: ',
                        style: pw.TextStyle(
                          fontSize: 12,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                      pw.Text(
                        '${order.netTotal.toStringAsFixed(2)} $currency',
                        style: pw.TextStyle(
                          fontSize: 13,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.teal900,
                        ),
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(height: 8),

                // Footer
                pw.Text(
                  'مع تمنياتنا لكم بالشفاء العاجل ودوام الصحة',
                  style: pw.TextStyle(
                    fontSize: 9,
                    fontWeight: pw.FontWeight.bold,
                  ),
                  textAlign: pw.TextAlign.center,
                ),
                pw.Text(
                  'شكراً لاختياركم صيدليتنا',
                  style: const pw.TextStyle(fontSize: 8),
                  textAlign: pw.TextAlign.center,
                ),
                pw.SizedBox(height: 4),
                pw.BarcodeWidget(
                  barcode: pw.Barcode.code128(),
                  data: order.id.replaceAll('-', ''),
                  width: 120,
                  height: 30,
                  drawText: false,
                ),
              ],
            ),
          );
        },
      ),
    );

    return doc.save();
  }
}
