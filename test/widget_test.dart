import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ukm/app/dashboard.dart';
import 'package:ukm/app/startup.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/auth.dart';
import 'package:ukm/core/repository.dart';
import 'package:ukm/core/theme.dart';
import 'package:ukm/core/widgets.dart';
import 'package:ukm/features/authentication/authentication.dart';
import 'package:ukm/features/job_entry/jobs.dart';
import 'package:ukm/features/notifications/notifications.dart';
import 'package:ukm/features/production_entry/production.dart';
import 'package:ukm/features/reports/reports.dart';
import 'package:ukm/features/reports/report_model.dart';

class _ProductionFixture implements MillData {
  final entries = <Shift, Map<String, Object?>>{};
  final registryChanges = StreamController<int>.broadcast();
  final productionChanges = StreamController<int>.broadcast();
  final notificationChanges = StreamController<int>.broadcast();
  int revision = 0;
  final dias = ['24', '26', '30A', '30A'];
  List<RowData> savedPrograms = [];
  final reportCalls = <(DateTime?, DateTime?, Shift?, String?, String?)>[];
  final productionReportCalls =
      <(DateTime?, DateTime?, Shift?, String?, String?, String?)>[];
  final extraReportJobs = <RowData>[];
  final reportDatesByJob = <String, Set<DateTime>>{};
  final testJob = <String, dynamic>{
    'id': 'test',
    'job_number': 'QA-024',
    'party': 'Fixture party',
    'party_id': 'party-1',
  };
  final programDias = <({String jobId, String dia})>[
    (jobId: 'test', dia: '30A'),
  ];
  final productionDias = <String, List<String>>{
    'test': ['24', '26', '30A', '30A'],
  };
  final sheetCalls = <(String, DateTime, Shift)>[];
  int productionWrites = 0;
  bool failProduction = false;
  bool reportHasData = false;
  int historyDays = 1;

  @override
  Stream<int> updates(Dataset dataset) => switch (dataset) {
    Dataset.machines => registryChanges.stream,
    Dataset.jobs || Dataset.production => productionChanges.stream,
    Dataset.notifications => notificationChanges.stream,
    _ => const Stream.empty(),
  };

  @override
  Future<void> close() async {
    await Future.wait([
      registryChanges.close(),
      productionChanges.close(),
      notificationChanges.close(),
    ]);
  }

  @override
  Future<List<RowData>> registeredMachines() async => [
    for (final dia in dias) {'dia': dia},
  ];

  @override
  Future<List<RowData>> jobs() async => [
    {...testJob},
    ...extraReportJobs,
  ];

  @override
  Future<List<RowData>> programs(String jobId) async => [];

  @override
  Future<List<RowData>> productionChoices() async => [
    for (final job in await jobs())
      if (job['archived_at'] == null && productionDias.containsKey(job['id']))
        {
          ...job,
          'party': {'name': job['party']},
          'programs': [
            for (final dia in productionDias[job['id']]!) {'dia': dia},
          ],
        },
  ];

  @override
  Future<List<RowData>> names(String table) async => [
    if (table == 'parties') ...[
      {'id': 'party-2', 'name': 'Zeta Mills'},
      {'id': 'party-1', 'name': 'Fixture party'},
    ],
  ];

  @override
  Future<RowData> reportOptions({String? partyId, DateTime? date}) async {
    final matches = (await jobs())
        .where(
          (job) =>
              (partyId == null || job['party_id'] == partyId) &&
              (date == null ||
                  (reportDatesByJob[job['id']]?.contains(date) ?? true)),
        )
        .toList();
    final ids = matches.map((job) => job['id']).toSet();
    return {
      'jobs': matches,
      'job_dias': [
        for (final link in programDias)
          if (ids.contains(link.jobId)) {'job_id': link.jobId, 'dia': link.dia},
      ],
    };
  }

  @override
  Future<RowData> report({
    DateTime? start,
    DateTime? end,
    Shift? shift,
    String? jobId,
    String? dia,
  }) async {
    reportCalls.add((start, end, shift, jobId, dia));
    return _reportPayload(start, jobId: jobId);
  }

  @override
  Future<RowData> productionReport({
    DateTime? start,
    DateTime? end,
    Shift? shift,
    String? partyId,
    String? jobId,
    String? dia,
  }) async {
    productionReportCalls.add((start, end, shift, partyId, jobId, dia));
    final selected = (await jobs()).where(
      (job) =>
          (partyId == null || job['party_id'] == partyId) &&
          (jobId == null || job['id'] == jobId) &&
          (start == null ||
              start != end ||
              (reportDatesByJob[job['id']]?.contains(start) ?? true)),
    );
    final payloads = [
      for (final job in selected)
        _reportPayload(start, jobId: job['id'] as String, shift: shift),
    ];
    final days = [
      for (final payload in payloads)
        for (final day in rows(payload['days']))
          if (dia == null || day['dia'] == dia) day,
    ];
    return {
      for (final section in ['jobs', 'programs'])
        section: [
          for (final payload in payloads)
            for (final row in rows(payload[section]))
              if (section == 'jobs' || dia == null || row['dia'] == dia) row,
        ],
      'entries': [
        for (final day in days)
          for (final entryShift in Shift.values)
            if (shift == null || shift == entryShift)
              {
                'program_id': day['program_id'],
                'production_date': day['production_date'],
                'shift': entryShift.name,
                'quantity_kg':
                    day[entryShift == Shift.morning
                        ? 'morning_kg'
                        : 'night_kg'],
                'cumulative_kg':
                    grams(day['cumulative_kg']) / 1000 -
                    (shift == null && entryShift == Shift.morning ? 20 : 0),
                'balance_kg':
                    100 -
                    grams(day['cumulative_kg']) / 1000 +
                    (shift == null && entryShift == Shift.morning ? 20 : 0),
              },
      ],
    };
  }

