import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain.dart';
import '../../core/repository.dart';
import '../../core/widgets.dart';
import '../job_entry/jobs.dart';

class NotificationBell extends ConsumerWidget {
  const NotificationBell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final operations = ref.watch(operationsProvider);
    final inbox = operations == null ? null : ref.watch(inboxProvider);
    final count = (inbox?.value?['unread'] as num?)?.toInt() ?? 0;
    return IconButton(
      tooltip: count == 0 ? 'Notifications' : 'Notifications · $count unread',
      onPressed: operations == null
          ? null
          : () => showDialog<void>(
              context: context,
              builder: (_) => _Inbox(operations),
            ),
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text(count > 99 ? '99+' : '$count'),
        child: const Icon(Icons.notifications_outlined),
      ),
    );
  }
}

class _Inbox extends ConsumerStatefulWidget {
  const _Inbox(this.operations);
  final StaffOperations operations;

  @override
  ConsumerState<_Inbox> createState() => _InboxState();
}

class _InboxState extends ConsumerState<_Inbox> {
  String category = 'all';
  bool busy = false;

  Future<void> mark({int? id, int? through}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await widget.operations.markRead(id: id, through: through);
      if (mounted) ref.invalidate(inboxProvider);
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = ref.watch(inboxProvider);
    final events = rows(result.value?['events']);
    final selected = events
        .where((event) => category == 'all' || event['category'] == category)
        .toList();
    return AlertDialog(
      title: const Text('Notifications'),
      content: SizedBox(
        width: 550,
        height: 440,
        child: Column(
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final (value, title) in [
                  ('all', 'All'),
                  ('schedule', 'Schedule Updates'),
                  if (events.any((event) => event['category'] == 'job'))
                    ('job', 'Job Updates'),
                ])
                  ChoiceChip(
                    label: Text(title),
                    selected: category == value,
                    onSelected: (_) => setState(() => category = value),
                  ),
              ],
            ),
            const Divider(),
            Expanded(
              child: loadView(
                result,
                (_) => selected.isEmpty
                    ? const Center(
                        child: Text('No notifications in this category.'),
                      )
                    : ListView.separated(
                        itemCount: selected.length,
                        separatorBuilder: (_, _) => const Divider(),
                        itemBuilder: (context, index) {
                          final event = selected[index];
                          final read = event['is_read'] == true;
                          final job = event['category'] == 'job';
                          return EventTile(
                            event: event,
                            unread: !read,
                            onTap: job
                                ? () async {
                                    if (!read) {
                                      await mark(id: event['id'] as int);
                                    }
                                    if (mounted) {
                                      final details = Map<String, dynamic>.of(
                                        event['subject'] as RowData,
                                      );
                                      if (event['action'] == 'deleted') {
                                        details['deleted'] = true;
                                      }
                                      await showJobDetails(
                                        this.context,
                                        details,
                                      );
                                    }
                                  }
                                : null,
                            trailing: read
                                ? null
                                : IconButton(
                                    tooltip: 'Mark as read',
                                    onPressed: busy
                                        ? null
                                        : () => mark(id: event['id'] as int),
                                    icon: const Icon(Icons.done),
                                  ),
                          );
                        },
                      ),
                () => ref.invalidate(inboxProvider),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed:
              busy || (result.value?['unread'] ?? 0) == 0 || events.isEmpty
              ? null
              : () => mark(through: events.first['id'] as int),
          child: const Text('Mark All as Read'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class EventTile extends StatelessWidget {
  const EventTile({
    super.key,
    required this.event,
    this.unread = false,
    this.onTap,
    this.trailing,
  });

  final RowData event;
  final bool unread;
  final VoidCallback? onTap;
  final Widget? trailing;

  String _dates(Object? value) {
    final dates = (value as List).map(dbDateLabel).toList();
    return dates.first == dates.last
        ? dates.first
        : '${dates.first} to ${dates.last}';
  }

  @override
  Widget build(BuildContext context) {
    final subject = event['subject'] as RowData;
    final schedule = event['category'] == 'schedule';
    final role = StaffRole.values.byName(event['actor_role'] as String).label;
    final action = event['action'] as String;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(
        schedule ? Icons.event_outlined : Icons.assignment_outlined,
      ),
      title: Text(
        schedule
            ? '${cellText(subject['machine'])} · DIA ${subject['dia']}'
            : 'Job ${subject['job_number']} $action',
        style: unread ? const TextStyle(fontWeight: FontWeight.bold) : null,
      ),
      subtitle: Text(
        [
          if (schedule) ...[
            'Schedule $action',
            if (subject['previous'] != null)
              'Previous · ${_dates(subject['previous'])}',
            if (subject['current'] != null)
              'Scheduled · ${_dates(subject['current'])}',
            if ((subject['remarks'] as String? ?? '').isNotEmpty)
              subject['remarks'] as String,
          ] else ...[
            '${subject['party']} · ${kg(grams(subject['ordered_kg']))} kg',
            'DIA ${sortedDias(rows(subject['programs']).map((program) => cellText(program['dia']))).join(', ')}',
          ],
          '${event['actor_name']} · $role',
          dbTimeLabel(event['recorded_at']),
        ].join('\n'),
      ),
      onTap: onTap,
      trailing: trailing,
    );
  }
}

class RecentScheduleUpdates extends ConsumerWidget {
  const RecentScheduleUpdates({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(operationsProvider) == null) return const SizedBox.shrink();
    final updates = ref.watch(scheduleUpdatesProvider);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionTitle('Recent Schedule Updates'),
          loadView(
            updates,
            (events) => events.isEmpty
                ? const Text('No schedule updates yet.')
                : Column(
                    children: [
                      for (final event in events) EventTile(event: event),
                    ],
                  ),
            () => ref.invalidate(scheduleUpdatesProvider),
          ),
        ],
      ),
    );
  }
}
