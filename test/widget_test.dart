import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:ukm/features/reports/pdf_report_layout.dart';
import 'package:ukm/features/reports/reports.dart';
import 'package:ukm/features/reports/report_model.dart';

class _ProductionFixture implements MillData {
  final entries = <Shift, Map<String, Object?>>{};
  final registryChanges = StreamController<int>.broadcast();
  final dias = ['24', '26', '30A', '30A'];
  List<RowData> savedPrograms = [];
  final reportCalls = <(DateTime?, DateTime?, Shift?, String?, String?)>[];
  final rangeReportCalls = <(DateTime, DateTime, List<String>, List<String>)>[];
  final extraReportJobs = <RowData>[];
  final programDias = <({String jobId, String dia})>[
    (jobId: 'test', dia: '30A'),
  ];
  final sheetCalls = <(String, DateTime, Shift)>[];
  bool reportHasData = false;

  @override
  Stream<int> updates(Dataset dataset) => dataset == Dataset.machines
      ? registryChanges.stream
      : const Stream.empty();

  @override
  Future<List<RowData>> registeredMachines() async => [
    for (final dia in dias) {'dia': dia},
  ];

  @override
  Future<List<RowData>> jobs() async => [
    {'id': 'test', 'job_number': 'QA-024', 'party': 'Fixture party'},
    ...extraReportJobs,
  ];

  @override
  Future<List<RowData>> programs(String jobId) async => [];

  @override
  Future<List<({String jobId, String dia})>> jobProgramDias() async =>
      programDias;

  @override
  Future<List<RowData>> names(String table) async => [
    if (table == 'parties') {'id': 'party-1', 'name': 'Fixture party'},
  ];

  @override
  Future<List<String>> reportDias(DateTime start, DateTime end) async => [
    '19RIB',
  ];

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
  Future<RowData> rangeReport(
    DateTime start,
    DateTime end, {
    required Iterable<String> jobIds,
    required Iterable<String> dias,
  }) async {
    rangeReportCalls.add((start, end, jobIds.toList(), dias.toList()));
    return _reportPayload(start);
  }

