import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/excel_dates.dart';

void main() {
  ExcelDates decoder({bool mac = false}) => ExcelDates(
    '<styleSheet><cellXfs><xf numFmtId="0"/><xf numFmtId="14"/><xf numFmtId="20"/><xf numFmtId="22"/></cellXfs></styleSheet>',
    '<workbook><workbookPr date1904="${mac ? 1 : 0}"/></workbook>',
  );
  test('styled dates use workbook epoch and preserve unsupported values', () {
    final dates = decoder();
    expect(dates.decode('45566', 1), '2024-10-01');
    expect(dates.decode('41953', 1), '2014-11-10');
    expect(dates.decode('2.8472222222222222E-2', 2), '00:41:00');
    expect(dates.decode('45566.5', 3), '2024-10-01T12:00:00');
    expect(dates.decode('45566.999999999', 1), '2024-10-01');
    expect(dates.decode('59', 1), '1900-02-28');
    expect(dates.decode('60', 1), isNull);
    expect(dates.decode('61', 1), '1900-03-01');
    expect(dates.decode('45566', 0), isNull);
    expect(dates.decode('2027/01', 1), isNull);
    expect(dates.decode('NaN', 1), isNull);
    expect(dates.decode('1.5', 2), isNull);
    expect(decoder(mac: true).decode('0', 1), '1904-01-01');
    expect(decoder(mac: true).decode('44104', 1), '2024-10-01');
  });
}
