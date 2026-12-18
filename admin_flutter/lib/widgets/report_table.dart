import 'dart:math';
import 'package:flutter/material.dart';
import 'table_style.dart';

/// PharmaFly exports some reports with English column names. Show them in
/// Arabic; matching and sorting still use the original header text.
const _headerAr = {
  'ID': 'الكود',
  'Name': 'اسم الصنف',
  'Sales Price': 'سعر البيع',
  'SalesPrice': 'سعر البيع',
  'Packs': 'العبوات',
  'Units': 'الوحدات',
  'Qnt': 'الكمية',
  'Primary Vendor': 'المورد الأساسي',
  'Category': 'التصنيف',
  'Sales Value': 'قيمة البيع',
  'Cost Value': 'قيمة التكلفة',
  'Average Profit': 'متوسط الربح',
};
String arabicHeader(String h) => _headerAr[h.trim()] ?? h;

class ReportTable extends StatefulWidget {
  final List<String> headers;
  final List<List<String>> rows;
  final void Function(int)? onRow;
  final void Function(int, bool)? onSort;
  const ReportTable({
    super.key,
    required this.headers,
    required this.rows,
    this.onRow,
    this.onSort,
  });
  @override
  State<ReportTable> createState() => _ReportTableState();
}

class _ReportTableState extends State<ReportTable> {
  String display(String value, [String header = '']) {
    if (RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-').hasMatch(value)) {
      return '${value.substring(0, 8)}…';
    }
    if (RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:').hasMatch(value)) {
      final date = DateTime.tryParse(value)?.toLocal();
      if (date != null) {
        return date.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
      }
    }
    final isoDate = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
    if (isoDate != null) {
      final y = isoDate.group(1)!;
      final m = int.tryParse(isoDate.group(2)!) ?? 1;
      final d = int.tryParse(isoDate.group(3)!) ?? 1;
      return '$d/$m/$y';
    }
    final h = header.trim();
    if (h == 'الوقت') {
      final frac = double.tryParse(value);
      if (frac != null && frac >= 0 && frac < 1) {
        final totalMinutes = (frac * 24 * 60).floor();
        final hours = totalMinutes ~/ 60;
        final minutes = totalMinutes % 60;
        return '$hours:${minutes.toString().padLeft(2, '0')}';
      }
    }
    if (h == 'نسبة خصم اخر شراء') {
      final ratio = double.tryParse(value);
      if (ratio != null && ratio > 0 && ratio <= 1) {
        return '${(ratio * 100).round()}%';
      }
    }
    if (RegExp(r'^-?(?:0|[1-9]\d*)\.\d{3,}$').hasMatch(value)) {
      final parsed = double.tryParse(value);
      if (parsed != null) {
        final decimals = ['نسبة الخصم', '1% ضريبة'].contains(h) ? 3 : 2;
        return parsed
            .toStringAsFixed(decimals)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
      }
    }
    return value;
  }

  int _columnFlex(String header) {
    final h = header.trim();
    if (h.isEmpty || h == 'ط' || h == 'ن') {
      return 5;
    }
    if ([
      'ID',
      'كود',
      'الكود',
      'Packs',
      'Units',
      'Qnt',
      'علب',
      'أجزاء',
      'العبوات',
      'الوحدات',
      'عدد الاجزاء',
      'الرصيد الحالى',
      'المخزن',
      'المطلوب',
      'الموجود',
      'المتوسط',
      'الخصم',
      'الباقى',
      'بواسطة',
      'الضريبة',
      'خصم اضافى',
    ].contains(h)) {
      return 10;
    }
    if ([
      'Sales Price',
      'SalesPrice',
      'Sales Value',
      'Cost Value',
      'Average Profit',
      'نسبة المكسب',
      'اخر مورد',
      'سعر البيع',
      'السعر',
      'القيمة',
      'العملية',
      '1% ضريبة',
      'تاريخ الفاتورة',
      'التاريخ',
      'الوقت',
      'رقم الفاتورة',
      'كود البيع',
      'مبيعات؟',
      'نوعية البيع',
      'كود العميل',
      'المجموع',
      'المدفوع',
      'الصلاحية الفعلية',
      'الصلاحية الافتراضية',
      'اسم الصنف التفصيلى',
      'نسبة الخصم',
      'متوسط التكلفة',
      '%متوسط التكلفة',
      'اخر شراء',
      'نسبة خصم اخر شراء',
      'ملاحظات',
    ].contains(h)) {
      return 14;
    }
    if ([
      'Name',
      'اسم الصنف',
      'الاسم',
      'Primary Vendor',
      'اسم المورد',
      'المورد الأساسى',
      'المورد',
    ].contains(h)) {
      return 28;
    }
    return 18;
  }

  double _minColumnWidth(String header) {
    final flex = _columnFlex(header);
    if (flex <= 5) return 36;
    if (flex <= 10) return 68;
    if (flex <= 14) return 94;
    if (flex >= 28) return 175;
    return 120;
  }

