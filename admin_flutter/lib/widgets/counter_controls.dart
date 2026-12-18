import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../providers/app_provider.dart';
import 'app_layout.dart';

class CounterControls extends StatefulWidget {
  const CounterControls({super.key});
  @override
  State<CounterControls> createState() => _CounterControlsState();
}

class _CounterControlsState extends State<CounterControls> {
  String? error;
  bool busy = false;
  Future<void> run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = counterHandoverMessage(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    final ar = context.watch<AppProvider>().isArabic;
    final repo = session.repository;
    if (repo == null && session.handoverCode == null) return const SizedBox();
    return AppFormSection(
      title: ar ? 'أجهزة الكاشير' : 'Counter devices',
      icon: Icons.point_of_sale,
      description: ar
          ? 'أكتر من جهاز يقدر يبيع ويستورد في نفس الوقت، والمخزون بيتخصم صح من كل الأجهزة. أي جهاز تدخل منه بيتفعّل كاشير لوحده لو فيه مكان (٣ أجهزة افتراضياً).'
          : 'Several devices can sell and import at the same time; stock stays correct across all of them. A device you sign in on becomes a counter automatically while a slot is free (3 by default).',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (session.demo)
            Text(
              ar
                  ? 'أنت في تجربة محلية منفصلة. أجهزة الكاشير بتشتغل بعد ربط السحابة والدخول بحساب الصيدلية.'
                  : 'This is an isolated local demo. Counter devices work after cloud setup and pharmacy sign-in.',
            )
          else if (session.handoverCode != null && repo == null)
            Text(
              ar
                  ? 'الكاشير اتقفل على الجهاز ده ومكانه فضي. أي جهاز تاني يقدر يتفعّل كاشير من غير كود.'
                  : 'The counter is closed on this device and its slot is free. Another device can become a counter without a code.',
            )
          else if (repo?.counter == true) ...[
            Text(
              ar
                  ? 'الجهاز ده متفعّل ككاشير حالياً. الزرار ده بيرفع أي حركات معلّقة للسحابة ويفضّي مكان الجهاز ده من الـ ٣ أجهزة المسموح ليها بالبيع في نفس الوقت (مش زرار نسخ احتياطي — حركاتك بتترفع للسحابة تلقائياً طول ما النت واصل).'
                  : 'This device is a counter. Pressing below uploads pending transactions to the cloud and frees its slot (of 3 counters). Not a backup button — cloud sync runs automatically.',
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              icon: const Icon(Icons.logout),
              label: Text(
                ar
                    ? 'مزامنة الحركات وإخلاء مكان الكاشير على الجهاز ده'
                    : 'Synchronize and close the counter here',
              ),
              onPressed: busy || session.switchingCounter
                  ? null
                  : () => run(session.releaseCounter),
            ),
          ] else if (Platform.isWindows) ...[
            Text(
              ar
                  ? 'الجهاز ده للمراجعة بس دلوقتي. اضغط الزرار عشان تبيع وتستلم بضاعة وتستورد منه.'
                  : 'This device is review-only right now. Activate it to sell, receive stock and import.',
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              icon: const Icon(Icons.point_of_sale),
              label: Text(ar ? 'تشغيل الكاشير على الجهاز ده' : 'Make this device a counter'),
              onPressed: busy || session.switchingCounter
                  ? null
                  : () => run(() => session.claimCounter()),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.cleaning_services_outlined),
              label: Text(
                ar
                    ? 'تفضية أماكن الأجهزة المقفولة وتشغيل الكاشير هنا'
                    : 'Free slots of closed devices and make this a counter',
              ),
              onPressed: busy || session.switchingCounter
                  ? null
                  : () => run(session.freeSlotsAndClaimCounter),
            ),
          ] else
            Text(
              ar
                  ? 'الموبايل للمتابعة بس. البيع والاستيراد من أجهزة الكاشير على Windows.'
                  : 'The phone can review shared data. Sales and imports run on the Windows counters.',
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }
}
