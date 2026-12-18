import 'package:xml/xml.dart';

/// Decodes only explicitly date-formatted numeric cells. Unknown formats stay raw.
class ExcelDates {
  final bool date1904;
  final List<int> formats;
  ExcelDates(String styles, String workbook)
    : date1904 =
          workbook.isNotEmpty &&
          ['1', 'true'].contains(
            XmlDocument.parse(workbook)
                .findAllElements('workbookPr')
                .firstOrNull
                ?.getAttribute('date1904'),
          ),
      formats = styles.isEmpty
          ? []
          : XmlDocument.parse(styles)
                    .findAllElements('cellXfs')
                    .firstOrNull
                    ?.findElements('xf')
                    .map(
                      (e) =>
                          int.tryParse(e.getAttribute('numFmtId') ?? '') ?? 0,
                    )
                    .toList() ??
                [];

  String? decode(String raw, int style) {
    final format = formats.elementAtOrNull(style);
    final date = format != null && format >= 14 && format <= 17;
    final time = format != null && format >= 18 && format <= 21;
    final combined = format == 22;
    if (!date && !time && !combined) return null;
    final serial = double.tryParse(raw);
    if (serial == null ||
        !serial.isFinite ||
        serial < 0 ||
        serial >= (date1904 ? 2957004 : 2958466)) {
      return null;
    }
    if (time && serial >= 1) return null; // Do not discard elapsed days.
    final day = serial.floor();
    if (!time && !date1904 && day == 60) {
      return null; // Excel's fictional leap day.
    }
    final epoch = date1904
        ? DateTime.utc(1904)
        : day < 60
        ? DateTime.utc(1899, 12, 31)
        : DateTime.utc(1899, 12, 30);
    final seconds = ((serial - day) * 86400).round();
    final value = epoch.add(Duration(days: day, seconds: date ? 0 : seconds));
    String two(int n) => n.toString().padLeft(2, '0');
    final clock =
        '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
    if (time) return clock;
    final calendar =
        '${value.year.toString().padLeft(4, '0')}-${two(value.month)}-${two(value.day)}';
    return combined ? '${calendar}T$clock' : calendar;
  }
}