  RowData _reportPayload(DateTime? start, {String? jobId, Shift? shift}) {
    if (!reportHasData) return {'entries': [], 'programs': [], 'days': []};
    final id = jobId ?? 'test';
    final job = extraReportJobs.where((job) => job['id'] == id).firstOrNull;
    final dias = programDias
        .where((link) => link.jobId == id)
        .map((link) => link.dia);
    if (dias.isEmpty) return {};
    final days = start == null ? historyDays : 1;
    final today = indiaToday();
    final latest = start ?? today;
    final first = DateTime(latest.year, latest.month, latest.day - days + 1);
    final daysBeforeToday = DateTime.utc(
      today.year,
      today.month,
      today.day,
    ).difference(DateTime.utc(latest.year, latest.month, latest.day)).inDays;
    final openingDays = (historyDays - daysBeforeToday - days).clamp(
      0,
      historyDays - 1,
    );
    final dailyAmount = shift == Shift.morning ? 5 : 25;
    final program = {
      'id': 'program-$id',
      'job_id': id,
      'job_number': job?['job_number'] ?? 'QA-024',
      'party': job?['party'] ?? 'Fixture party',
      'yarn': 'Test cotton',
      'dia': dias.first,
      'position': 1,
      'loop_length': 2.65,
      'specification': 'Export fixture design',
      'ordered_kg': 100,
      'period_kg': 20,
      'produced_kg': dailyAmount * (openingDays + days),
      'balance_kg': 100 - dailyAmount * (openingDays + days),
      'completed': (job ?? testJob)['completed'] == true,
      'job_date': isoDate(indiaToday()),
    };
    final daily = {
      ...program,
      'program_id': 'program-$id',
      'program_position': 1,
      'production_date': isoDate(latest),
      'morning_kg': 5,
      'night_kg': 20,
      'daily_kg': 20,
      'cumulative_kg': shift == Shift.morning ? 5 : 25,
    };
    return {
      'entries': [
        {
          ...daily,
          'id': 'entry',
          'updated_at': '2026-11-26T01:00:00Z',
          'shift': 'night',
          'quantity_kg': 20,
        },
      ],
      'programs': [
        program,
        for (final dia in dias.skip(1))
          {...program, 'id': 'program-$id-$dia', 'dia': dia},
      ],
      'days': [
        for (var i = 0; i < days; i++)
          {
            ...daily,
            'production_date': isoDate(
              DateTime(first.year, first.month, first.day + i),
            ),
            'cumulative_kg': dailyAmount * (openingDays + i + 1),
          },
      ],
      'jobs': [
        {...program, 'id': id},
      ],
    };
  }

  @override
  Future<RowData> productionSheet(
    String jobId,
    DateTime date,
    Shift shift,
  ) async {
    sheetCalls.add((jobId, date, shift));
    return {
      'job': (await jobs()).firstWhere((job) => job['id'] == jobId),
      'programs': [
        for (final dia in [24, '26', '30A'])
          {
            'id': '$dia',
            'dia': dia,
            'position': 1,
            'ordered_kg': 100,
            'previous_kg': 10,
            'specification': 'Herringbone $dia',
            'loop_length': 2.5,
            'shift_kg': entries[shift]?['$dia'],
            'shift_version': entries[shift]?.containsKey('$dia') == true
                ? '2026-11-26T01:00:00Z'
                : null,
          },
        {
          'id': '30A-extra',
          'dia': '30A',
          'position': 2,
          'ordered_kg': 90,
          'previous_kg': 15,
          'specification': 'Alternate design',
          'loop_length': 2.85,
          'shift_kg': entries[shift]?['30A-extra'],
          'shift_version': entries[shift]?.containsKey('30A-extra') == true
              ? '2026-11-26T01:00:00Z'
              : null,
        },
      ],
    };
  }

  @override
  Future<RowData> saveProduction(
    String jobId,
    DateTime date,
    Shift shift,
    List<RowData> lines,
  ) async {
    if (failProduction) {
      throw const MillError('Could not save this production entry.');
    }
    productionWrites++;
    entries.putIfAbsent(shift, () => {}).addAll({
      for (final line in lines)
        line['program_id'] as String: line['quantity_kg'],
    });
    productionChanges.add(++revision);
    return productionSheet(jobId, date, shift);
  }

