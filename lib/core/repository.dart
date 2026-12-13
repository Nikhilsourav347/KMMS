import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth.dart';
import 'domain.dart';

export 'auth.dart' show friendlyError;

final millDataProvider = Provider<MillData?>((ref) => null);

final repositoryProvider = Provider<MillData>(
  (ref) => ref.watch(millDataProvider)!,
);

enum Dataset { machines, schedule, jobs, production, notifications, operators }

final operatorOperationsProvider = Provider<OperatorOperations?>((ref) {
  final repository = ref.watch(millDataProvider);
  return repository is OperatorOperations
      ? repository as OperatorOperations
      : null;
});

final operationsProvider = Provider<StaffOperations?>((ref) {
  final repository = ref.watch(millDataProvider);
  return repository is StaffOperations ? repository as StaffOperations : null;
});

final inboxProvider = FutureProvider.autoDispose<RowData>((ref) {
  ref.watch(
    revisionsProvider(Dataset.notifications).select((update) => update.value),
  );
  return ref.watch(operationsProvider)!.inbox();
});

final scheduleUpdatesProvider = FutureProvider.autoDispose<List<RowData>>((
  ref,
) {
  ref.watch(
    revisionsProvider(Dataset.notifications).select((update) => update.value),
  );
  return ref.watch(operationsProvider)!.scheduleUpdates();
});

final revisionsProvider = StreamProvider.autoDispose.family<int, Dataset>(
  (ref, dataset) => ref.watch(repositoryProvider).updates(dataset),
);

final registeredMachinesProvider = FutureProvider.autoDispose<List<RowData>>((
  ref,
) {
  ref.watch(
    revisionsProvider(Dataset.machines).select((update) => update.value),
  );
  return ref
      .watch(repositoryProvider)
      .registeredMachines()
      .then((machines) => [...machines]..sort(compareMachineDias));
});

final activeDiasProvider = Provider.autoDispose<AsyncValue<List<String>>>(
  (ref) => ref
      .watch(registeredMachinesProvider)
      .whenData(
        (machines) => sortedDias(
          machines.map(machineDiaValue).nonNulls,
          ribDias: registeredRibDias(machines),
        ),
      ),
);

final ribDiasProvider = Provider.autoDispose<Set<String>>(
  (ref) => registeredRibDias(
    ref.watch(registeredMachinesProvider).value ?? const [],
  ),
);

final jobsProvider = FutureProvider.autoDispose<List<RowData>>((ref) {
  ref.watch(revisionsProvider(Dataset.jobs).select((update) => update.value));
  return ref.watch(repositoryProvider).jobs();
});

final programsProvider = FutureProvider.autoDispose
    .family<List<RowData>, String>((ref, jobId) {
      ref.watch(
        revisionsProvider(Dataset.jobs).select((update) => update.value),
      );
      return ref.watch(repositoryProvider).programs(jobId);
    });

typedef MachineScheduleRow = ({RowData machine, Set<String> bookedDates});

typedef MachineStatus = ({bool running, int revision});
typedef MachineStatusUpdate = ({int id, String date, MachineStatus status});

abstract interface class StaffOperations {
  Future<List<RowData>> bookings(DateTime first, DateTime last);
  Future<void> saveBooking(
    int machine,
    DateTime start,
    DateTime end,
    String remarks, {
    RowData? existing,
    bool cancel = false,
  });
  Future<bool> removeJob(RowData job);
  Future<void> deleteProduction(RowData entry);
  Future<void> completeProgram(RowData program, String reason);
  Future<void> reopenProgram(RowData program, String reason);
  Future<RowData> inbox();
  Future<void> markRead({int? id, int? through});
  Future<List<RowData>> scheduleUpdates();
}

abstract interface class OperatorOperations {
  Future<void> saveOwnOperator({
    required String name,
    String details = '',
    Uint8List? photo,
  });
  Future<RowData> operatorWorkspace({DateTime? date, Shift? shift});
  Future<RowData> createOperator({
    required String name,
    required String phone,
    String details = '',
    Uint8List? photo,
  });
  Future<void> saveOperator({
    required RowData operator,
    required String name,
    required String phone,
    String details = '',
    required bool enabled,
    Uint8List? photo,
  });
  Future<RowData> resetOperatorPassword(String operatorId);
  Future<void> assignOperator({
    required String operatorId,
    required int machineId,
    required String programId,
    required DateTime date,
    required Shift shift,
    String? assignmentId,
    DateTime? startsAt,
    DateTime? endsAt,
  });
  Future<void> endOperatorAssignment(String assignmentId);
  Future<void> saveRoll({
    required String assignmentId,
    RowData? existing,
    required int weightGrams,
  });
  Future<void> submitRolls(String assignmentId);
  Future<void> reviewRolls({
    required String submissionId,
    required bool approve,
    String message = '',
    RowData? expectedSubmission,
    int? expectedProduction,
  });
  Future<void> editApproval({
    required RowData submission,
    required List<RowData> rolls,
    required String reason,
  });
  Future<void> cancelApproval({
    required RowData submission,
    required String reason,
  });
}

abstract interface class MillData {
  MillAuth get auth;
  Stream<int> updates(Dataset dataset);
  // A null event requests a full snapshot after reconnects or registry changes.
  Stream<MachineStatusUpdate?> get machineStatusUpdates;
  Future<void> close();
  Future<List<RowData>> registeredMachines();
  Future<void> saveMachine({
    int? id,
    required String number,
    required String dia,
    String type = '',
    String specifications = '',
  });
  Future<bool> removeMachine(int id);
  Future<List<RowData>> machineDay(DateTime date);
  Future<MachineStatus> setRunning(int id, DateTime date, bool running);
  Future<List<MachineScheduleRow>> machineSchedule(
    DateTime first,
    DateTime last,
  );
  Future<void> scheduleMachine(int id, DateTime date);
  Future<void> cancelMachineSchedule(int id, DateTime date);
  Future<List<RowData>> names(String table);
  Future<void> saveJob({
    RowData? existing,
    required DateTime date,
    required String number,
    required String party,
    required String yarn,
    required List<RowData> programs,
  });
  Future<List<RowData>> jobs();
  Future<List<RowData>> programs(String jobId);
  Future<List<RowData>> productionChoices();
  Future<RowData> productionSheet(String jobId, DateTime date, Shift shift);
  Future<RowData> saveProduction(
    String jobId,
    DateTime date,
    Shift shift,
    List<RowData> lines,
  );
  Future<RowData> report({
    DateTime? start,
    DateTime? end,
    Shift? shift,
    String? jobId,
    String? dia,
  });
  Future<RowData> productionReport({
    DateTime? start,
    DateTime? end,
    Shift? shift,
    String? partyId,
    String? jobId,
    String? dia,
  });
  Future<RowData> reportOptions({String? partyId, DateTime? date});
}
