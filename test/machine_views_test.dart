import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/auth.dart';
import 'package:ukm/core/repository.dart';
import 'package:ukm/features/machine_status/machines.dart';
import 'package:ukm/features/notifications/notifications.dart';
import 'package:ukm/features/profile/profile.dart';
import 'package:ukm/features/program_schedule/schedule.dart';

class _MachineAuth implements MillAuth {
  _MachineAuth(this.role);
  final StaffRole role;
  String? recoveredEmail;

  @override
  Future<RowData> profile() async => {
    'full_name': 'Fixture',
    'email': 'fixture@example.invalid',
    'role': role.name,
  };

  @override
  Future<List<RowData>> managers() async => [];

  @override
  Future<void> requestRecovery(String email) async {
    recoveredEmail = email;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MachineData implements MillData {
  _MachineData(StaffRole role, {int machines = 3}) : auth = _MachineAuth(role) {
    for (var i = 1; i <= machines; i++) {
      records.add({
        'id': i,
        'number': '$i',
        'name': 'Machine $i',
        'dia': 24 + i * 2,
      });
    }
  }
  @override
  final _MachineAuth auth;
  final records = <RowData>[];
  final legacyBookings = <int, Set<String>>{};
  final statusEvents = StreamController<MachineStatusUpdate?>.broadcast();
  final registryEvents = StreamController<int>.broadcast();
  Completer<List<RowData>>? nextRead;
  Completer<void>? nextWrite;
  int writes = 0;

  @override
  Stream<int> updates(Dataset dataset) => dataset == Dataset.machines
      ? registryEvents.stream
      : const Stream.empty();
  @override
  Stream<MachineStatusUpdate?> get machineStatusUpdates => statusEvents.stream;
  @override
  Future<List<RowData>> registeredMachines() async => List.of(records);
  @override
  Future<List<RowData>> machineDay(DateTime date) async =>
      nextRead?.future ?? records.map((row) => {...row}).toList();
  @override
  Future<MachineStatus> setRunning(int id, DateTime date, bool running) async {
    writes++;
    await nextWrite?.future;
    final row = records.firstWhere((row) => row['id'] == id);
    final revision = (row['status_revision'] as int? ?? 0) + 1;
    row['running'] = running;
    row['status_revision'] = revision;
    statusEvents.add((
      id: id,
      date: isoDate(date),
      status: (running: running, revision: revision),
    ));
    return (running: running, revision: revision);
  }

  @override
  Future<void> saveMachine({
    int? id,
    required String number,
    required String dia,
    String type = '',
    String specifications = '',
  }) async {
    records.add({
      'id': id ?? records.length + 1,
      'name': number,
      'number': number,
      'dia_label': dia,
      'type': type,
      'specifications': specifications,
    });
    registryEvents.add(records.length);
  }

  @override
  Future<List<MachineScheduleRow>> machineSchedule(
    DateTime first,
    DateTime last,
  ) async => [
    for (final machine in records)
      (
        machine: machine,
        bookedDates: Set.of(legacyBookings[machine['id']] ?? const <String>{}),
      ),
  ];
  @override
  Future<void> scheduleMachine(int id, DateTime date) async {
    (legacyBookings[id] ??= {}).add(isoDate(date));
  }

  @override
  Future<void> cancelMachineSchedule(int id, DateTime date) async {
    legacyBookings[id]?.remove(isoDate(date));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BookingData extends _MachineData implements StaffOperations {
  _BookingData(super.role) : super(machines: 1);
  RowData? booking;
  Completer<List<RowData>>? nextBookingRead;
  Completer<void>? nextBookingWrite;
  final writesWithVersions = <(String?, bool)>[];
  final scheduleEvents = StreamController<int>.broadcast();

  @override
  Stream<int> updates(Dataset dataset) => dataset == Dataset.schedule
      ? scheduleEvents.stream
      : super.updates(dataset);

  @override
  Future<List<RowData>> bookings(DateTime first, DateTime last) async {
    final read = nextBookingRead;
    nextBookingRead = null;
    return read == null ? [?booking] : read.future;
  }

  @override
  Future<void> saveBooking(
    int machine,
    DateTime start,
    DateTime end,
    String remarks, {
    RowData? existing,
    bool cancel = false,
  }) async {
    writesWithVersions.add((existing?['updated_at'] as String?, cancel));
    await nextBookingWrite?.future;
    booking = cancel
        ? null
        : {
            'id': 'booking',
            'machine_id': machine,
            'start_date': isoDate(start),
            'end_date': isoDate(end),
            'remarks': remarks,
            'updated_at': 'version-${writesWithVersions.length}',
          };
    scheduleEvents.add(writesWithVersions.length);
  }

  @override
  Future<List<RowData>> scheduleUpdates() async => [];
}

Future<void> _show(
  WidgetTester tester,
  MillData repository,
  Widget screen, {
  ThemeData? theme,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [millDataProvider.overrideWithValue(repository)],
      child: MaterialApp(
        theme: theme,
        home: Scaffold(body: screen),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final role in const [StaffRole.admin, StaffRole.manager]) {
    testWidgets('${role.label} toggles a schedule immediately and saves it', (
      tester,
    ) async {
      final store = _BookingData(role);
      addTearDown(store.statusEvents.close);
      addTearDown(store.scheduleEvents.close);
      await _show(tester, store, ScheduleScreen(role: role));
      final today = indiaToday();
      final cell = find.byKey(ValueKey('schedule-1-${isoDate(today)}'));
      Finder background(Color color) => find.ancestor(
        of: cell,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Container &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).color == color,
        ),
      );
      Color? foreground() =>
          tester.widget<TextButton>(cell).style!.foregroundColor!.resolve({});
      expect(background(const Color(0xFFEAF1FC)), findsOneWidget);
      expect(foreground(), const Color(0xFF3568A8));
      final write = store.nextBookingWrite = Completer<void>();
      final press = tester.widget<TextButton>(cell).onPressed!;
      await tester.tap(cell);
      press();
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(store.writesWithVersions, [(null, false)]);
      expect(tester.widget<TextButton>(cell).onPressed, isNull);
      expect(
        find.descendant(of: cell, matching: find.text('Scheduled')),
        findsOneWidget,
      );
      final stale = store.nextBookingRead = Completer<List<RowData>>();
      store.scheduleEvents.add(1);
      await tester.pump();
      write.complete();
      store.nextBookingWrite = null;
      await tester.pumpAndSettle();
      stale.complete([]);
      await tester.pumpAndSettle();
      expect(background(const Color(0xFFDCFCE7)), findsOneWidget);
      expect(foreground(), const Color(0xFF15803D));
      expect(store.booking?['start_date'], isoDate(today));
      expect(store.booking?['end_date'], isoDate(today));
      expect(store.booking?['remarks'], '');
      expect(
        find.descendant(of: cell, matching: find.text('Scheduled')),
        findsOneWidget,
      );

      final failed = store.nextBookingWrite = Completer<void>();
      await tester.tap(cell);
      await tester.pump();
      expect(
        find.descendant(of: cell, matching: find.text('Available')),
        findsOneWidget,
      );
      failed.completeError(const MillError('Could not save the booking.'));
      store.nextBookingWrite = null;
      await tester.pumpAndSettle();
      expect(find.text('Could not save the booking.'), findsOneWidget);
      expect(
        find.descendant(of: cell, matching: find.text('Scheduled')),
        findsOneWidget,
      );

      await tester.tap(cell);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(store.booking, isNull);
      expect(store.writesWithVersions, [
        (null, false),
        ('version-1', true),
        ('version-1', true),
      ]);
      expect(
        find.descendant(of: cell, matching: find.text('Available')),
        findsOneWidget,
      );
      expect(
        find.text('Recent Schedule Updates'),
        role == StaffRole.admin ? findsNothing : findsOneWidget,
      );
    });
  }
  for (final role in const [StaffRole.admin, StaffRole.manager]) {
    testWidgets('${role.label} can request recovery from Change password', (
      tester,
    ) async {
      final repository = _MachineData(role, machines: 0);
      await _show(tester, repository, ProfileScreen(logout: () async {}));
      final change = find.text('Change password');
      await tester.ensureVisible(change);
      await tester.tap(change);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forgot Current Password?'));
      await tester.pumpAndSettle();
      expect(repository.auth.recoveredEmail, 'fixture@example.invalid');
      expect(
        find.textContaining('Check your registered email'),
        findsOneWidget,
      );
    });
  }
  testWidgets('running cards sit in two columns and toggle from anywhere', (
    tester,
  ) async {
    final repository = _MachineData(StaffRole.manager);
    await _show(
      tester,
      repository,
      const MachineScreen(role: StaffRole.manager),
    );
    final one = find.byKey(const ValueKey('machine-card-1'));
    final two = find.byKey(const ValueKey('machine-card-2'));
    final three = find.byKey(const ValueKey('machine-card-3'));
    expect(tester.getTopLeft(one).dy, tester.getTopLeft(two).dy);
    expect(tester.getTopLeft(two).dx, greaterThan(tester.getTopLeft(one).dx));
    expect(tester.getTopLeft(three).dy, greaterThan(tester.getTopLeft(one).dy));
    expect(
      find.descendant(of: one, matching: find.text('DIA 26')),
      findsOneWidget,
    );

    final toggle = find.byKey(const ValueKey('machine-toggle-1'));
    expect(find.byType(CupertinoSwitch), findsNothing);
    expect(find.byType(Switch), findsNothing);
    // The name, DIA and blank card area are all part of the same action.
    await tester.tap(
      find.descendant(of: one, matching: find.text('Machine 1')),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: one, matching: find.text('Running')),
      findsOneWidget,
    );
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.descendant(of: one, matching: find.text('DIA 26')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: one, matching: find.text('Stopped')),
      findsOneWidget,
    );
    await tester.tapAt(tester.getBottomRight(toggle) - const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: one, matching: find.text('Running')),
      findsOneWidget,
    );
    expect(repository.writes, 3);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets(
      'manager cards preserve status colors in ${dark ? 'dark' : 'light'} mode',
      (tester) async {
        final repository = _MachineData(StaffRole.manager, machines: 1);
        addTearDown(repository.statusEvents.close);
        await _show(
          tester,
          repository,
          const MachineScreen(role: StaffRole.manager),
          theme: ThemeData(
            brightness: dark ? Brightness.dark : Brightness.light,
          ),
        );
        final toggle = find.byKey(const ValueKey('machine-toggle-1'));
        void colors(Color background, Color foreground, Color border) {
          final style = tester.widget<TextButton>(toggle).style!;
          for (final states in [
            <WidgetState>{},
            {WidgetState.disabled},
          ]) {
            expect(style.backgroundColor!.resolve(states), background);
            expect(style.foregroundColor!.resolve(states), foreground);
            final shape = style.shape!.resolve(states)!;
            expect(shape.side.color, border);
          }
        }

        colors(
          Color(dark ? 0xFF1E293B : 0xFFF1F5F9),
          Color(dark ? 0xFF94A3B8 : 0xFF64748B),
          Color(dark ? 0xFF475569 : 0xFFCBD5E1),
        );
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        colors(
          Color(dark ? 0xFF153B28 : 0xFFDCFCE7),
          Color(dark ? 0xFF91E6AD : 0xFF15803D),
          Color(dark ? 0xFF2D8050 : 0xFF86EFAC),
        );
      },
    );
  }

  testWidgets(
    'manager ignores rapid taps and old snapshots, and rolls back errors',
    (tester) async {
      final repository = _MachineData(StaffRole.manager, machines: 1);
      addTearDown(repository.statusEvents.close);
      await _show(
        tester,
        repository,
        const MachineScreen(role: StaffRole.manager),
      );
      final toggle = find.byKey(const ValueKey('machine-toggle-1'));
      bool running() => find
          .descendant(of: toggle, matching: find.text('Running'))
          .evaluate()
          .isNotEmpty;

      final stale = repository.nextRead = Completer<List<RowData>>();
      repository.statusEvents.add(null);
      await tester.pump();
      final write = repository.nextWrite = Completer<void>();
      final press = tester.widget<TextButton>(toggle).onPressed!;
      await tester.tap(toggle);
      press();
      await tester.pump();
      expect(running(), isTrue);
      expect(find.text('Running Machines · 1'), findsOneWidget);
      expect(tester.widget<TextButton>(toggle).onPressed, isNull);
      expect(repository.writes, 1);
      write.complete();
      await tester.pump();
      expect(running(), isTrue);

      stale.complete([
        {...repository.records.single, 'running': false, 'status_revision': 0},
      ]);
      repository.nextRead = null;
      repository.statusEvents.add((
        id: 1,
        date: isoDate(indiaToday()),
        status: (running: false, revision: 0),
      ));
      await tester.pumpAndSettle();
      expect(running(), isTrue);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      final failed = repository.nextWrite = Completer<void>();
      await tester.tap(toggle);
      await tester.pump();
      expect(running(), isFalse);
      failed.completeError(const MillError('Could not update fixture.'));
      await tester.pumpAndSettle();
      expect(running(), isTrue);
      expect(find.text('Could not update fixture.'), findsOneWidget);
      expect(find.text('Stopped Machines · 0'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await _show(
        tester,
        repository,
        const MachineScreen(role: StaffRole.manager),
      );
      expect(running(), isTrue);
    },
  );

  testWidgets('admin status follows Realtime and rotates only while running', (
    tester,
  ) async {
    final repository = _MachineData(StaffRole.admin, machines: 1);
    addTearDown(repository.statusEvents.close);
    await _show(tester, repository, const MachineScreen(role: StaffRole.admin));
    final gear = find.descendant(
      of: find.byKey(const ValueKey('machine-card-1')),
      matching: find.byType(RotationTransition),
    );
    double turns() => tester.widget<RotationTransition>(gear).turns.value;
    void send(bool running, int revision) => repository.statusEvents.add((
      id: 1,
      date: isoDate(indiaToday()),
      status: (running: running, revision: revision),
    ));
    expect(find.byType(CupertinoSwitch), findsNothing);
    expect(find.text('Stopped'), findsOneWidget);
    expect(turns(), 0);
    send(true, 2);
    await tester.pump();
    await tester.pump();
    expect(find.text('Running'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(turns(), greaterThan(0));
    send(false, 1);
    await tester.pump();
    expect(find.text('Running'), findsOneWidget);
    send(false, 3);
    await tester.pumpAndSettle();
    expect(find.text('Stopped'), findsOneWidget);
    expect(turns(), 0);
    expect(repository.writes, 0);
  });

  testWidgets('manager card saves synchronize with an independent admin view', (
    tester,
  ) async {
    final repository = _MachineData(StaffRole.manager, machines: 1);
    addTearDown(repository.statusEvents.close);
    await _show(
      tester,
      repository,
      Column(
        children: [
          for (final role in const [StaffRole.admin, StaffRole.manager])
            Expanded(
              child: ProviderScope(
                overrides: [millDataProvider.overrideWithValue(repository)],
                child: MachineScreen(key: ValueKey(role), role: role),
              ),
            ),
        ],
      ),
    );
    final toggle = find.byKey(const ValueKey('machine-toggle-1'));
    final admin = find.byKey(const ValueKey(StaffRole.admin));
    Finder adminStatus(String text) =>
        find.descendant(of: admin, matching: find.text(text));
    expect(adminStatus('Stopped'), findsOneWidget);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(adminStatus('Running'), findsOneWidget);
    expect(repository.writes, 1);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(adminStatus('Stopped'), findsOneWidget);
    expect(repository.writes, 2);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('manager applies the reset and ignores a stale ON event', (
    tester,
  ) async {
    final repository = _MachineData(StaffRole.manager, machines: 1);
    addTearDown(repository.statusEvents.close);
    final machine = repository.records.single;
    machine['running'] = true;
    machine['status_revision'] = 1;
    await _show(
      tester,
      repository,
      const MachineScreen(role: StaffRole.manager),
    );
    final toggle = find.byKey(const ValueKey('machine-toggle-1'));
    bool running() => find
        .descendant(of: toggle, matching: find.text('Running'))
        .evaluate()
        .isNotEmpty;
    expect(running(), isTrue);

    machine['running'] = false;
    machine['status_revision'] = 2;
    repository.statusEvents.add((
      id: 1,
      date: isoDate(indiaToday()),
      status: (running: false, revision: 2),
    ));
    await tester.pumpAndSettle();
    expect(running(), isFalse);
    expect(find.text('Running Machines · 0'), findsOneWidget);
    expect(find.text('Stopped Machines · 1'), findsOneWidget);

    repository.statusEvents.add((
      id: 1,
      date: isoDate(indiaToday()),
      status: (running: true, revision: 1),
    ));
    await tester.pumpAndSettle();
    expect(running(), isFalse);
    expect(repository.writes, 0);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(running(), isTrue);
    expect(repository.writes, 1);
  });

  testWidgets('reset notification shows the slot, count and names', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: EventTile(
            event: {
              'category': 'machine_status',
              'reset_at': '2000-01-02T04:00:00+00:00',
              'subject': {
                'time_label': '9:30 AM',
                'count': 2,
                'machines': ['Machine 1', 'Machine 2'],
              },
            },
          ),
        ),
      ),
    );
    expect(
      find.text('Automatic Machine Status Reset – 9:30 AM IST'),
      findsOneWidget,
    );
    expect(
      find.textContaining('2 running machines have been marked as Stopped.'),
      findsOneWidget,
    );
    expect(find.textContaining('Machine 1, Machine 2'), findsOneWidget);
  });

  testWidgets('admin respects reduced motion for running machines', (
    tester,
  ) async {
    final repository = _MachineData(StaffRole.admin, machines: 1);
    addTearDown(repository.statusEvents.close);
    repository.records.single['running'] = true;
    await _show(
      tester,
      repository,
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true, size: Size(390, 844)),
        child: MachineScreen(role: StaffRole.admin),
      ),
    );
    final gear = tester.widget<RotationTransition>(
      find.descendant(
        of: find.byKey(const ValueKey('machine-card-1')),
        matching: find.byType(RotationTransition),
      ),
    );
    expect(gear.turns.value, 0);
    expect(find.text('Running'), findsOneWidget);
  });

  testWidgets(
    'calendar drops past days at IST midnight and on lifecycle resume',
    (tester) async {
      final repository = _BookingData(StaffRole.manager);
      addTearDown(repository.scheduleEvents.close);
      var instant = DateTime.utc(2026, 11, 30, 18, 29, 58);
      repository.booking = {
        'id': 'existing',
        'machine_id': 1,
        'start_date': '2026-11-29',
        'end_date': '2026-12-04',
        'updated_at': 'version-existing',
      };
      await _show(
        tester,
        repository,
        ScheduleScreen(role: StaffRole.manager, now: () => instant),
      );
      Finder day(String iso) => find.byKey(ValueKey('schedule-date-$iso'));
      expect(day('2026-11-29'), findsNothing);
      expect(day('2026-11-30').hitTestable(), findsOneWidget);
      final first = tester.getTopLeft(day('2026-11-30'));
      instant = instant.add(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(day('2026-11-30'), findsNothing);
      expect(tester.getTopLeft(day('2026-12-01')), first);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('schedule-1-2026-12-01')),
          matching: find.text('Scheduled'),
        ),
        findsOneWidget,
      );
      expect(repository.writesWithVersions, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      instant = instant.add(const Duration(days: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(day('2026-12-01'), findsNothing);
      expect(tester.getTopLeft(day('2026-12-02')), first);
      instant = instant.add(const Duration(days: 1));
      repository.scheduleEvents.add(2);
      await tester.pumpAndSettle();
      expect(day('2026-12-02'), findsNothing);
      expect(tester.getTopLeft(day('2026-12-03')), first);
    },
  );

  testWidgets('Admin schedule opens at today with a fixed machine column', (
    tester,
  ) async {
    final repository = _MachineData(StaffRole.admin, machines: 1);
    addTearDown(repository.statusEvents.close);
    await _show(
      tester,
      repository,
      const ScheduleScreen(role: StaffRole.admin),
    );
    final today = indiaToday();
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final header = find.byKey(ValueKey('schedule-date-${isoDate(today)}'));
    final machine = find.text('Machine / DIA');
    final fixed = tester.getCenter(machine);
    final initialDatePosition = tester.getTopLeft(header);
    expect(header.hitTestable(), findsOneWidget);
    expect(
      find.byKey(ValueKey('schedule-date-${isoDate(yesterday)}')),
      findsNothing,
    );
    await tester.drag(header, const Offset(-150, 0));
    await tester.pumpAndSettle();
    expect(tester.getCenter(machine), fixed);
    expect(tester.getTopLeft(header).dx, lessThan(initialDatePosition.dx));
    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(header), initialDatePosition);
    final previous = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Previous month',
    );
    expect(tester.widget<IconButton>(previous).onPressed, isNull);
    await tester.tap(find.byTooltip('Next month'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(
        ValueKey(
          'schedule-date-${isoDate(DateTime(today.year, today.month + 1))}',
        ),
      ),
      findsOneWidget,
    );
    expect(header.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(header), initialDatePosition);
    await tester.tap(previous);
    await tester.pumpAndSettle();
    expect(header.hitTestable(), findsOneWidget);
    expect(tester.widget<IconButton>(previous).onPressed, isNull);
  });

  testWidgets(
    'admin profile blocks show the column register and require a DIA',
    (tester) async {
      final repository = _MachineData(StaffRole.admin, machines: 0);
      addTearDown(repository.registryEvents.close);
      await _show(tester, repository, ProfileScreen(logout: () async {}));
      expect(find.text('Profile details'), findsOneWidget);
      expect(find.text('Account settings'), findsOneWidget);
      expect(find.text('Staff accounts'), findsOneWidget);
      final addMachine = find.text('Add Machine');
      await tester.ensureVisible(addMachine);
      await tester.tap(addMachine);
      await tester.pumpAndSettle();

      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), 'KIT-4');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a DIA label of up to 40 characters.'),
        findsOneWidget,
      );

      await tester.enterText(fields.at(1), '34A');
      await tester.enterText(fields.at(3), 'Fine gauge');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.byType(DataTable), findsOneWidget);
      expect(find.text('KIT-4'), findsOneWidget);
      expect(find.text('34A'), findsOneWidget);
      expect(find.text('Fine gauge'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
