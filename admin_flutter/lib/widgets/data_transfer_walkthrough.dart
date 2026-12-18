import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/data_transfer_guide.dart';
import '../core/workflow_guide.dart';
import '../providers/app_provider.dart';
import 'app_layout.dart';

class DataTransferWalkthrough extends StatefulWidget {
  final bool owner;
  final VoidCallback onOpenImport;
  const DataTransferWalkthrough({
    super.key,
    required this.owner,
    required this.onOpenImport,
  });
  @override
  State<DataTransferWalkthrough> createState() =>
      _DataTransferWalkthroughState();
}

class _DataTransferWalkthroughState extends State<DataTransferWalkthrough>
    with AutomaticKeepAliveClientMixin {
  String selected = 'history';
  final reviewed = <String>{};
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final arabic = context.watch<AppProvider>().isArabic;
    String copy(GuideText value) => value.inLanguage(arabic);
    String t(String ar, String en) => arabic ? ar : en;
    final guide = transferGuides.firstWhere((guide) => guide.id == selected);
    final count = List.generate(
      transferChecks.length,
      (i) => '$selected-$i',
    ).where(reviewed.contains).length;
    return ListView(
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t('معاك ملف إيه؟', 'What file do you have?'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: AppSpace.sm),
                Text(
                  t(
                    'اختار نوع الداتا عشان تعرف تجيبها منين وتستوردها بإيه. الدليل مش بيفتح أو يفحص ملفاتك.',
                    'Choose the data type to see its source and import options. This guide does not open or validate your files.',
                  ),
                ),
                const SizedBox(height: AppSpace.lg),
                DropdownButtonFormField<String>(
                  key: const ValueKey('transfer-type'),
                  initialValue: selected,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: t('نوع الملف', 'File type'),
                  ),
                  items: [
                    for (final item in transferGuides)
                      DropdownMenuItem(
                        value: item.id,
                        child: Text(
                          copy(item.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => selected = value);
                    }
                  },
                ),
                const SizedBox(height: AppSpace.lg),
                Text(
                  copy(guide.title),
                  key: const ValueKey('transfer-title'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: AppSpace.lg),
                _section(
                  context,
                  t('١. هجيب الملف منين؟', '1. Where do I get it?'),
                  copy(guide.source),
                ),
                _section(
                  context,
                  t('٢. أختار إيه في الاستيراد؟', '2. Which import type?'),
                  '${copy(guide.importLabel)}\n\n${copy(guide.effect)}',
                  key: const ValueKey('transfer-effect'),
                ),
                _section(
                  context,
                  t('٣. الحقول اللي محتاجها', '3. Fields you need'),
                  copy(guide.fields),
                ),
                _section(
                  context,
                  t('خلي بالك من الفرق ده', 'Check this distinction'),
                  copy(guide.caution),
                  highlighted: true,
                  key: const ValueKey('transfer-caution'),
                ),
                _section(
                  context,
                  t('الترتيب الصح', 'Import order'),
                  t(
                    'الأصناف والموردين والعملاء الأول، وبعدهم لقطة المخزون والأرصدة الافتتاحية. المبيعات القديمة تبقى أرشيف منفصل.',
                    'Import products, suppliers and customers first, then opening stock and balances. Historical sales remain a separate archive.',
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
                Text(
                  t(
                    '٤. مراجعة بإيدك قبل فتح الاستيراد',
                    '4. Review before opening import',
                  ),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: AppSpace.sm),
                Text(
                  t(
                    'العلامات دي للتذكير بس. الفحص الفعلي بيكون في معاينة الاستيراد قبل التأكيد.',
                    'These checkmarks are reminders only. Actual validation happens in the import preview before confirmation.',
                  ),
                ),
                const SizedBox(height: AppSpace.lg),
                LinearProgressIndicator(
                  value: count / transferChecks.length,
                  semanticsLabel: t(
                    'بنود المراجعة المقروءة',
                    'Review checklist progress',
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
                Text(
                  t(
                    'علّمت $count من ${transferChecks.length} بنود',
                    'Checked $count of ${transferChecks.length} items',
                  ),
                ),
                for (var i = 0; i < transferChecks.length; i++)
                  CheckboxListTile(
                    key: ValueKey('transfer-check-$i'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(copy(transferChecks[i])),
                    value: reviewed.contains('$selected-$i'),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        reviewed.add('$selected-$i');
                      } else {
                        reviewed.remove('$selected-$i');
                      }
                    }),
                  ),
                const SizedBox(height: AppSpace.lg),
                if (!widget.owner)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpace.sm),
                    child: Text(
                      t(
                        'تقدر تقرا الشرح؛ الاستيراد محتاج حساب المالك.',
                        'You can read the guide; importing requires the owner account.',
                      ),
                    ),
                  ),
                OutlinedButton.icon(
                  key: const ValueKey('transfer-open-import'),
                  onPressed: widget.owner ? widget.onOpenImport : null,
                  icon: const Icon(Icons.open_in_new),
                  label: Text(t('افتح شاشة الاستيراد', 'Open import screen')),
                ),
                const SizedBox(height: AppSpace.sm),
                Text(
                  t(
                    'هتفتح «استيراد وأرشيف» بس. اختار الملف ونوع «${copy(guide.importLabel)}» بنفسك هناك وراجع المعاينة.',
                    'Opens Imports / archive only. Select your file and “${copy(guide.importLabel)}” there, then review the preview.',
                  ),
                ),
                TextButton(
                  key: const ValueKey('transfer-reset'),
                  onPressed: count == 0
                      ? null
                      : () => setState(() {
                          reviewed.removeWhere(
                            (key) => key.startsWith('$selected-'),
                          );
                        }),
                  child: Text(
                    t(
                      'مسح علامات المراجعة للنوع ده',
                      'Reset checklist for this type',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _section(
    BuildContext context,
    String title,
    String body, {
    bool highlighted = false,
    Key? key,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: AppSpace.lg),
      padding: const EdgeInsets.all(AppSpace.lg),
      decoration: BoxDecoration(
        color: highlighted ? colors.primaryContainer : colors.surface,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: highlighted ? colors.onPrimaryContainer : colors.onSurface,
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          Text(
            body,
            style: TextStyle(
              color: highlighted ? colors.onPrimaryContainer : colors.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}
