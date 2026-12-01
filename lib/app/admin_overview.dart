import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain.dart';
import '../core/repository.dart';
import '../core/theme.dart';
import '../core/widgets.dart';

final _todayProduction = FutureProvider.autoDispose.family<RowData, DateTime>((
  ref,
  date,
) {
  ref.watch(
    revisionsProvider(Dataset.production).select((update) => update.value),
  );
  return ref.watch(repositoryProvider).report(start: date, end: date);
});

class AdminOverview extends ConsumerWidget {
  const AdminOverview({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(operationsProvider) == null) return const SizedBox.shrink();
    return IndiaClock(
      builder: (context, _) => Consumer(
        builder: (context, ref, _) {
          final date = indiaToday();
          final result = ref.watch(_todayProduction(date));
          final jobs = ref.watch(jobsProvider);
          return Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionTitle('Production Overview'),
                const SizedBox(height: 8),
                loadView(jobs, (list) {
                  final active = list
                      .where((job) => job['archived_at'] == null)
                      .toList();
                  final complete = active
                      .where((job) => job['completed'] == true)
                      .length;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ToneBadge(
                        'Pending jobs · ${active.length - complete}',
                        pendingAmber,
                      ),
                      ToneBadge('Completed jobs · $complete', runningGreen),
                    ],
                  );
                }, () => ref.invalidate(jobsProvider)),
                const SizedBox(height: 8),
                loadView(result, (payload) {
                  final groups = <(String, String, String), int>{};
                  var day = 0;
                  var night = 0;
                  for (final row in rows(payload['days'])) {
                    final morning = grams(row['morning_kg']);
                    final evening = grams(row['night_kg']);
                    day += morning;
                    night += evening;
                    final key = (
                      cellText(row['job_number']),
                      cellText(row['party']),
                      cellText(row['dia']),
                    );
                    groups.update(
                      key,
                      (total) => total + morning + evening,
                      ifAbsent: () => morning + evening,
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ToneBadge('Today · ${kg(day + night)} kg', millBlue),
                          ToneBadge('Day Shift · ${kg(day)} kg', millBlue),
                          ToneBadge('Night Shift · ${kg(night)} kg', millBlue),
                        ],
                      ),
                      if (groups.isNotEmpty)
                        ExpansionTile(
                          title: const Text('Production by job and DIA'),
                          children: [
                            for (final MapEntry(key: (job, party, dia), :value)
                                in groups.entries)
                              ListTile(
                                title: Text('Job $job · DIA $dia'),
                                subtitle: Text(party),
                                trailing: Text('${kg(value)} kg'),
                              ),
                          ],
                        ),
                    ],
                  );
                }, () => ref.invalidate(_todayProduction(date))),
              ],
            ),
          );
        },
      ),
    );
  }
}