  RowData _reportPayload(DateTime? start, {String? jobId}) {
    if (!reportHasData) return {'entries': [], 'programs': [], 'days': []};
    final id = jobId ?? 'test';
    final job = extraReportJobs.where((job) => job['id'] == id).firstOrNull;
    final dias = programDias
        .where((link) => link.jobId == id)
        .map((link) => link.dia);
    final program = {
      'id': 'program',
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
      'balance_kg': 80,
      'job_date': isoDate(indiaToday()),
    };
    final daily = {
      ...program,
      'program_id': 'program',
      'program_position': 1,
      'production_date': isoDate(start ?? indiaToday()),
      'morning_kg': 0,
      'night_kg': 20,
      'daily_kg': 20,
      'cumulative_kg': 20,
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
          {...program, 'id': 'program-$dia', 'dia': dia},
      ],
      'days': [daily],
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
      'job': (await jobs()).single,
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
      ],
    };
  }

  @override
  Future<void> saveProduction(
    String jobId,
    DateTime date,
    Shift shift,
    List<RowData> lines,
  ) async {
    entries[shift] = {
      for (final line in lines)
        line['program_id'] as String: line['quantity_kg'],
    };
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
    if ((id ?? through) == 12) read = true;
  }

  @override
  Future<void> deleteProduction(RowData entry) async {
    deleted.add(entry['id'] as String);
    reportHasData = false;
  }

  @override
  Future<bool> removeJob(RowData job) async {
    removed.add(job['id'] as String);
    return true;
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
      addTearDown(store.registryChanges.close);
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
      addTearDown(store.registryChanges.close);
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
      expect(store.entries[Shift.night], {'program': '19.125'});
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
      addTearDown(store.registryChanges.close);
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

  for (final role in StaffRole.values) {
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

  testWidgets('login shows the two roles and password visibility', (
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

  for (final role in StaffRole.values) {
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

  testWidgets('production job selection unlocks only after date and shift', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          jobsProvider.overrideWith(
            (ref) async => [
              {
                'id': 'test',
                'job_number': 'Test only',
                'party': 'Fixture party',
              },
            ],
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: ProductionScreen())),
      ),
    );
    await tester.pumpAndSettle();
    Finder pickJob() => find.ancestor(
      of: find.text('Select job number'),
      matching: find.byType(OutlinedButton),
    );
    expect(tester.widget<OutlinedButton>(pickJob()).onPressed, isNull);
    await tester.tap(find.text('Production date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(pickJob()).onPressed, isNull);
    await tester.tap(find.text('Day'));
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(pickJob()).onPressed, isNotNull);
    await tester.tap(pickJob());
    await tester.pumpAndSettle();
    expect(find.text('Test only · Fixture party'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('day and night entries send all three DIAs separately', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 1250);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _ProductionFixture();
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
    await tester.tap(find.text('Select job number'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('QA-024 · Fixture party'));
    await tester.pumpAndSettle();

    for (final shift in Shift.values) {
      if (shift == Shift.night) {
        await tester.ensureVisible(find.text('Night'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Night'));
        await tester.pumpAndSettle();
      }
      for (final dia in ['24', '26', '30A']) {
        expect(find.text('DIA $dia'), findsOneWidget);
        expect(find.text('Program 1 · Herringbone $dia'), findsOneWidget);
      }
      final inputs = find.byWidgetPredicate(
        (widget) =>
            widget is TextFormField &&
            widget.controller != null &&
            widget.controller!.text.isEmpty,
      );
      expect(
        find.text('${shift.label} Shift Production (KG)'),
        findsNWidgets(3),
      );
      expect(inputs, findsNWidgets(3));
      final fields = find.byType(TextFormField);
      final quantities = shift == Shift.morning ? [1, 2, 3] : [4, 5, 6];
      for (final (index, value) in quantities.indexed) {
        final input = fields.at(index);
        await tester.ensureVisible(input);
        await tester.enterText(input, '$value');
      }
      final save = find.text('Confirm production');
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        store.entries[shift]!.values.map(grams).toList(),
        quantities.map((value) => value * 1000).toList(),
      );
    }
    expect(store.entries[Shift.morning]!.keys, ['24', '26', '30A']);
    expect(store.entries[Shift.night]!.keys, ['24', '26', '30A']);
    expect(find.text('Saved entry · edit to correct'), findsNWidgets(3));
    final dateField = find.byType(DateField);
    final today = indiaToday();
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    tester.widget<DateField>(dateField).onChanged!(yesterday);
    await tester.pumpAndSettle();
    expect(store.sheetCalls.last, ('test', yesterday, Shift.night));
    expect(find.text('DIA 30A'), findsOneWidget);
  });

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
      ('Quantity (kg)', '50'),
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
    addTearDown(store.registryChanges.close);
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

  for (final byDia in [false, true]) {
    testWidgets(
      'date-range accepts multiple ${byDia ? 'DIAs' : 'job numbers'}',
      (tester) async {
        final store = _ProductionFixture();
        store.extraReportJobs.add({
          'id': 'other',
          'job_number': 'QA-025',
          'party': 'Another party',
        });
        addTearDown(store.registryChanges.close);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [millDataProvider.overrideWithValue(store)],
            child: const MaterialApp(home: Scaffold(body: ReportsScreen())),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(ReportKind.range.label));
        await tester.pumpAndSettle();
        expect(find.textContaining('From Date'), findsOneWidget);
        expect(find.textContaining('To Date'), findsOneWidget);

        final generate = find.text('Generate Report');
        final generateButton = find.ancestor(
          of: generate,
          matching: find.byWidgetPredicate((widget) => widget is FilledButton),
        );
        expect(tester.widget<FilledButton>(generateButton).onPressed, isNull);
        if (byDia) {
          await tester.tap(find.text('DIA-wise'));
          await tester.pumpAndSettle();
        }
        await tester.tap(
          find.text(byDia ? 'Select DIA identifiers' : 'Select job numbers'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(byDia ? 'Select All DIA' : 'Select All'));
        await tester.pump();
        await tester.tap(find.text('Clear Selection'));
        await tester.pump();
        expect(
          tester
              .widget<CheckboxListTile>(
                find.widgetWithText(
                  CheckboxListTile,
                  byDia ? '19RIB' : 'QA-024',
                ),
              )
              .value,
          isFalse,
        );
        await tester.tap(find.text(byDia ? '19RIB' : 'QA-024'));
        await tester.pump();
        await tester.enterText(find.byType(TextField), byDia ? '30a' : '025');
        await tester.pumpAndSettle();
        await tester.tap(find.text(byDia ? '30A' : 'QA-025'));
        await tester.tap(find.text('Apply'));
        await tester.pumpAndSettle();

        await tester.ensureVisible(generate);
        await tester.tap(generate);
        await tester.pumpAndSettle();
        final today = indiaToday();
        final (start, end, jobs, dias) = store.rangeReportCalls.single;
        expect((start, end), (today, today));
        expect(jobs, byDia ? isEmpty : ['test', 'other']);
        expect(dias, byDia ? ['19RIB', '30A'] : isEmpty);
        expect(
          find.text('No production records found for the selected filters.'),
          byDia ? findsNWidgets(2) : findsOneWidget,
        );
        expect(
          find.text('Generate PDF'),
          byDia ? findsOneWidget : findsNothing,
        );

        final from = find.byWidgetPredicate(
          (widget) => widget is DateField && widget.label == 'From Date',
        );
        tester.widget<DateField>(from).onChanged!(
          today.add(const Duration(days: 1)),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('From Date must be on or before To Date.'),
          findsOneWidget,
        );
        expect(tester.widget<FilledButton>(generateButton).onPressed, isNull);
      },
    );
  }

  testWidgets('job DIA selection filters choices and keeps the full report', (
    tester,
  ) async {
    final store = _ProductionFixture()
      ..reportHasData = true
      ..programDias.addAll([
        (jobId: 'test', dia: '9'),
        (jobId: 'completed', dia: '9'),
        (jobId: 'completed', dia: '28B'),
        (jobId: 'archived', dia: '30A'),
        (jobId: 'unrelated', dia: '28'),
      ])
      ..extraReportJobs.addAll([
        {'id': 'completed', 'job_number': 'COMPLETE', 'completed': true},
        {
          'id': 'archived',
          'job_number': 'ARCHIVED',
          'archived_at': '2026-11-30',
        },
        {'id': 'unrelated', 'job_number': 'UNRELATED'},
      ]);
    addTearDown(store.registryChanges.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [millDataProvider.overrideWithValue(store)],
        child: const MaterialApp(home: Scaffold(body: ReportsScreen())),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(String label) async {
      final dialog = find.byType(AlertDialog);
      final text = dialog.evaluate().isEmpty
          ? find.text(label)
          : find.descendant(of: dialog, matching: find.text(label));
      await tester.ensureVisible(text);
      await tester.tap(text);
      await tester.pumpAndSettle();
    }

    expect(find.text('Select job number'), findsNothing);
    await tap('Select DIA');
    final options = tester.widgetList<ListTile>(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ListTile),
      ),
    );
    expect(options.map((tile) => (tile.title as Text).data), [
      '9',
      '28',
      '28B',
      '30A',
    ]);
    await tap('30A');
    await tap('Select job number');
    expect(find.text('UNRELATED'), findsNothing);
    expect(find.text('ARCHIVED'), findsNothing);
    expect(find.text('COMPLETE'), findsNothing);
    await tap('QA-024');
    await tap('Generate Report');
    expect(store.reportCalls.single, (null, null, null, 'test', null));
    expect(find.text('DIA 9'), findsOneWidget);
    expect(find.text('DIA 30A'), findsOneWidget);
    expect(find.text('Generate PDF'), findsOneWidget);

    final selectedDia = find.widgetWithText(OutlinedButton, '30A');
    await tester.ensureVisible(selectedDia);
    await tester.tap(selectedDia);
    await tester.pumpAndSettle();
    await tap('9');
    expect(find.text('QA-024'), findsNothing);
    expect(find.text('Generate PDF'), findsNothing);
    await tap('9');
    await tap('28B');
    expect(find.text('No ongoing jobs for DIA 28B.'), findsOneWidget);
    await tap('Completed');
    await tap('Select job number');
    expect(find.text('UNRELATED'), findsNothing);
    await tap('COMPLETE');
    await tap('Generate Report');
    expect(store.reportCalls.last, (null, null, null, 'completed', null));

    await tap('28B');
    await tap('30A');
    await tap('Archived');
    await tap('Select job number');
    expect(find.text('QA-024'), findsNothing);
    await tap('ARCHIVED');
    await tap('Generate Report');
    expect(store.reportCalls.last, (null, null, null, 'archived', null));
  });

  for (final kind in ReportKind.values) {
    testWidgets('${kind.label} generates with its allowed display options', (
      tester,
    ) async {
      final store = _ProductionFixture()..reportHasData = true;
      addTearDown(store.registryChanges.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [millDataProvider.overrideWithValue(store)],
          child: const MaterialApp(home: Scaffold(body: ReportsScreen())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(kind.label));
      await tester.pumpAndSettle();
      if (kind == ReportKind.job) {
        await tester.tap(find.text('Select DIA'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('30A'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Select job number'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('QA-024'));
        await tester.pumpAndSettle();
      } else if (kind == ReportKind.shift) {
        expect(find.text('Generate Report'), findsNothing);
        expect(
          find.text('No production records found for the selected filters.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Night'));
        await tester.pumpAndSettle();
        expect(find.text('Generate PDF'), findsOneWidget);
        await tester.tap(find.text('Both'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Both shifts'), findsOneWidget);
        final date = find.byWidgetPredicate(
          (widget) => widget is DateField && widget.label == 'Production Date',
        );
        final yesterday = indiaToday().subtract(const Duration(days: 1));
        tester.widget<DateField>(date).onChanged!(yesterday);
        await tester.pumpAndSettle();
        expect(store.reportCalls.last.$1, yesterday);
        await tester.tap(find.text('Night'));
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.text('Select job numbers'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('QA-024'));
        await tester.tap(find.text('Apply'));
        await tester.pumpAndSettle();
      }

      final checkbox = find.widgetWithText(
        CheckboxListTile,
        'Show Day and Night Shift Breakdown',
      );
      final generate = find.text('Generate Report');
      final export = find.text('Generate PDF');
      final job = kind == ReportKind.job;
      expect(
        find.text('Report Display Options'),
        job ? findsOneWidget : findsNothing,
      );
      expect(
        find.byType(CheckboxListTile),
        job ? findsOneWidget : findsNothing,
      );
      if (job) expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
      if (kind != ReportKind.shift) {
        expect(export, findsNothing);
        await tester.ensureVisible(generate);
        await tester.tap(generate);
        await tester.pumpAndSettle();
      }
      expect(find.text('Total Production (kg)'), findsOneWidget);
      expect(find.text('Ordered Quantity (kg)'), findsOneWidget);
      expect(find.text('Yarn Details'), findsOneWidget);
      expect(find.text('Loop Length'), findsOneWidget);
      expect(find.text('Cumulative Production (kg)'), findsOneWidget);
      expect(find.text('Remaining Balance Quantity (kg)'), findsOneWidget);
      expect(
        find.text('Day Shift Production (kg)'),
        kind == ReportKind.shift ? findsNothing : findsOneWidget,
      );
      expect(find.text('Night Shift Production (kg)'), findsOneWidget);
      expect(find.text('PDF preview'), findsNothing);
      expect(export, findsOneWidget);

      if (job) {
        await tester.ensureVisible(checkbox);
        await tester.tap(checkbox);
        await tester.pumpAndSettle();
        expect(export, findsNothing);
        expect(find.text('Total Production (kg)'), findsNothing);
        await tester.ensureVisible(generate);
        await tester.tap(generate);
        await tester.pumpAndSettle();
        expect(find.text('Day Shift Production (kg)'), findsOneWidget);
        expect(find.text('Night Shift Production (kg)'), findsOneWidget);
        expect(find.text('Total Production (kg)'), findsOneWidget);
        expect(find.text('Cumulative Production (kg)'), findsOneWidget);
        expect(find.text('Remaining Balance Quantity (kg)'), findsOneWidget);
      }

      await tester.ensureVisible(export);
      await tester.tap(export);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final pdfScreen = find.byType(PdfReportScreen);
      final preview = tester.widget<PdfReportScreen>(pdfScreen);
      expect(preview.report.period, 20000);
      expect(preview.report.request.showShiftBreakdown, job);
      expect(
        preview.report.request.shift,
        kind == ReportKind.shift ? Shift.night : null,
      );
      expect(preview.report.sections.single.records.single.last, '80');
      expect(
        PdfReportLayout(
          preview.report,
        ).columns.contains('Cumulative Production (kg)'),
        kind != ReportKind.shift,
      );
      Navigator.of(tester.element(pdfScreen)).pop();
      await tester.pumpAndSettle();
    });
  }

  for (final role in StaffRole.values) {
    testWidgets('${role.label} opens the shared Reports screen', (
      tester,
    ) async {
      final store = _ProductionFixture();
      addTearDown(store.registryChanges.close);
      await tester.pumpWidget(
        ProviderScope(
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
      expect(find.byType(ReportsScreen), findsOneWidget);
      for (final kind in ReportKind.values) {
        expect(find.text(kind.label), findsOneWidget);
      }
      expect(find.text('Show Day and Night Shift Breakdown'), findsOneWidget);
    });
  }
}

class _StartupAuth implements MillAuth {
  final events = StreamController<AuthFlow>.broadcast();
  String? recoveryEmail;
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
  Future<List<({String jobId, String dia})>> jobProgramDias() async => [];
  @override
  Future<void> close() => auth.events.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
