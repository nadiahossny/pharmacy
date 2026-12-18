import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../core/workflow_guide.dart';
import '../providers/app_provider.dart';
import '../widgets/app_layout.dart';
import '../widgets/data_transfer_walkthrough.dart';

class WorkflowGuideScreen extends StatefulWidget {
  const WorkflowGuideScreen({super.key});
  @override
  State<WorkflowGuideScreen> createState() => _WorkflowGuideScreenState();
}

class _WorkflowGuideScreenState extends State<WorkflowGuideScreen>
    with SingleTickerProviderStateMixin {
  String taskId = guideTasks.first.id;
  int step = 0;
  String query = '';
  final read = <String>{};
  final scroll = ScrollController();
  late final TabController modes;
  @override
  void initState() {
    super.initState();
    modes = TabController(length: 3, vsync: this)..addListener(modeChanged);
  }

  void modeChanged() => setState(() {});
  String text(GuideText copy) =>
      copy.inLanguage(context.read<AppProvider>().isArabic);
  String t(String ar, String en) => text(GuideText(ar, en));
  @override
  void dispose() {
    scroll.dispose();
    modes.removeListener(modeChanged);
    modes.dispose();
    super.dispose();
  }

  void goToStep(int index) {
    setState(() => step = index);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppProvider>();
    final task = guideTasks.firstWhere((task) => task.id == taskId);
    final current = task.steps[step];
    final button = allGuideButtons.firstWhere(
      (button) => button.id == current.buttonId,
    );
    final readCount = List.generate(
      task.steps.length,
      (i) => '$taskId-$i',
    ).where(read.contains).length;
    final filtered = allGuideButtons
        .where(
          (button) =>
              [
                button.label,
                button.location,
                button.action,
                button.difference,
              ].any(
                (copy) => '${copy.ar} ${copy.en}'.toLowerCase().contains(
                  query.trim().toLowerCase(),
                ),
              ),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: MediaQuery.textScalerOf(context).scale(20) > 30
            ? 96
            : 64,
        title: Text(
          t('دليل الشغل اليومي', 'Daily workflow guide'),
          maxLines: 2,
        ),
        bottom: TabBar(
          controller: modes,
          tabs: [
            Tab(
              height: MediaQuery.textScalerOf(context).scale(14) > 21 ? 88 : 56,
              child: Text(
                t('خطوات المهمة', 'Task steps'),
                textAlign: TextAlign.center,
              ),
            ),
            Tab(
              height: MediaQuery.textScalerOf(context).scale(14) > 21 ? 88 : 56,
              child: Text(
                t('شرح الأزرار', 'Button guide'),
                textAlign: TextAlign.center,
              ),
            ),
            Tab(
              height: MediaQuery.textScalerOf(context).scale(14) > 21 ? 88 : 56,
              child: Text(t('الداتا', 'Data'), textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
      body: TabBarView(
        controller: modes,
        children: [
          Scrollbar(
            controller: scroll,
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.all(AppSpace.lg),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          t(
                            'اختار المهمة، وشوف تعمل إيه ونتيجة كل زر.',
                            'Choose a task to see what to do and what each button changes.',
                          ),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: AppSpace.sm),
                        Text(
                          t(
                            'دي خطوات شرح. علامة «فهمت» بتتابع قرايتك بس؛ مش بتسجّل شغل في الصيدلية.',
                            'This is a walkthrough. Marking a step as understood tracks reading only; it does not record pharmacy work.',
                          ),
                        ),
                        const SizedBox(height: AppSpace.xl),
                        DropdownButtonFormField<String>(
                          key: const ValueKey('guide-task'),
                          initialValue: taskId,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: t(
                              'عايز تعمل إيه؟',
                              'What do you want to do?',
                            ),
                          ),
                          items: [
                            for (final task in guideTasks)
                              DropdownMenuItem(
                                value: task.id,
                                child: Text(
                                  text(task.title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(() {
                                taskId = value;
                                step = 0;
                              });
                            }
                          },
                        ),
                        const SizedBox(height: AppSpace.lg),
                        Text(
                          text(task.title),
                          key: const ValueKey('guide-task-title'),
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: AppSpace.md),
                        Text(
                          t(
                            'خطوة ${step + 1} من ${task.steps.length} • فهمت $readCount',
                            'Step ${step + 1} of ${task.steps.length} • $readCount understood',
                          ),
                        ),
                        const SizedBox(height: AppSpace.sm),
                        LinearProgressIndicator(
                          value: readCount / task.steps.length,
                          semanticsLabel: t('خطوات فهمتها', 'Steps understood'),
                        ),
                        const SizedBox(height: AppSpace.lg),
                        Wrap(
                          spacing: AppSpace.sm,
                          runSpacing: AppSpace.sm,
                          children: [
                            for (var i = 0; i < task.steps.length; i++)
                              ChoiceChip(
                                label: Text('${i + 1}'),
                                selected: i == step,
                                tooltip: text(
                                  allGuideButtons
                                      .firstWhere(
                                        (b) => b.id == task.steps[i].buttonId,
                                      )
                                      .label,
                                ),
                                onSelected: (_) => goToStep(i),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpace.lg),
                        _surface(
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                text(current.instruction),
                                key: const ValueKey('guide-instruction'),
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: AppSpace.xl),
                              _buttonDetails(button),
                            ],
                          ),
                        ),
                        const SizedBox(height: AppSpace.md),
                        CheckboxListTile(
                          key: const ValueKey('guide-understood'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            t('فهمت الخطوة دي', 'I understand this step'),
                          ),
                          value: read.contains('$taskId-$step'),
                          onChanged: (value) => setState(() {
                            if (value == true) {
                              read.add('$taskId-$step');
                            } else {
                              read.remove('$taskId-$step');
                            }
                          }),
                        ),
                        if (readCount == task.steps.length)
                          Padding(
                            padding: const EdgeInsets.only(bottom: AppSpace.lg),
                            child: Text(
                              t(
                                'خلصت شرح المهمة. تنفيذها بيكون من شاشات الشغل.',
                                'You finished reading this task. Carry it out on the working screens.',
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          ListView(
            padding: const EdgeInsets.all(AppSpace.lg),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 960),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        t(
                          'نفس شكل الزر مش معناه نفس النتيجة. افتح اسم أي زر وشوف بيعمل إيه.',
                          'Similar-looking buttons can have different effects. Expand a button to see what it changes.',
                        ),
                      ),
                      const SizedBox(height: AppSpace.lg),
                      TextField(
                        key: const ValueKey('guide-search'),
                        onChanged: (value) => setState(() => query = value),
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.search),
                          labelText: t(
                            'دوّر على زر أو مهمة',
                            'Search buttons or tasks',
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpace.lg),
                      if (filtered.isEmpty)
                        Text(
                          t(
                            'مفيش زر بالبحث ده. جرّب كلمة تانية.',
                            'No matching buttons. Try another word.',
                          ),
                        ),
                      for (final button in filtered)
                        Card(
                          clipBehavior: Clip.antiAlias,
                          child: ExpansionTile(
                            key: ValueKey('help-${button.id}'),
                            title: Text(text(button.label)),
                            subtitle: Text(text(button.location)),
                            childrenPadding: const EdgeInsets.all(AppSpace.lg),
                            children: [_buttonDetails(button)],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          DataTransferWalkthrough(
            owner: context.watch<SessionController>().repository?.owner == true,
            onOpenImport: () => Navigator.of(
              context,
            ).pop(const GuideDestination(1, WorkbenchSection.imports)),
          ),
        ],
      ),
      bottomNavigationBar: modes.index == 0
          ? SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.all(AppSpace.lg),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  border: Border(
                    top: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                ),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              key: const ValueKey('guide-previous'),
                              onPressed: step == 0
                                  ? null
                                  : () => goToStep(step - 1),
                              child: Text(
                                t('السابق', 'Previous'),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpace.md),
                          Expanded(
                            child: FilledButton(
                              key: const ValueKey('guide-next'),
                              onPressed: step == task.steps.length - 1
                                  ? null
                                  : () => goToStep(step + 1),
                              child: Text(
                                t('التالي', 'Next'),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            )
          : null,
    );
  }

  Widget _surface(Widget child) => Container(
    padding: const EdgeInsets.all(AppSpace.lg),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      borderRadius: BorderRadius.circular(12),
    ),
    child: child,
  );

  Widget _buttonDetails(GuideButton button) {
    final repo = context.watch<SessionController>().repository;
    final allowed =
        (!button.ownerOnly || repo?.owner == true) &&
        (!button.counterOnly || repo?.counter == true);
    final colors = Theme.of(context).colorScheme;
    final effect = switch (button.effect) {
      GuideEffect.open => t('بيفتح شاشة / مراجعة', 'Opens a screen / review'),
      GuideEffect.draft => t('تجهيز أو حفظ مؤقت', 'Preparation or draft'),
      GuideEffect.record => t('بيسجّل تغيير', 'Records a change'),
      GuideEffect.sync => t('بيزامن البيانات', 'Synchronizes data'),
      GuideEffect.file => t('بيطلع ملف أو طباعة', 'Creates a file or printout'),
      GuideEffect.restore => t('بيرجّع بيانات', 'Restores data'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            Chip(label: Text(effect)),
            if (button.ownerOnly)
              Chip(label: Text(t('المالك بس', 'Owner only'))),
            if (button.counterOnly)
              Chip(label: Text(t('من جهاز الكاشير', 'Counter device'))),
          ],
        ),
        const SizedBox(height: AppSpace.lg),
        _explain(
          t('اسم الزر في التطبيق', 'Button label in the app'),
          text(button.label),
        ),
        _explain(t('هتلاقيه فين؟', 'Where is it?'), text(button.location)),
        _explain(t('بيعمل إيه؟', 'What does it do?'), text(button.action)),
        _explain(t('إيه اللي بيتغيّر؟', 'What changes?'), text(button.result)),
        Container(
          padding: const EdgeInsets.all(AppSpace.lg),
          decoration: BoxDecoration(
            color: colors.primaryContainer,
            borderRadius: BorderRadius.circular(8),
          ),
          child: DefaultTextStyle(
            style: TextStyle(
              fontFamily: 'Cairo',
              color: colors.onPrimaryContainer,
              fontSize: 14,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t('الفرق المهم', 'The key difference'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: AppSpace.sm),
                Text(text(button.difference)),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        if (!allowed)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Text(
              t(
                'تقدر تقرا الشرح؛ فتح الخطوة دي محتاج ${button.ownerOnly ? 'حساب المالك' : ''}${button.ownerOnly && button.counterOnly ? ' و' : ''}${button.counterOnly ? 'جهاز الكاشير' : ''}.',
                'You can read this explanation. Opening this step requires ${button.ownerOnly ? 'the owner account' : ''}${button.ownerOnly && button.counterOnly ? ' and ' : ''}${button.counterOnly ? 'the counter device' : ''}.',
              ),
            ),
          ),
        OutlinedButton.icon(
          key: ValueKey('open-${button.id}'),
          onPressed: allowed
              ? () => Navigator.of(context).pop(button.destination)
              : null,
          icon: const Icon(Icons.open_in_new),
          label: Text(t('افتح الشاشة بس', 'Open screen only')),
        ),
        const SizedBox(height: AppSpace.sm),
        Text(
          t(
            'هتفتح المكان المناسب. لازم تنفّذ وتراجع الحركة بنفسك هناك.',
            'Opens the relevant location. Review and perform the operation yourself there.',
          ),
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
        ),
      ],
    );
  }

  Widget _explain(String title, String body) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpace.lg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: AppSpace.xs),
        Text(body),
      ],
    ),
  );
}
