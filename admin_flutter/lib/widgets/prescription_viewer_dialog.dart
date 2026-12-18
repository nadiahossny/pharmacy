import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/constants.dart';
import '../models/prescription_model.dart';

class PrescriptionViewerDialog extends StatefulWidget {
  final PrescriptionModel prescription;
  final String customerName;

  const PrescriptionViewerDialog({
    super.key,
    required this.prescription,
    required this.customerName,
  });

  static Future<void> show(
    BuildContext context,
    PrescriptionModel prescription,
    String customerName,
  ) {
    return showDialog(
      context: context,
      builder: (ctx) => PrescriptionViewerDialog(
        prescription: prescription,
        customerName: customerName,
      ),
    );
  }

  @override
  State<PrescriptionViewerDialog> createState() =>
      _PrescriptionViewerDialogState();
}

class _PrescriptionViewerDialogState extends State<PrescriptionViewerDialog> {
  final TransformationController _transformController =
      TransformationController();
  int _rotationQuarterTurns = 0;

  void _rotateClockwise() {
    setState(() {
      _rotationQuarterTurns = (_rotationQuarterTurns + 1) % 4;
    });
  }

  void _resetZoom() {
    setState(() {
      _transformController.value = Matrix4.identity();
      _rotationQuarterTurns = 0;
    });
  }

  @override
  void dispose() {
    _transformController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Dialog(
      backgroundColor: isDark ? AppColors.surfaceDark : Colors.white,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Container(
        width: 800,
        height: 680,
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            // Header Bar
            Row(
              children: [
                Icon(
                  Icons.medical_information_rounded,
                  color: Theme.of(context).colorScheme.primary,
                  size: 26,
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'معاينة روشتة: ${widget.customerName}',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        widget.prescription.originalFileName,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                // Quick Controls
                IconButton(
                  tooltip: 'تدوير الصورة 90 درجة',
                  icon: Icon(Icons.rotate_right_rounded),
                  onPressed: _rotateClockwise,
                ),
                IconButton(
                  tooltip: 'إعادة ضبط التكبير',
                  icon: Icon(Icons.restart_alt_rounded),
                  onPressed: _resetZoom,
                ),
                IconButton(
                  tooltip: 'نسخ رابط الصورة',
                  icon: Icon(Icons.copy_rounded),
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(text: widget.prescription.publicUrl),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('تم نسخ رابط الروشتة')),
                    );
                  },
                ),
                IconButton(
                  tooltip: 'فتح في المتصفح',
                  icon: Icon(Icons.open_in_new_rounded),
                  onPressed: () async {
                    final uri = Uri.parse(widget.prescription.publicUrl);
                    if (await canLaunchUrl(uri)) {
                      await launchUrl(
                        uri,
                        mode: LaunchMode.externalApplication,
                      );
                    }
                  },
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const Divider(height: 20),

            // Image Canvas with Interactive Viewer
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.bgDark
                      : Theme.of(context).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isDark
                        ? AppColors.borderDark
                        : AppColors.borderLight,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: RotatedBox(
                  quarterTurns: _rotationQuarterTurns,
                  child: InteractiveViewer(
                    transformationController: _transformController,
                    minScale: 0.8,
                    maxScale: 6.0,
                    boundaryMargin: const EdgeInsets.all(40),
                    child: Center(
                      child: Image.network(
                        widget.prescription.publicUrl,
                        fit: BoxFit.contain,
                        loadingBuilder: (context, child, loadingProgress) {
                          if (loadingProgress == null) return child;
                          return Center(
                            child: CircularProgressIndicator(
                              value: loadingProgress.expectedTotalBytes != null
                                  ? loadingProgress.cumulativeBytesLoaded /
                                        loadingProgress.expectedTotalBytes!
                                  : null,
                            ),
                          );
                        },
                        errorBuilder: (context, error, stackTrace) {
                          return Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.broken_image_rounded,
                                  size: 48,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                                SizedBox(height: 8),
                                Text(
                                  'تعذر تحميل صورة الروشتة',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                                SizedBox(height: 4),
                                Text(
                                  widget.prescription.publicUrl,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(height: 12),

            // Zoom tips
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.zoom_in_rounded,
                  size: 16,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                SizedBox(width: 6),
                Text(
                  'استخدم عجلة الفأرة أو اللمس للتكبير والتحريك لقراءة الروشتة بوضوح',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
