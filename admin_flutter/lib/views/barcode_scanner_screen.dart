import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';
import '../providers/app_provider.dart';

class BarcodeScannerScreen extends StatefulWidget {
  const BarcodeScannerScreen({super.key});
  @override
  State<BarcodeScannerScreen> createState() => _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends State<BarcodeScannerScreen> {
  final scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  final manual = TextEditingController();
  bool returning = false;
  void finish(String? code) {
    if (returning || (code ?? '').trim().isEmpty) return;
    returning = true;
    Navigator.of(context).pop(code!.trim());
  }

  @override
  void dispose() {
    scanner.dispose();
    manual.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ar = context.watch<AppProvider>().isArabic;
    return Scaffold(
      appBar: AppBar(
        title: Text(ar ? 'امسح باركود الصنف' : 'Scan product barcode'),
      ),
      body: Column(
        children: [
          Expanded(
            child: MobileScanner(
              controller: scanner,
              onDetect: (capture) {
                for (final barcode in capture.barcodes) {
                  if ((barcode.rawValue ?? '').isNotEmpty) {
                    finish(barcode.rawValue);
                    break;
                  }
                }
              },
              errorBuilder: (context, error) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    ar
                        ? 'الكاميرا مش متاحة. اسمح باستخدامها من إعدادات الجهاز، أو اكتب الباركود تحت.'
                        : 'Camera unavailable. Allow camera access in device settings, or type the barcode below.',
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: manual,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: ar ? 'اكتب الباركود' : 'Enter barcode',
                      ),
                      onSubmitted: finish,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: ar ? 'استخدم الباركود' : 'Use barcode',
                    icon: const Icon(Icons.check),
                    onPressed: () => finish(manual.text),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