  int page = 0;
  int pageSize = 25;
  int? sort;
  bool ascending = true;
  final horizontal = ScrollController();
  @override
  void dispose() {
    horizontal.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ReportTable old) {
    super.didUpdateWidget(old);
    if (old.rows != widget.rows) {
      page = 0;
    }
    if (old.headers.length != widget.headers.length) {
      sort = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = [for (var i = 0; i < widget.rows.length; i++) i];
    if (widget.headers.isEmpty) return const SizedBox();
    if (sort != null) {
      final activeSort = sort!.clamp(0, widget.headers.length - 1);
      rows.sort((a, b) {
        final av = widget.rows[a].elementAtOrNull(activeSort) ?? '',
            bv = widget.rows[b].elementAtOrNull(activeSort) ?? '';
        final an = num.tryParse(av), bn = num.tryParse(bv);
        final order = an != null && bn != null
            ? an.compareTo(bn)
            : av.compareTo(bv);
        return (ascending ? 1 : -1) * order;
      });
    }
    final totalPages = max(1, (rows.length + pageSize - 1) ~/ pageSize);
    if (page >= totalPages) page = totalPages - 1;
    final start = min(page * pageSize, max(0, rows.length - 1));
    final shown = rows.skip(page * pageSize).take(pageSize).toList();
    final rowHeight = max(
      48.0,
      MediaQuery.textScalerOf(context).scale(13) * 3 + 12,
    );
    final colors = Theme.of(context).colorScheme;
    final minTableWidth = widget.headers.fold<double>(
      0,
      (sum, h) => sum + _minColumnWidth(h),
    );
    final flexes = [for (final h in widget.headers) _columnFlex(h)];
    final style = TableStyle.of(context);
    final borderColor = style.border;
    return LayoutBuilder(
      builder: (context, outer) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              Text(
                '${rows.isEmpty ? 0 : start + 1}–${min((page + 1) * pageSize, rows.length)} / ${rows.length}',
              ),
              IconButton(
                tooltip: 'الأولى',
                onPressed: page > 0 ? () => setState(() => page = 0) : null,
                icon: const Icon(Icons.first_page),
              ),
              IconButton(
                tooltip: 'السابق',
                onPressed: page > 0 ? () => setState(() => page--) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: 'التالي',
                onPressed: (page + 1) * pageSize < rows.length
                    ? () => setState(() => page++)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
              IconButton(
                tooltip: 'الأخيرة',
                onPressed: (page + 1) * pageSize < rows.length
                    ? () => setState(() => page = totalPages - 1)
                    : null,
                icon: const Icon(Icons.last_page),
              ),
              DropdownButton<int>(
                value: pageSize,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 25, child: Text('25 / صفحة')),
                  DropdownMenuItem(value: 50, child: Text('50 / صفحة')),
                  DropdownMenuItem(value: 100, child: Text('100 / صفحة')),
                ],
                onChanged: (v) {
                  if (v != null) {
                    setState(() {
                      pageSize = v;
                      page = 0;
                    });
                  }
                },
              ),
              if (minTableWidth > outer.maxWidth)
                const Text('↔ اسحب الجدول يمين وشمال عشان تشوف باقي الأعمدة'),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => Scrollbar(
                controller: horizontal,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: horizontal,
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: max(box.maxWidth, minTableWidth),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(color: borderColor),
                      ),
                      child: Column(
                        children: [
                          Container(
                            height: rowHeight,
                            color: style.headerBackground,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (var c = 0; c < widget.headers.length; c++)
                                  Expanded(
                                    flex: flexes[c],
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        border: BorderDirectional(
                                          end: c < widget.headers.length - 1
                                              ? BorderSide(
                                                  color: style.header.color!
                                                      .withValues(alpha: 0.18),
                                                )
                                              : BorderSide.none,
                                        ),
                                      ),
                                      child: TextButton(
                                        style: TextButton.styleFrom(
                                          foregroundColor: style.header.color,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 4,
                                          ),
                                          shape: const RoundedRectangleBorder(),
                                        ),
                                        onPressed: () => setState(() {
                                          ascending = sort == c
                                              ? !ascending
                                              : true;
                                          sort = c;
                                          widget.onSort?.call(sort!, ascending);
                                        }),
                                        child: Align(
                                          alignment:
                                              AlignmentDirectional.centerStart,
                                          child: Text(
                                            '${arabicHeader(widget.headers[c])}${sort == c ? (ascending ? ' ↑' : ' ↓') : ''}',
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: style.header.copyWith(
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: ListView.builder(
                              itemCount: shown.length,
                              itemBuilder: (context, i) {
                                final index = shown[i];
                                return Material(
                                  color: i.isEven
                                      ? colors.surface
                                      : style.stripe,
                                  child: InkWell(
                                    onTap: widget.onRow == null
                                        ? null
                                        : () => widget.onRow!(index),
                                    child: Container(
                                      height: rowHeight,
                                      decoration: BoxDecoration(
                                        border: Border(
                                          bottom: BorderSide(
                                            color: borderColor,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          for (
                                            var c = 0;
                                            c < widget.headers.length;
                                            c++
                                          )
                                            Expanded(
                                              flex: flexes[c],
                                              child: DecoratedBox(
                                                decoration: BoxDecoration(
                                                  border: BorderDirectional(
                                                    end:
                                                        c <
                                                            widget
                                                                    .headers
                                                                    .length -
                                                                1
                                                        ? BorderSide(
                                                            color: borderColor,
                                                          )
                                                        : BorderSide.none,
                                                  ),
                                                ),
                                                child: Tooltip(
                                                  message: display(
                                                    widget.rows[index]
                                                            .elementAtOrNull(
                                                              c,
                                                            ) ??
                                                        '',
                                                    widget.headers[c],
                                                  ),
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 6,
                                                          vertical: 4,
                                                        ),
                                                    child: Align(
                                                      alignment:
                                                          AlignmentDirectional
                                                              .centerStart,
                                                      child: Text(
                                                        display(
                                                          widget.rows[index]
                                                                  .elementAtOrNull(
                                                                    c,
                                                                  ) ??
                                                              '',
                                                          widget.headers[c],
                                                        ),
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: style.body
                                                            .copyWith(
                                                              fontSize: 13,
                                                            ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