  @override
  Future<void> saveJob({
    RowData? existing,
    required DateTime date,
    required String number,
    required String party,
    required String yarn,
    required List<RowData> programs,
  }) async {
    savedPrograms = programs;
    productionChanges.add(++revision);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StaffFixture extends _ProductionFixture implements StaffOperations {
  bool read = false;
  final deleted = <String>[];
  final removed = <String>[];

  @override
  Future<RowData> inbox() async => {
    'unread': read ? 0 : 1,
    'events': [
      {
        'id': 12,
        'category': 'job',
        'action': 'created',
        'actor_role': 'manager',
        'actor_name': 'Fixture Manager',
        'recorded_at': '2026-11-26T01:00:00Z',
        'is_read': read,
        'subject': {
          'id': 'test',
          'job_number': 'QA-024',
          'party': 'Fixture party',
          'party_id': 'party-1',
          'yarn': 'Cotton',
          'ordered_kg': 100,
          'job_date': '2026-11-25',
          'created_at': '2026-11-25T01:00:00Z',
          'programs': <RowData>[],
        },
      },
    ],
  };

  @override
  Future<void> markRead({int? id, int? through}) async {
    if ((id ?? through) == 12) {
      read = true;
      notificationChanges.add(++revision);
    }
  }

  @override
  Future<void> deleteProduction(RowData entry) async {
    deleted.add(entry['id'] as String);
    reportHasData = false;
    productionChanges.add(++revision);
  }

  @override
  Future<bool> removeJob(RowData job) async {
    removed.add(job['id'] as String);
    productionChanges.add(++revision);
    return true;
  }
}

class _CompletionFixture extends _StaffFixture {
  String? reason;
  String? correction;
  int completions = 0;

  RowData get program {
    final shift = entries[Shift.morning]?['program-24'];
    final produced = 1400000 + grams(shift);
    final tolerance = ProgramProduction(1600000, produced);
    return {
      'id': 'program-24',
      'dia': '24',
      'position': 1,
      'ordered_kg': 1600,
      'specification': 'Single Jersey',
      'loop_length': 2.65,
      'produced_kg': kg(produced),
      'previous_kg': 1400,
      'shift_kg': shift,
      'shift_version': shift == null ? null : 'version-1',
      'completed': reason != null,
      'ready': reason == null && tolerance.eligible,
      'loss_kg': reason == null ? 0 : kg(tolerance.shortage),
      'pending_kg': reason == null ? kg(tolerance.shortage) : 0,
      'completion_reason': reason,
      'completion_version': reason == null ? null : '2026-11-25T10:00:00Z',
      'completed_at': reason == null ? null : '2026-11-25T10:00:00Z',
      'completed_by': 'Fixture Manager',
    };
  }

  @override
  Future<List<RowData>> jobs() async => [
    {...testJob, ...program, 'id': 'test', 'job_date': '2026-11-25'},
  ];

  @override
  Future<List<RowData>> programs(String jobId) async => [program];

  @override
  Future<List<RowData>> productionChoices() async => [
    if (reason == null)
      {
        ...testJob,
        'party': {'name': 'Fixture party'},
        'programs': [
          {'dia': '24'},
        ],
      },
  ];

  @override
  Future<RowData> productionSheet(
    String jobId,
    DateTime date,
    Shift shift,
  ) async => {
    'job': (await jobs()).single,
    'programs': [program],
  };

  @override
  Future<void> completeProgram(RowData program, String reason) async {
    completions++;
    this.reason = reason;
    productionChanges.add(++revision);
  }

  @override
  Future<void> reopenProgram(RowData program, String reason) async {
    correction = reason;
    this.reason = null;
    productionChanges.add(++revision);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'Profile changes and persists appearance from the top-right entry point',
    (tester) async {
      final backend = _StartupBackend();
      backend.auth.currentStaff = const Staff('Fixture', StaffRole.manager);
      await tester.pumpWidget(MillApp(openBackend: () async => backend));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Profile'));
      await tester.pumpAndSettle();
      expect(find.text('Forgot current password'), findsOneWidget);
      await tester.ensureVisible(find.text('Dark Mode'));
      await tester.tap(find.text('Dark Mode'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.dark,
      );
      expect(
        (await SharedPreferences.getInstance()).getString('ukm_theme'),
        'dark',
      );
    },
  );

  testWidgets(
    'staff notification opens a read-only job and clears the unread badge',
    (tester) async {
      final store = _StaffFixture();
      addTearDown(store.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [millDataProvider.overrideWithValue(store)],
          child: MaterialApp(
            home: Scaffold(appBar: AppBar(actions: const [NotificationBell()])),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Notifications · 1 unread'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Created by Fixture Manager'), findsOneWidget);
      expect(
        find.textContaining(dbTimeLabel('2026-11-25T01:00:00Z')),
        findsOneWidget,
      );
      await tester.tap(find.text('Job QA-024 created'));
      await tester.pumpAndSettle();
      expect(find.text('Job QA-024'), findsOneWidget);
      expect(find.byTooltip('Edit job QA-024'), findsNothing);
      expect(store.read, isTrue);
      await tester.tap(find.text('Close').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Notifications'), findsOneWidget);
    },
  );

  testWidgets(
    'production history confirms edits and deletes the selected entry',
    (tester) async {
      final store = _StaffFixture()..reportHasData = true;
      addTearDown(store.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [millDataProvider.overrideWithValue(store)],
          child: const MaterialApp(home: Scaffold(body: ProductionScreen())),
        ),
      );
      await tester.tap(find.text('Entry history'));
      await tester.pumpAndSettle();
      final from = DateTime(
        indiaToday().year,
        indiaToday().month,
        indiaToday().day - 6,
      );
      await tester.tap(find.text(prettyDate(from)));
      await tester.pumpAndSettle();
      final actions = find.byTooltip('Production entry actions');
      await tester.ensureVisible(actions);
      await tester.tap(actions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit quantity'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '19.125');
      await tester.tap(find.text('Save quantity'));
      await tester.pumpAndSettle();
      expect(store.entries[Shift.night], {'program-test': '19.125'});
      await tester.ensureVisible(actions);
      await tester.tap(actions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete entry'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Job QA-024 · DIA 30A'), findsOneWidget);
      await tester.tap(find.text('Delete entry'));
      await tester.pumpAndSettle();
      expect(store.deleted, ['entry']);
      expect(
        find.text('No production entries in this period.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Admin jobs are read-only and Manager removal requires confirmation',
    (tester) async {
      final store = _StaffFixture();
      addTearDown(store.close);
      Future<void> show({required bool readOnly}) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [millDataProvider.overrideWithValue(store)],
            child: MaterialApp(
              home: Scaffold(body: JobsScreen(readOnly: readOnly)),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(readOnly: true);
      expect(find.text('Job Monitoring'), findsOneWidget);
      expect(find.byTooltip('Edit job QA-024'), findsNothing);
      expect(find.byTooltip('Delete job QA-024'), findsNothing);
      await show(readOnly: false);
      await tester.tap(find.byTooltip('Delete job QA-024'));
      await tester.pumpAndSettle();
      expect(store.removed, isEmpty);
      await tester.tap(find.text('Delete or archive'));
      await tester.pumpAndSettle();
      expect(store.removed, ['test']);
    },
  );
  testWidgets('first launch retries the backend and opens staff sign-in', (
    tester,
  ) async {
    var attempts = 0;
    final backend = _StartupBackend();
    await tester.pumpWidget(
      MillApp(
        openBackend: () async {
          if (++attempts == 1) throw const MillError('Connection failed.');
          return backend;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Connection failed.'), findsOneWidget);
    await tester.tap(find.text('Retry connection'));
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('Create administrator'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final role in const [StaffRole.admin, StaffRole.manager]) {
    testWidgets(
      'restores ${role.label} session and returns to sign-in on logout',
      (tester) async {
        final backend = _StartupBackend();
        backend.auth.currentStaff = Staff('Fixture', role);
        await tester.pumpWidget(MillApp(openBackend: () async => backend));
        await tester.pumpAndSettle();
        expect(
          tester.widget<Dashboard>(find.byType(Dashboard)).staff.role,
          role,
        );
        await backend.auth.signOut();
        await tester.pumpAndSettle();
        expect(find.byType(LoginScreen), findsOneWidget);
      },
    );
  }

  testWidgets('recovery session opens password reset and returns to sign-in', (
    tester,
  ) async {
    final backend = _StartupBackend();
    backend.auth.isPasswordRecovery = true;
    await tester.pumpWidget(MillApp(openBackend: () async => backend));
    await tester.pumpAndSettle();
    expect(find.byType(PasswordRecoveryScreen), findsOneWidget);
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.first, 'new-test-password');
    await tester.enterText(fields.last, 'new-test-password');
    final reset = find.widgetWithText(FilledButton, 'Reset Password');
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
  });

  testWidgets('login shows the three roles and password visibility', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LoginScreen(auth: _StartupAuth()),
        theme: millTheme(Brightness.light),
      ),
    );
    expect(find.text('Manager Login'), findsOneWidget);
    expect(find.text('Admin Login'), findsOneWidget);
    expect(find.text('Operator Login'), findsOneWidget);
    final password = find.byType(TextFormField).last;
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: password, matching: find.byType(EditableText)),
          )
          .obscureText,
      isTrue,
    );
    await tester.ensureVisible(find.byTooltip('Show password'));
    await tester.tap(find.byTooltip('Show password'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: password, matching: find.byType(EditableText)),
          )
          .obscureText,
      isFalse,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('sign-in-action')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('wrong password stays on login and recovery requests a link', (
    tester,
  ) async {
    final auth = _StartupAuth();
    await tester.pumpWidget(MaterialApp(home: LoginScreen(auth: auth)));
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.first, 'fixture@example.invalid');
    await tester.enterText(fields.last, 'wrong password');
    final signIn = find.byKey(const ValueKey('sign-in-action'));
    await tester.ensureVisible(signIn);
    await tester.tap(signIn);
    await tester.pumpAndSettle();
    expect(
      find.text('The email address or password is incorrect.'),
      findsOneWidget,
    );
    final forgot = find.text('Forgot password?');
    await tester.ensureVisible(forgot);
    await tester.tap(forgot);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send recovery link'));
    await tester.pumpAndSettle();
    expect(auth.recoveryEmail, 'fixture@example.invalid');
    expect(find.textContaining('one-time code'), findsOneWidget);
  });

  testWidgets(
    'operator login validates its issued mobile and has no email recovery',
    (tester) async {
      final auth = _StartupAuth();
      await tester.pumpWidget(MaterialApp(home: LoginScreen(auth: auth)));
      await tester.tap(find.text('Operator Login'));
      await tester.pumpAndSettle();
      expect(find.text('Mobile Number'), findsOneWidget);
      expect(find.text('Email address'), findsNothing);
      expect(find.text('Forgot password?'), findsNothing);
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.first, '12');
      await tester.enterText(fields.last, 'operator-password');
      final action = find.byKey(const ValueKey('sign-in-action'));
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(auth.lastLogin, isNull);
      expect(
        find.text('Enter your 10–15 digit mobile number.'),
        findsOneWidget,
      );
      await tester.enterText(fields.first, '9876543210');
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(auth.lastLogin, '9876543210');
      expect(auth.lastRole, StaffRole.operator);
    },
  );

  for (final role in const [StaffRole.admin, StaffRole.manager]) {
    for (final size in [const Size(390, 844), const Size(1300, 900)]) {
      testWidgets(
        '${role.label} dashboard at ${size.width}px shows authorized modules',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: millTheme(Brightness.light),
                home: Dashboard(
                  staff: Staff('Test operator', role),
                  logout: () async {},
                  theme: ThemeMode.light,
                  onTheme: (_) {},
                ),
              ),
            ),
          );
          expect(find.text('Machine Operations'), findsOneWidget);
          expect(find.text('Production Overview'), findsNothing);
          for (final module in Module.values) {
            if (module == Module.profile) continue;
            expect(
              find.text(module.titleFor(role)),
              module.availableTo(role) ? findsWidgets : findsNothing,
            );
          }
          expect(find.byTooltip('Profile'), findsOneWidget);
          expect(find.byTooltip('Notifications'), findsOneWidget);
          expect(find.byTooltip('Appearance'), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets('production DIA choices sort naturally and filter jobs', (
    tester,
  ) async {
    final store = _ProductionFixture();
    addTearDown(store.close);
    store.productionDias.addAll({
      'another': ['RIB 30', '2A', 'RIB 24A', '2', 'RIB 24', 'RIB 2'],
      'archived': ['99'],
    });
    store.extraReportJobs.addAll([
      {'id': 'another', 'job_number': 'QA-OTHER', 'party': 'Other party'},
      {'id': 'archived', 'job_number': 'QA-OLD', 'archived_at': '2026-11-26'},
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [millDataProvider.overrideWithValue(store)],
        child: const MaterialApp(home: Scaffold(body: ProductionScreen())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Select job number'), findsNothing);
    expect(find.byType(DropdownButton<String>), findsNothing);
    await tester.tap(find.text('Production date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButton<String>), findsNothing);
    await tester.tap(find.text('Day'));
    await tester.pumpAndSettle();
    final dropdown = find.byType(DropdownButton<String>);
    expect(
      tester
          .widget<DropdownButton<String>>(dropdown)
          .items!
          .map((i) => i.value),
      ['2', '2A', '24', '26', '30A', 'RIB 2', 'RIB 24', 'RIB 24A', 'RIB 30'],
    );
    expect(find.text('Select job number'), findsNothing);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('30A').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select job number'));
    await tester.pumpAndSettle();
    expect(find.text('QA-024 · Fixture party'), findsOneWidget);
    expect(find.text('QA-OTHER · Other party'), findsNothing);
    expect(find.text('QA-OLD'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'production saves only the selected DIA and resets dependent selections',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 1250);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _ProductionFixture();
      addTearDown(store.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [millDataProvider.overrideWithValue(store)],
          child: const MaterialApp(home: Scaffold(body: ProductionScreen())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Production date'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Day'));
      await tester.pumpAndSettle();
      for (final shift in Shift.values) {
        if (shift == Shift.night) {
          await tester.ensureVisible(find.text('Night'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Night'));
          await tester.pumpAndSettle();
          expect(find.text('Select DIA'), findsOneWidget);
          expect(find.text('DIA 30A'), findsNothing);
        }
        tester
            .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
            .onChanged!('30A');
        await tester.pumpAndSettle();
        await tester.tap(find.text('Select job number'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('QA-024 · Fixture party'));
        await tester.pumpAndSettle();
        expect(find.text('DIA 30A'), findsOneWidget);
        expect(find.text('Program 1 · Herringbone 30A'), findsOneWidget);
        expect(find.text('Program 2 · Alternate design'), findsOneWidget);
        expect(find.text('DIA 24'), findsNothing);
        expect(find.text('DIA 26'), findsNothing);
        expect(
          find.text('${shift.label} Shift Production (kg)'),
          findsNWidgets(2),
        );
        final fields = find.byType(TextFormField);
        final quantities = shift == Shift.morning ? [1, 2] : [4, 5];
        for (final (index, value) in quantities.indexed) {
          final input = fields.at(index);
          await tester.ensureVisible(input);
          await tester.enterText(input, '$value');
        }
        await tester.pump();
        expect(find.text('Total Production'), findsNWidgets(2));
        expect(find.text('Previous Production'), findsNothing);
        expect(find.text('Minimum Completion (90%)'), findsNothing);
        final firstSave = find.byKey(const ValueKey('save-production-30A'));
        if (shift == Shift.morning) {
          store.failProduction = true;
          tester.widget<FilledButton>(firstSave).onPressed!();
          await tester.pumpAndSettle();
          expect(store.entries[shift], isNull);
          expect(
            find.text('Could not save this production entry.'),
            findsOneWidget,
          );
          expect(find.text('11 kg'), findsNothing);
          store.failProduction = false;
        }
        final submit = tester.widget<FilledButton>(firstSave).onPressed!;
        submit();
        submit();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('${10 + quantities.first} kg'), findsOneWidget);
        expect(store.entries[shift]!.keys, ['30A']);
        expect(
          tester.widget<TextFormField>(fields.at(1)).controller!.text,
          '${quantities.last}',
        );
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('save-production-30A-extra')),
            )
            .onPressed!();
        await tester.pumpAndSettle();
        expect(
          store.entries[shift]!.values.map(grams).toList(),
          quantities.map((value) => value * 1000).toList(),
        );
      }
      expect(store.productionWrites, 4);
      expect(store.entries[Shift.morning]!.keys, ['30A', '30A-extra']);
      expect(store.entries[Shift.night]!.keys, ['30A', '30A-extra']);
      expect(find.text('Saved entry · edit to correct'), findsNWidgets(2));
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .onChanged!('24');
      await tester.pumpAndSettle();
      expect(find.text('Select job number'), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing);
      final calls = store.sheetCalls.length;
      final dateField = find.byType(DateField);
      final today = indiaToday();
      final yesterday = DateTime(today.year, today.month, today.day - 1);
      tester.widget<DateField>(dateField).onChanged!(yesterday);
      await tester.pumpAndSettle();
      expect(store.sheetCalls, hasLength(calls));
      expect(find.text('Select DIA'), findsOneWidget);
      expect(find.text('Select job number'), findsNothing);
    },
  );

  testWidgets(
    'Managers complete saved production and Admins reopen for correction',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _CompletionFixture();
      addTearDown(store.close);
      Future<void> show(Widget screen) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [millDataProvider.overrideWithValue(store)],
            child: MaterialApp(home: Scaffold(body: screen)),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> tap(String label) async {
        final button = find.text(label);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await show(const ProductionScreen());
      await tap('Production date');
      await tap('OK');
      await tap('Day');
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .onChanged!('24');
      await tester.pumpAndSettle();
      await tap('Select job number');
      await tap('QA-024 · Fixture party');
      final complete = find.byKey(const ValueKey('complete-program-24'));
      expect(complete, findsNothing);
      expect(
        find.text('40 kg more saved production required to complete.'),
        findsOneWidget,
      );
      final quantity = find.byType(TextFormField);
      await tester.ensureVisible(quantity);
      await tester.enterText(quantity, '150');
      await tester.pumpAndSettle();
      expect(find.text('1400 kg'), findsOneWidget);
      expect(find.text('1550 kg'), findsNothing);
      expect(complete, findsNothing);
      await tap('Save Production');
      expect(tester.widget<FilledButton>(complete).onPressed, isNotNull);
      expect(find.text('1550 kg'), findsOneWidget);

      await tap('Complete Program');
      expect(find.text('50 kg (3.125%)'), findsOneWidget);
      await tap('Cancel');
      expect(store.completions, 0);
      await tap('Complete Program');
      await tap('Confirm Completion');
      expect(find.text('Enter a reason to continue.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Production loss reason'),
        'Yarn losses',
      );
      await tap('Confirm Completion');
      expect(store.completions, 1);
      expect(find.text('Save Production'), findsNothing);

      await show(const JobsScreen());
      expect(find.text('Shortage: 50 kg'), findsOneWidget);
      await tap('QA-024 · Fixture party');
      expect(find.text('Reopen Program'), findsNothing);
      expect(find.text('Completion Reason · Yarn losses'), findsOneWidget);
      await tap('Close');
      await show(const JobsScreen(readOnly: true));
      await tap('QA-024 · Fixture party');
      await tap('Reopen Program');
      await tap('Confirm Reopening');
      expect(find.text('Enter a reason to continue.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Correction reason'),
        'Wrong shift entry',
      );
      await tap('Confirm Reopening');
      expect(store.reason, isNull);
      expect(store.correction, 'Wrong shift entry');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Ready to Complete'),
        ),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Others requires and saves the entered design name', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _ProductionFixture();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [millDataProvider.overrideWithValue(store)],
        child: const MaterialApp(home: Scaffold(body: JobsScreen())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('New job'));
    await tester.pumpAndSettle();
    final design = find.byType(DropdownButtonFormField<String>).first;
    await tester.ensureVisible(design);
    await tester.tap(design);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Others').last);
    await tester.pumpAndSettle();
    expect(find.text('Enter Design Name'), findsOneWidget);
    for (final (label, value) in [
      ('Job number', 'CUSTOM-024'),
      ('Party name', 'Fixture party'),
      ('Yarn details', 'Cotton'),
      ('Loop length', '2.5'),
      ('Quantity (kg)', '50.001'),
    ]) {
      final field = find
          .byWidgetPredicate(
            (widget) =>
                widget is TextField && widget.decoration?.labelText == label,
          )
          .first;
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
    }
    final dia = find.text('Select DIA').first;
    await tester.pumpAndSettle();
    expect(find.text('45.0009 kg'), findsOneWidget);
    expect(find.text('55.0011 kg'), findsOneWidget);
    await Scrollable.ensureVisible(tester.element(dia), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(dia);
    await tester.pumpAndSettle();
    expect(find.text('30A'), findsOneWidget);
    await tester.tap(find.text('30A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save job'));
    await tester.pumpAndSettle();
    expect(store.savedPrograms, isEmpty);
    final custom = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText == 'Enter Design Name',
    );
    await tester.ensureVisible(custom);
    await tester.enterText(custom, 'Mill Herringbone');
    await tester.tap(find.text('Save job'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(store.savedPrograms.single['specification'], 'Mill Herringbone');
    expect(store.savedPrograms.single['dia'], '30A');
  });

  testWidgets('open job editor gets active DIA additions, edits and removals', (
    tester,
  ) async {
    final store = _ProductionFixture();
    addTearDown(store.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [millDataProvider.overrideWithValue(store)],
        child: const MaterialApp(home: Scaffold(body: JobsScreen())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('New job'));
    await tester.pumpAndSettle();
    final picker = find.text('Select DIA').first;
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(find.text('30A'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();

    store.dias
      ..remove('24')
      ..remove('30A')
      ..addAll(['6', '76RIB']);
    store.registryChanges.add(1);
    await tester.pumpAndSettle();
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(find.text('24'), findsNothing);
    expect(find.text('30A'), findsOneWidget);
    expect(find.text('6'), findsOneWidget);
    expect(find.text('76RIB'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();

    store.dias.clear();
    store.registryChanges.add(2);
    await tester.pumpAndSettle();
    expect(
      find.text('No active machines with a DIA are registered.'),
      findsOneWidget,
    );
  });

  Future<void> tapReportLabel(WidgetTester tester, String label) async {
    final dialog = find.byType(AlertDialog);
    final target = dialog.evaluate().isEmpty
        ? find.text(label)
        : find.descendant(of: dialog, matching: find.text(label));
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Finder dateField(String label) => find.byWidgetPredicate(
    (widget) => widget is DateField && widget.label == label,
  );

  Future<void> setReportDate(
    WidgetTester tester,
    String label,
    DateTime date,
  ) async {
    tester.widget<DateField>(dateField(label)).onChanged!(date);
    await tester.pumpAndSettle();
  }

  Future<void> openReports(
    WidgetTester tester,
    _ProductionFixture store,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [millDataProvider.overrideWithValue(store)],
        child: const MaterialApp(home: Scaffold(body: ReportsScreen())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'All Parties supports every filter combination with both production date modes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1180, 1650));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _ProductionFixture()
        ..reportHasData = true
        ..extraReportJobs.addAll([
          {'id': 'other', 'party_id': 'party-2', 'job_number': 'QA-OTHER'},
          {
            'id': 'old',
            'party_id': 'party-1',
            'job_number': 'QA-OLD',
            'completed': true,
          },
        ])
        ..programDias.addAll([
          (jobId: 'old', dia: '26'),
          (jobId: 'other', dia: '34'),
        ]);
      addTearDown(store.close);
      for (final specific in [false, true]) {
        for (final (party, job, dia, total)
            in <(String?, String?, String?, String)>[
              (null, null, null, '75 kg'),
              (null, 'other', null, '25 kg'),
              (null, null, '34', '25 kg'),
              ('party-1', null, null, '50 kg'),
              ('party-1', 'old', '26', '25 kg'),
            ]) {
          await tester.pumpWidget(const SizedBox.shrink());
          await openReports(tester, store);
          expect(find.text('All Parties'), findsOneWidget);
          expect(find.text('All Jobs'), findsOneWidget);
          expect(find.text('All DIA'), findsOneWidget);
          if (specific) await tapReportLabel(tester, 'Specific Date');
          if (party != null) {
            await tapReportLabel(tester, 'All Parties');
            await tapReportLabel(tester, 'Fixture party');
          }
          if (job != null) {
            await tapReportLabel(tester, 'All Jobs');
            await tapReportLabel(tester, job == 'old' ? 'QA-OLD' : 'QA-OTHER');
          }
          if (dia != null) {
            await tapReportLabel(tester, 'All DIA');
            await tapReportLabel(tester, dia);
          }
          await tapReportLabel(tester, 'Generate Report');
          expect(store.productionReportCalls.last, (
            specific ? indiaToday() : null,
            specific ? indiaToday() : null,
            null,
            party,
            job,
            dia,
          ));
          expect(find.text('TOTAL PRODUCTION'), findsOneWidget);
          expect(find.text(total), findsWidgets);
          expect(find.text('Generate PDF'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets('job report scopes full history by party, job and DIA', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1180, 1650));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _ProductionFixture()
      ..reportHasData = true
      ..historyDays = 3
      ..extraReportJobs.addAll([
        {'id': 'other', 'party_id': 'party-2', 'job_number': 'QA-OTHER'},
        {
          'id': 'old',
          'party_id': 'party-1',
          'job_number': 'QA-OLD',
          'completed': true,
        },
      ])
      ..programDias.addAll([
        (jobId: 'test', dia: '19RIB'),
        (jobId: 'old', dia: '26'),
        (jobId: 'other', dia: '34'),
      ]);
    addTearDown(store.close);
    await openReports(tester, store);
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('All Dates')))
          .selected,
      isTrue,
    );
    expect(find.byType(DateField), findsNothing);
    expect(find.text('Party-wise Report'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Generate Report'),
          )
          .onPressed,
      isNotNull,
    );
    await tapReportLabel(tester, 'All Parties');
    expect(
      tester.getTopLeft(find.text('Fixture party')).dy,
      lessThan(tester.getTopLeft(find.text('Zeta Mills')).dy),
    );
    await tapReportLabel(tester, 'Fixture party');

    await tapReportLabel(tester, 'All Jobs');
    final dialog = find.byType(AlertDialog);
    Finder option(String label) =>
        find.descendant(of: dialog, matching: find.text(label));
    expect(option('QA-OTHER'), findsNothing);
    expect(
      tester.getTopLeft(option('All Jobs')).dy,
      lessThan(tester.getTopLeft(option('QA-024')).dy),
    );
    expect(option('QA-OLD'), findsOneWidget);
    await tapReportLabel(tester, 'All Jobs');
    await tapReportLabel(tester, 'All DIA');
    for (final (first, next) in [
      ('All DIA', '26'),
      ('26', '30A'),
      ('30A', '19RIB'),
    ]) {
      expect(
        tester.getTopLeft(option(first)).dy,
        lessThan(tester.getTopLeft(option(next)).dy),
      );
    }
    expect(option('34'), findsNothing);
    await tapReportLabel(tester, 'All DIA');
    expect(store.productionReportCalls, isEmpty);
    expect(find.text('Generate PDF'), findsNothing);
    await tapReportLabel(tester, 'Generate Report');
    expect(store.productionReportCalls.single, (
      null,
      null,
      null,
      'party-1',
      null,
      null,
    ));
    expect(find.text('150 kg'), findsOneWidget);
    final generateReport = find.text('Generate Report');
    final generatePdf = find.text('Generate PDF');
    final total = find.text('TOTAL PRODUCTION');
    expect(
      tester.getTopLeft(generateReport).dy,
      lessThan(tester.getTopLeft(generatePdf).dy),
    );
    expect(
      tester.getTopLeft(generatePdf).dy,
      lessThan(tester.getTopLeft(total).dy),
    );

    await tapReportLabel(tester, 'All Jobs');
    await tapReportLabel(tester, 'QA-OLD');
    expect(find.text('Generate PDF'), findsNothing);
    await tapReportLabel(tester, 'All DIA');
    expect(option('30A'), findsNothing);
    expect(option('19RIB'), findsNothing);
    await tapReportLabel(tester, '26');
    await tapReportLabel(tester, 'Generate Report');
    expect(store.productionReportCalls.last, (
      null,
      null,
      null,
      'party-1',
      'old',
      '26',
    ));
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('75 kg'), findsWidgets);
    final today = indiaToday();
    final oldest = DateTime(today.year, today.month, today.day - 2);
    for (final date in [oldest, today]) {
      expect(
        find.descendant(
          of: find.byType(Table),
          matching: find.text(DateFormat('dd/MM/yyyy').format(date)),
        ),
        findsNWidgets(2),
      );
    }

    final partyPicker = find.ancestor(
      of: find.text('Fixture party'),
      matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
    );
    await tester.ensureVisible(partyPicker);
    await tester.tap(partyPicker);
    await tester.pumpAndSettle();
    await tapReportLabel(tester, 'Zeta Mills');
    expect(find.text('Generate PDF'), findsNothing);
    await tapReportLabel(tester, 'All Jobs');
    expect(option('QA-OLD'), findsNothing);
    expect(option('QA-OTHER'), findsOneWidget);
    await tapReportLabel(tester, 'All Jobs');
    expect(find.text('All DIA'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'job report limits records to the selected day and keeps its historical balance',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1180, 1650));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final today = indiaToday();
      final yesterday = DateTime(today.year, today.month, today.day - 1);
      final store = _ProductionFixture()
        ..reportHasData = true
        ..historyDays = 3
        ..extraReportJobs.add({
          'id': 'other',
          'party_id': 'party-1',
          'job_number': 'QA-OTHER',
        })
        ..programDias.add((jobId: 'other', dia: '34'))
        ..reportDatesByJob['other'] = {today};
      addTearDown(store.close);
      await openReports(tester, store);
      expect(
        tester.getTopLeft(find.text('All Dates')).dx,
        lessThan(tester.getTopLeft(find.text('Specific Date')).dx),
      );
      expect(
        tester.getTopLeft(find.text('Production Date')).dy,
        lessThan(tester.getTopLeft(find.text('Party Name')).dy),
      );
      expect(find.text('Date Range'), findsNothing);
      await tapReportLabel(tester, 'All Parties');
      await tapReportLabel(tester, 'Fixture party');
      await tapReportLabel(tester, 'Generate Report');
      expect(find.text('Generate PDF'), findsOneWidget);
      await tapReportLabel(tester, 'Specific Date');
      expect(find.text('Generate PDF'), findsNothing);
      expect(
        tester.widget<DateField>(dateField('Select Production Date')).value,
        today,
      );
      await setReportDate(tester, 'Select Production Date', yesterday);
      await tapReportLabel(tester, 'All Jobs');
      expect(find.text('QA-OTHER'), findsNothing);
      await tapReportLabel(tester, 'QA-024');
      await tapReportLabel(tester, 'All DIA');
      await tapReportLabel(tester, '30A');
      await tapReportLabel(tester, 'Generate Report');
      expect(store.productionReportCalls.last, (
        yesterday,
        yesterday,
        null,
        'party-1',
        'test',
        '30A',
      ));
      expect(find.text('25 kg'), findsWidgets);
      expect(find.text('Cumulative Production'), findsOneWidget);
      expect(find.text('50 kg'), findsWidgets);
      final table = find.ancestor(
        of: find.text('S.No'),
        matching: find.byType(Table),
      );
      expect(tester.widget<Table>(table).children, hasLength(3));
      expect(
        find.descendant(
          of: table,
          matching: find.text(DateFormat('dd/MM/yyyy').format(yesterday)),
        ),
        findsNWidgets(2),
      );
      expect(
        find.descendant(
          of: table,
          matching: find.text(DateFormat('dd/MM/yyyy').format(today)),
        ),
        findsNothing,
      );
      expect(find.text('Generate PDF'), findsOneWidget);
      await tapReportLabel(tester, 'All Dates');
      expect(find.byType(DateField), findsNothing);
      expect(find.text('Generate PDF'), findsNothing);
    },
  );

  testWidgets(
    'date and shift report groups by date with side by side shift columns',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1180, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _ProductionFixture()..reportHasData = true;
      final today = indiaToday();
      final yesterday = DateTime(today.year, today.month, today.day - 1);
      addTearDown(store.close);
      await openReports(tester, store);
      await tapReportLabel(tester, ReportKind.shift.label);
      expect(find.text('Report Grouping'), findsNothing);
      expect(find.text('Party Name'), findsNothing);
      expect(find.text('All Jobs'), findsNothing);
      expect(find.text('All DIA'), findsNothing);
      expect(
        tester.widget<DateField>(dateField('Production Date')).value,
        today,
      );
      await tapReportLabel(tester, 'Day');
      await tapReportLabel(tester, 'Generate Report');
      expect(store.productionReportCalls.last, (
        today,
        today,
        Shift.morning,
        null,
        null,
        null,
      ));
      expect(find.text('5 kg'), findsNWidgets(3));
      expect(find.text('Day Shift (kg)'), findsOneWidget);
      expect(find.text('Night Shift (kg)'), findsNothing);
      expect(find.text('Total Production (kg)'), findsOneWidget);
      expect(find.text('Day Shift Production'), findsOneWidget);
      expect(
        find.text('Date: ${DateFormat('dd/MM/yyyy').format(today)}'),
        findsOneWidget,
      );
      expect(find.textContaining('DIA 30A'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Generate PDF')).dy,
        lessThan(tester.getTopLeft(find.text('TOTAL PRODUCTION')).dy),
      );
      await tapReportLabel(tester, 'Date Range');
      await setReportDate(tester, 'To Date', yesterday);
      expect(
        find.text('To Date must be on or after From Date.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Generate Report'),
            )
            .onPressed,
        isNull,
      );
      await setReportDate(tester, 'From Date', yesterday);
      await setReportDate(tester, 'To Date', today);
      await tapReportLabel(tester, 'Night');
      await tapReportLabel(tester, 'Generate Report');
      expect(store.productionReportCalls.last, (
        yesterday,
        today,
        Shift.night,
        null,
        null,
        null,
      ));
      expect(find.text('20 kg'), findsNWidgets(3));
      expect(find.text('Night Shift (kg)'), findsOneWidget);
      expect(find.text('Day Shift (kg)'), findsNothing);
      await tapReportLabel(tester, 'Both');
      expect(find.text('Generate PDF'), findsNothing);
      await tapReportLabel(tester, 'Generate Report');
      expect(store.productionReportCalls.last, (
        yesterday,
        today,
        null,
        null,
        null,
        null,
      ));
      expect(find.text('25 kg'), findsNWidgets(2));
      expect(find.text('Day Shift (kg)'), findsOneWidget);
      expect(find.text('Night Shift (kg)'), findsOneWidget);
      expect(find.text('Export fixture design'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('20'), findsOneWidget);
      expect(find.text('25'), findsOneWidget);
      expect(find.text('Day Shift Production'), findsNWidgets(2));
      expect(find.text('Night Shift Production'), findsNWidgets(2));
      expect(find.text('TOTAL PRODUCTION OF DATE RANGE'), findsOneWidget);
      expect(find.text('Total Production of the Day'), findsNWidgets(2));
      expect(find.text('No Production'), findsOneWidget);
      expect(find.text('Cumulative (kg)'), findsNothing);
    },
  );

  for (final kind in ReportKind.values) {
    testWidgets('${kind.label} shows PDF export above the data on mobile', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _ProductionFixture()
        ..reportHasData = true
        ..historyDays = 45;
      addTearDown(store.close);
      await openReports(tester, store);
      if (kind == ReportKind.job) {
        await tapReportLabel(tester, 'All Parties');
        await tapReportLabel(tester, 'Fixture party');
      } else {
        await tapReportLabel(tester, kind.label);
      }
      expect(find.text('Generate PDF'), findsNothing);
      await tapReportLabel(tester, 'Generate Report');
      final label = find.text('Generate PDF');
      expect(label.hitTestable(), findsOneWidget);
      final button = find.ancestor(
        of: label,
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      );
      expect(
        tester.getSize(button).width,
        tester
            .getSize(find.widgetWithText(FilledButton, 'Generate Report'))
            .width,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'job details refresh and both roles must regenerate stale reports',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1180, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _ProductionFixture()..reportHasData = true;
      addTearDown(store.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [millDataProvider.overrideWithValue(store)],
          child: const MaterialApp(
            home: Scaffold(body: JobsScreen(readOnly: true)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tapReportLabel(tester, 'QA-024 · Fixture party');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Pending'),
        ),
        findsOneWidget,
      );
      store.testJob['completed'] = true;
      store.productionChanges.add(++store.revision);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Completed'),
        ),
        findsOneWidget,
      );
      await tapReportLabel(tester, 'Close');

      for (final role in const [StaffRole.admin, StaffRole.manager]) {
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(role),
            overrides: [millDataProvider.overrideWithValue(store)],
            child: MaterialApp(
              home: ModulePage(
                module: Module.reports,
                role: role,
                logout: () async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tapReportLabel(tester, 'All Parties');
        await tapReportLabel(tester, 'Fixture party');
        await tapReportLabel(tester, 'Generate Report');
        final queries = store.productionReportCalls.length;
        expect(find.text('TOTAL PRODUCTION'), findsOneWidget);
        expect(find.text('Generate PDF'), findsOneWidget);
        store.productionChanges.add(++store.revision);
        await tester.pumpAndSettle();
        expect(find.text('Generate PDF'), findsNothing);
        expect(
          find.text('Production data changed. Generate the report again.'),
          findsOneWidget,
        );
        expect(store.productionReportCalls, hasLength(queries));
        await tapReportLabel(tester, 'Generate Report');
        expect(store.productionReportCalls, hasLength(queries + 1));
      }
    },
  );

  for (final role in const [StaffRole.admin, StaffRole.manager]) {
    testWidgets('${role.label} opens the shared responsive Reports cards', (
      tester,
    ) async {
      final store = _ProductionFixture();
      addTearDown(store.close);
      final mobile = role == StaffRole.admin;
      await tester.binding.setSurfaceSize(
        mobile ? const Size(390, 844) : const Size(1280, 900),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [millDataProvider.overrideWithValue(store)],
          child: MaterialApp(
            theme: millTheme(Brightness.light),
            darkTheme: millTheme(Brightness.dark),
            themeMode: mobile ? ThemeMode.light : ThemeMode.dark,
            home: ModulePage(
              module: Module.reports,
              role: role,
              logout: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReportsScreen), findsOneWidget);
      final cards = [
        for (final kind in ReportKind.values)
          find.byKey(ValueKey('report-card-${kind.name}')),
      ];
      expect(cards, hasLength(2));
      for (final (index, kind) in ReportKind.values.indexed) {
        final card = tester.widget<Material>(cards[index]);
        final heading = tester.widget<Text>(find.text(kind.label));
        expect(heading.style?.fontWeight, FontWeight.w700);
        if (mobile) {
          expect(
            heading.style?.color,
            const [Color(0xFF3568A8), Color(0xFF167D78)][index],
          );
          expect(
            card.color,
            const [Color(0xFFEAF1FC), Color(0xFFE7F4F1)][index],
          );
        } else {
          expect(card.color!.computeLuminance(), lessThan(.15));
        }
        expect(
          (card.shape! as RoundedRectangleBorder).side.width,
          index == 0 ? 2 : 1,
        );
      }
      expect(
        find.text('Party, job and DIA production history.'),
        findsOneWidget,
      );
      expect(
        find.text('Daily and date range production by DIA.'),
        findsOneWidget,
      );
      expect(find.text('Party-wise Report'), findsNothing);
      final positions = cards.map(tester.getTopLeft).toList();
      if (mobile) {
        expect(positions.map((point) => point.dx).toSet(), hasLength(1));
        expect(positions[1].dy, greaterThan(positions[0].dy));
      } else {
        expect(positions.map((point) => point.dy).toSet(), hasLength(1));
        expect(positions[1].dx, greaterThan(positions[0].dx));
      }
      await tapReportLabel(tester, ReportKind.shift.label);
      expect(find.text('Date Type'), findsOneWidget);
      expect(
        find.descendant(
          of: cards[1],
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}

class _StartupAuth implements MillAuth {
  final events = StreamController<AuthFlow>.broadcast();
  String? recoveryEmail;
  String? lastLogin;
  StaffRole? lastRole;
  @override
  Staff? currentStaff;
  @override
  bool isPasswordRecovery = false;
  @override
  String? get recoveryError => null;
  @override
  Stream<AuthFlow> get stateChanges => events.stream;
  @override
  Future<Staff?> restore() async => currentStaff;
  @override
  Future<RowData> profile() async => {
    'full_name': currentStaff!.name,
    'email': 'fixture@example.invalid',
    'phone': '',
    'role': currentStaff!.role.name,
  };
  @override
  Future<Staff> signIn(String email, String password, {StaffRole? role}) async {
    lastLogin = email;
    lastRole = role;
    throw const MillError('The email address or password is incorrect.');
  }

  @override
  Future<void> requestRecovery(String email) async {
    recoveryEmail = email;
  }

  @override
  Future<void> signOut() async {
    currentStaff = null;
    isPasswordRecovery = false;
    events.add(AuthFlow.signedOut);
  }

  @override
  Future<void> completeRecovery(String newPassword) => signOut();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StartupBackend implements MillData {
  @override
  final _StartupAuth auth = _StartupAuth();
  @override
  Stream<int> updates(Dataset dataset) => const Stream.empty();
  @override
  Stream<MachineStatusUpdate?> get machineStatusUpdates => const Stream.empty();
  @override
  Future<List<RowData>> machineDay(DateTime date) async => [];
  @override
  Future<RowData> reportOptions({String? partyId, DateTime? date}) async => {};
  @override
  Future<void> close() => auth.events.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
