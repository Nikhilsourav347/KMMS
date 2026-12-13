// Local sample-data adapter for reviewing the real application screens.
// Passwords and records here are disposable fixtures, never company accounts.
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ukm/core/auth.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/repository.dart';

class LocalOperatorPreview
    implements MillData, StaffOperations, OperatorOperations {
  LocalOperatorPreview._(this._preferences, this._data) {
    _auth = _LocalAuth(this);
  }

  static const _key = 'kmms_operator_local_review_v1';
  final SharedPreferences _preferences;
  RowData _data;
  late final _LocalAuth _auth;
  @override
  MillAuth get auth => _auth;
  final _events = StreamController<(Dataset, int)>.broadcast();
  final _statusEvents = StreamController<MachineStatusUpdate?>.broadcast();
  int _revision = 0;
  Timer? _poll;
  bool _saving = false;
  String? _lastSaved;

  static Future<LocalOperatorPreview> open({bool watch = true}) async {
    final preferences = await SharedPreferences.getInstance();
    final saved = preferences.getString(_key);
    final data = jsonDecode(saved ?? jsonEncode(_seed())) as RowData;
    final store = LocalOperatorPreview._(preferences, data);
    for (final operator in store._rows('operators')) {
      final legacyPassword = operator.remove('password') as String?;
      if (legacyPassword != null) store._setPassword(operator, legacyPassword);
      operator.putIfAbsent('password_change_required', () => false);
    }
    for (final submission in store._rows('submissions')) {
      submission.putIfAbsent(
        'rolls',
        () => [
          for (final roll
              in store
                  ._rows('rolls')
                  .where((row) => row['submission_id'] == submission['id']))
            {...roll},
        ],
      );
      submission.putIfAbsent('reviews', () => <RowData>[]);
      submission.putIfAbsent(
        'version',
        () => submission['reviewed_at'] ?? submission['created_at'],
      );
      if (submission['state'] == 'approved') {
        submission.putIfAbsent(
          'original_approved_kg',
          () => submission['weight_kg'],
        );
        submission.putIfAbsent('approved_at', () => submission['reviewed_at']);
        submission.putIfAbsent(
          'approved_by_name',
          () => 'Unknown (legacy approval)',
        );
      }
    }
    await store._persist();
    if (watch) {
      store._poll = Timer.periodic(const Duration(seconds: 1), (_) async {
        if (store._saving) return;
        await preferences.reload();
        final value = preferences.getString(_key);
        if (value != null && value != store._lastSaved) {
          store._lastSaved = value;
          store._data = jsonDecode(value) as RowData;
          store._emit();
        }
      });
    }
    return store;
  }

  static RowData _seed() => {
    'sequence': 0,
    'session': null,
    'operators': <RowData>[],
    'assignments': <RowData>[],
    'rolls': <RowData>[],
    'submissions': <RowData>[],
    'entries': <RowData>[],
    'bookings': <RowData>[],
    'machines': [
      {'id': 1, 'name': 'Machine 01', 'number': '01', 'dia': '26'},
      {'id': 2, 'name': 'Machine 02', 'number': '02', 'dia': '30'},
      {'id': 3, 'name': 'Machine 03', 'number': '03', 'dia': '32 RIB'},
    ],
    'jobs': [
      {
        'id': 'local-job-368',
        'job_number': '368',
        'party': 'ARK Garments (sample)',
        'party_id': 'local-party-ark',
        'job_date': isoDate(indiaToday()),
        'yarn': '30s Cotton',
      },
      {
        'id': 'local-job-369',
        'job_number': '369',
        'party': 'Sample Textile Works',
        'party_id': 'local-party-textile',
        'job_date': isoDate(indiaToday()),
        'yarn': 'Cotton / Lycra',
      },
    ],
    'programs': [
      for (final (id, job, dia, position, design, ordered) in [
        ('local-program-26', 'local-job-368', '26', 1, 'Single Jersey', 1600),
        ('local-program-26-extra', 'local-job-368', '26', 2, 'Loop Knit', 800),
        ('local-program-30', 'local-job-368', '30', 3, 'Single Jersey', 1200),
        ('local-program-rib', 'local-job-369', '32 RIB', 1, 'Lycra Rib', 600),
      ])
        {
          'id': id,
          'job_id': job,
          'dia': dia,
          'position': position,
          'specification': design,
          'loop_length': '2.8',
          'ordered_kg': ordered,
          'remarks': 'Maintain uniform roll weight',
          'completed': false,
        },
    ],
  };

  List<RowData> _rows(String name) => (_data[name] as List).cast<RowData>();
  String _id(String prefix) =>
      '$prefix-${_data['sequence'] = (_data['sequence'] as int) + 1}';
  String _version() => DateTime.now().toUtc().toIso8601String();

  // This verifier belongs only to disposable browser review records.
  // Hosted account passwords are handled by Supabase Auth.
  String _passwordDigest(String password, String salt) {
    final hmac = Hmac(sha256, utf8.encode(password));
    var block = hmac.convert([...base64Url.decode(salt), 0, 0, 0, 1]).bytes;
    final digest = List<int>.of(block);
    for (var iteration = 1; iteration < 10000; iteration++) {
      block = hmac.convert(block).bytes;
      for (var index = 0; index < digest.length; index++) {
        digest[index] ^= block[index];
      }
    }
    return base64Url.encode(digest);
  }

  void _setPassword(RowData operator, String password) {
    final salt = base64Url.encode(
      List.generate(16, (_) => Random.secure().nextInt(256)),
    );
    operator['password_salt'] = salt;
    operator['password_hash'] = _passwordDigest(password, salt);
    operator.remove('password');
  }

  bool _matchesPassword(RowData operator, String password) =>
      _passwordDigest(password, operator['password_salt'] as String) ==
      operator['password_hash'];
  RowData _get(String name, Object? id) => _rows(name).firstWhere(
    (row) => row['id'] == id,
    orElse: () => throw const MillError('This record is unavailable.'),
  );
  void _staff() {
    if (auth.currentStaff == null ||
        auth.currentStaff!.role == StaffRole.operator) {
      throw const MillError('Admin or Manager access is required.');
    }
  }

  void _manager() {
    if (auth.currentStaff?.role != StaffRole.manager) {
      throw const MillError('Manager access is required.');
    }
  }

  String get _operatorId {
    final id = _auth.userId;
    if (auth.currentStaff?.role != StaffRole.operator ||
        id == null ||
        _get('operators', id)['enabled'] != true) {
      throw const MillError('An active Operator account is required.');
    }
    if (_get('operators', id)['password_change_required'] == true) {
      throw const MillError(
        'Change your temporary password before recording production.',
      );
    }
    return id;
  }

  RowData _owned(String assignmentId) {
    final assignment = _get('assignments', assignmentId);
    if (assignment['operator_id'] != _operatorId) {
      throw const MillError('This assignment is unavailable.');
    }
    return assignment;
  }

  void _emit() {
    for (final dataset in Dataset.values) {
      if (!_events.isClosed) _events.add((dataset, ++_revision));
    }
  }

  Future<void> _persist() async {
    _saving = true;
    try {
      final value = jsonEncode(_data);
      await _preferences.setString(_key, value);
      _lastSaved = value;
    } finally {
      _saving = false;
    }
  }

  Future<void> _changed() async {
    await _persist();
    _emit();
  }

  @override
  Stream<int> updates(Dataset dataset) => _events.stream
      .where((event) => event.$1 == dataset)
      .map((event) => event.$2);
  @override
  Stream<MachineStatusUpdate?> get machineStatusUpdates => _statusEvents.stream;
  @override
  Future<void> close() async {
    _poll?.cancel();
    await _events.close();
    await _statusEvents.close();
    await _auth._events.close();
  }

  int _produced(String programId) => _rows('entries')
      .where((entry) => entry['program_id'] == programId)
      .fold(0, (sum, entry) => sum + grams(entry['quantity_kg']));
  RowData _program(RowData row) {
    final produced = _produced(row['id'] as String);
    final ordered = grams(row['ordered_kg']);
    final completed = row['completed'] == true;
    return {
      ...row,
      'produced_kg': kg(produced),
      'balance_kg': kg(completed ? 0 : max(ordered - produced, 0)),
      'pending_kg': kg(completed ? 0 : max(ordered - produced, 0)),
      'ready': !completed && produced >= ordered * .9,
      'loss_kg': kg(completed ? max(ordered - produced, 0) : 0),
      'excess_kg': kg(max(produced - ordered, 0)),
      'has_history': _rows(
        'entries',
      ).any((entry) => entry['program_id'] == row['id']),
    };
  }

  RowData _assignment(RowData row) {
    final program = _program(_get('programs', row['program_id']));
    final job = _get('jobs', program['job_id']);
    final machine = _get('machines', row['machine_id']);
    final operator = _get('operators', row['operator_id']);
    final approved = _rows('rolls')
        .where(
          (roll) =>
              roll['assignment_id'] == row['id'] && roll['state'] == 'approved',
        )
        .fold(0, (sum, roll) => sum + grams(roll['weight_kg']));
    return {
      ...job,
      ...program,
      ...row,
      'program_id': program['id'],
      'operator_name': operator['name'],
      'machine_name': machine['name'],
      'dia': machineDiaValue(machine),
      'approved_kg': kg(approved),
      'current_ordered_kg': program['ordered_kg'],
      'mobile': operator['phone'],
      'active': _sessionActive(row) && operator['enabled'] != false,
      'machine_running': machine['running'] == true,
      'total_rolls': _rows(
        'rolls',
      ).where((r) => r['assignment_id'] == row['id']).length,
      'submitted_kg': kg(
        _rows('submissions')
            .where(
              (s) =>
                  s['assignment_id'] == row['id'] &&
                  ['submitted', 'approved'].contains(s['state']),
            )
            .fold<int>(0, (sum, s) => sum + grams(s['weight_kg'])),
      ),
    };
  }

  @override
  Future<RowData> operatorWorkspace({DateTime? date, Shift? shift}) async {
    final operator = auth.currentStaff?.role == StaffRole.operator;
    if (!operator) _staff();
    await _expireSessions();
    final own = operator ? _operatorId : null;
    final assignments = _rows('assignments')
        .where(
          (row) =>
              (own == null || row['operator_id'] == own) &&
              (date == null || row['date'] == isoDate(date)) &&
              (shift == null || row['shift'] == shift.name),
        )
        .toList();
    final ids = assignments.map((row) => row['id']).toSet();
    return {
      'server_now': _version(),
      'reservations': [
        for (final row in _rows('assignments'))
          if (row['ended_at'] == null) {...row},
      ],
      'operators': [
        for (final row in _rows('operators'))
          if (own == null || row['id'] == own)
            {...row}
              ..remove('password')
              ..remove('password_hash')
              ..remove('password_salt'),
      ],
      'assignments': assignments.map(_assignment).toList(),
      'rolls': [
        for (final row in _rows('rolls'))
          if (ids.contains(row['assignment_id']))
            {
              ...row,
              'editable':
                  ['open', 'correction'].contains(row['state']) &&
                  _sessionActive(_get('assignments', row['assignment_id'])),
            },
      ],
      'submissions': [
        for (final row in _rows('submissions'))
          if (ids.contains(row['assignment_id']))
            {
              ..._assignment(_get('assignments', row['assignment_id'])),
              ...row,
              'version': row['version'] ?? row['reviewed_at'],
              'effective_approved_kg': row['state'] == 'approved'
                  ? row['weight_kg']
                  : '0',
              'total_rolls': rows(row['rolls']).isNotEmpty
                  ? rows(row['rolls']).length
                  : _rows('rolls')
                        .where((roll) => roll['submission_id'] == row['id'])
                        .length,
              'reviews': row['reviews'] ?? <RowData>[],
              'rolls':
                  row['rolls'] ??
                  [
                    for (final roll in _rows('rolls'))
                      if (roll['submission_id'] == row['id'])
                        {
                          ...roll,
                          'editable': [
                            'open',
                            'correction',
                          ].contains(roll['state']),
                        },
                  ],
            },
      ],
      'machines': operator ? <RowData>[] : await registeredMachines(),
      'programs': operator
          ? <RowData>[]
          : [
              for (final row in _rows('programs'))
                {
                  ..._get('jobs', row['job_id']),
                  ..._program(row),
                  'program_id': row['id'],
                },
            ],
    };
  }

  @override
  Future<RowData> createOperator({
    required String name,
    required String phone,
    String details = '',
    Uint8List? photo,
  }) async {
    _manager();
    final mobile = phone.replaceAll(RegExp(r'\D'), '');
    if (name.trim().isEmpty || mobile.length < 10 || mobile.length > 15) {
      throw const MillError('Enter an operator name and valid mobile number.');
    }
    if (_rows('operators').any((row) => row['phone'] == mobile)) {
      throw const MillError('An operator already uses this mobile number.');
    }
    final password = initialOperatorPassword(name, mobile);
    final id = _id('operator');
    final operator = <String, dynamic>{
      'id': id,
      'name': name.trim(),
      'full_name': name.trim(),
      'phone': mobile,
      'login': mobile,
      'details': details,
      'enabled': true,
      'disabled_at': null,
      'password_change_required': true,
      'photo_url': photo == null
          ? null
          : 'data:image/jpeg;base64,${base64Encode(photo)}',
    };
    _setPassword(operator, password);
    _rows('operators').add(operator);
    await _changed();
    return {
      'operator_id': id,
      'phone': mobile,
      'login': mobile,
      'password': password,
      'email': '$mobile@operators.kmms.invalid',
    };
  }

  @override
  Future<RowData> resetOperatorPassword(String operatorId) async {
    _manager();
    final row = _get('operators', operatorId);
    final password = initialOperatorPassword(
      row['name'] as String,
      row['login'] as String,
    );
    _setPassword(row, password);
    row['password_change_required'] = true;
    await _changed();
    return {
      'operator_id': operatorId,
      'phone': row['phone'],
      'login': row['login'],
      'password': password,
    };
  }

  @override
  Future<void> saveOperator({
    required RowData operator,
    required String name,
    required String phone,
    String details = '',
    required bool enabled,
    Uint8List? photo,
  }) async {
    _manager();
    final row = _get('operators', operator['id']);
    final mobile = phone.replaceAll(RegExp(r'\D'), '');
    if (name.trim().isEmpty ||
        mobile.length < 10 ||
        mobile.length > 15 ||
        _rows('operators').any(
          (other) => other['id'] != row['id'] && other['phone'] == mobile,
        )) {
      throw const MillError('Enter a name and unique valid mobile number.');
    }
    row.addAll({
      'name': name.trim(),
      'full_name': name.trim(),
      'phone': mobile,
      'details': details,
      'enabled': enabled,
      'disabled_at': enabled ? null : _version(),
      if (photo != null)
        'photo_url': 'data:image/jpeg;base64,${base64Encode(photo)}',
    });
    await _changed();
  }

  @override
  Future<void> assignOperator({
    required String operatorId,
    required int machineId,
    required String programId,
    required DateTime date,
    required Shift shift,
    String? assignmentId,
    DateTime? startsAt,
    DateTime? endsAt,
  }) async {
    _manager();
    await _expireSessions();
    final start =
        startsAt?.toUtc() ??
        DateTime.now().toUtc().subtract(const Duration(seconds: 1));
    final end = endsAt?.toUtc() ?? start.add(const Duration(hours: 4));
    if (!end.isAfter(start) || !end.isAfter(DateTime.now())) {
      throw const MillError('Select a later end time that has not passed.');
    }
    if (_get('operators', operatorId)['enabled'] != true) {
      throw const MillError('This operator is inactive.');
    }
    final program = _get('programs', programId);
    final machine = _get('machines', machineId);
    if (program['completed'] == true ||
        machineDiaValue(machine) != program['dia']) {
      throw const MillError('Choose an open program matching the machine DIA.');
    }
    if (_rows('assignments').any(
      (row) =>
          row['id'] != assignmentId &&
          row['machine_id'] == machineId &&
          row['ended_at'] == null &&
          DateTime.parse(row['scheduled_start'] as String).isBefore(end) &&
          start.isBefore(DateTime.parse(row['scheduled_end'] as String)),
    )) {
      throw const MillError(
        'This machine is already assigned during the selected time interval.',
      );
    }
    if (assignmentId != null) {
      final previous = _get('assignments', assignmentId);
      _finishSession(previous, 'reassigned');
    }
    _rows('assignments').add({
      'id': _id('assignment'),
      'operator_id': operatorId,
      'machine_id': machineId,
      'program_id': programId,
      'date': isoDate(date),
      'production_date': isoDate(date),
      'shift': shift.name,
      'ended_at': null,
      'scheduled_start': start.toIso8601String(),
      'scheduled_end': end.toIso8601String(),
      'status': start.isAfter(DateTime.now()) ? 'scheduled' : 'active',
    });
    await _changed();
  }

  @override
  Future<void> endOperatorAssignment(String assignmentId) async {
    _manager();
    _finishSession(_get('assignments', assignmentId), 'manual');
    await _changed();
  }

  @override
  Future<void> saveRoll({
    required String assignmentId,
    RowData? existing,
    required int weightGrams,
  }) async {
    await _expireSessions();
    final assignment = _owned(assignmentId);
    if (!_sessionActive(assignment)) {
      throw const MillError('This assignment is not active.');
    }
    if (weightGrams <= 0 || weightGrams >= 1000000000000) {
      throw const MillError('Enter a positive roll weight below 1 billion kg.');
    }
    final pendingWeight = _rows('rolls')
        .where(
          (row) =>
              row['assignment_id'] == assignmentId &&
              row['id'] != existing?['id'] &&
              ['open', 'correction'].contains(row['state']),
        )
        .fold<int>(0, (sum, row) => sum + grams(row['weight_kg']));
    if (pendingWeight + weightGrams >= 1000000000000) {
      throw const MillError(
        'Submit existing pending rolls before increasing their combined weight beyond the supported limit.',
      );
    }
    if (existing == null) {
      if (assignment['ended_at'] != null ||
          _get('programs', assignment['program_id'])['completed'] == true) {
        throw const MillError(
          'This assignment is no longer open for new rolls.',
        );
      }
      final count = _rows('rolls')
          .where((row) => row['assignment_id'] == assignmentId)
          .fold(0, (highest, row) => max(highest, row['roll_number'] as int));
      _rows('rolls').add({
        'id': _id('roll'),
        'assignment_id': assignmentId,
        'roll_number': count + 1,
        'weight_kg': kg(weightGrams),
        'state': 'open',
        'submission_id': null,
        'updated_at': _version(),
        'created_at': _version(),
      });
    } else {
      final row = _get('rolls', existing['id']);
      if (row['assignment_id'] != assignmentId ||
          !['open', 'correction'].contains(row['state']) ||
          existing['updated_at'] != row['updated_at']) {
        throw const MillError(
          'This roll cannot be edited. Reload the roll list.',
        );
      }
      row.addAll({'weight_kg': kg(weightGrams), 'updated_at': _version()});
    }
    await _changed();
  }

  @override
  Future<void> submitRolls(String assignmentId) async {
    await _expireSessions();
    if (!_sessionActive(_owned(assignmentId))) {
      throw const MillError('This assignment is not active.');
    }
    if (!_rows('rolls').any(
      (row) =>
          row['assignment_id'] == assignmentId &&
          ['open', 'correction'].contains(row['state']),
    )) {
      throw const MillError('There are no new rolls to submit.');
    }
    _submitPending(assignmentId);
    await _changed();
  }

  bool _sessionActive(RowData assignment) =>
      assignment['ended_at'] == null &&
      assignment['scheduled_start'] != null &&
      !DateTime.parse(
        assignment['scheduled_start'] as String,
      ).isAfter(DateTime.now()) &&
      DateTime.parse(
        assignment['scheduled_end'] as String,
      ).isAfter(DateTime.now());

  void _finishSession(RowData assignment, String method) {
    if (assignment['ended_at'] != null) return;
    _submitPending(assignment['id'] as String);
    final end = DateTime.tryParse('${assignment['scheduled_end']}');
    assignment.addAll({
      'ended_at': end != null && !end.isAfter(DateTime.now())
          ? end.toIso8601String()
          : _version(),
      'status': 'ended',
      'end_method': end != null && !end.isAfter(DateTime.now())
          ? 'expired'
          : method,
      'ended_by': auth.currentStaff?.role == StaffRole.manager
          ? auth.currentStaff!.name
          : null,
    });
  }

  Future<void> _expireSessions() async {
    var changed = false;
    for (final assignment in _rows('assignments')) {
      final end = DateTime.tryParse('${assignment['scheduled_end']}');
      if (assignment['ended_at'] == null &&
          (end == null || !end.isAfter(DateTime.now()))) {
        _finishSession(assignment, end == null ? 'legacy' : 'expired');
        changed = true;
      }
    }
    if (changed) await _changed();
  }

  void _submitPending(String assignmentId) {
    final eligible = _rows('rolls')
        .where(
          (row) =>
              row['assignment_id'] == assignmentId &&
              ['open', 'correction'].contains(row['state']),
        )
        .toList();
    if (eligible.isEmpty) return;
    final id = _id('submission');
    final weight = eligible.fold(
      0,
      (sum, row) => sum + grams(row['weight_kg']),
    );
    _rows('submissions').add({
      'id': id,
      'assignment_id': assignmentId,
      'state': 'submitted',
      'weight_kg': kg(weight),
      'message': '',
      'created_at': _version(),
      'rolls': [
        for (final roll in eligible) {...roll},
      ],
      'reviews': <RowData>[],
    });
    for (final row in eligible) {
      row.addAll({'submission_id': id, 'state': 'submitted'});
    }
  }

  @override
  Future<void> reviewRolls({
    required String submissionId,
    required bool approve,
    String message = '',
    RowData? expectedSubmission,
    int? expectedProduction,
  }) async {
    _manager();
    final submission = _get('submissions', submissionId);
    if (submission['state'] == 'approved' && approve) return;
    if (approve &&
        expectedProduction != null &&
        (_produced(
                  _get('assignments', submission['assignment_id'])['program_id']
                      as String,
                ) !=
                expectedProduction ||
            (submission['version'] ?? submission['reviewed_at']) !=
                expectedSubmission?['version'])) {
      throw const MillError(
        'Official production changed. Review the latest quantities and approve again.',
      );
    }
    if (submission['state'] != 'submitted') {
      throw const MillError('This submission has already been reviewed.');
    }
    if (!approve && message.trim().isEmpty) {
      throw const MillError('Enter a concise correction message.');
    }
    final assignment = _get('assignments', submission['assignment_id']);
    if (approve &&
        _get('programs', assignment['program_id'])['completed'] == true) {
      throw const MillError(
        'This program is completed. Reopen it before approval.',
      );
    }
    final submitted = _rows(
      'rolls',
    ).where((row) => row['submission_id'] == submissionId).toList();
    final weight = submitted.fold(
      0,
      (sum, row) => sum + grams(row['weight_kg']),
    );
    submission.addAll({
      'state': approve ? 'approved' : 'correction',
      'message': message.trim(),
      'reviewed_at': _version(),
      'weight_kg': kg(weight),
      'version': _version(),
      'reviewed_by_name': auth.currentStaff!.name,
      if (approve) 'approved_by_name': auth.currentStaff!.name,
      if (approve) 'approved_at': _version(),
      if (approve) 'original_approved_kg': kg(weight),
    });
    for (final row in submitted) {
      row['state'] = approve ? 'approved' : 'correction';
    }
    if (approve) {
      final entry = _entryFor(
        assignment['program_id'] as String,
        assignment['date'] as String,
        assignment['shift'] as String,
      );
      final old = grams(entry['approved_operator_kg']);
      entry.addAll({
        'approved_operator_kg': kg(old + weight),
        'quantity_kg': kg(grams(entry['manual_kg']) + old + weight),
        'updated_at': _version(),
      });
    }
    await _changed();
  }

  @override
  Future<void> editApproval({
    required RowData submission,
    required List<RowData> rolls,
    required String reason,
  }) async {
    _manager();
    final saved = _get('submissions', submission['id']);
    if (saved['state'] != 'approved') {
      throw const MillError('This approval is no longer active.');
    }
    final originals = rows(saved['rolls']);
    final changes = <String, int>{};
    for (final roll in rolls) {
      final weight = parseGrams(roll['weight_kg'].toString());
      if (weight == null ||
          weight <= 0 ||
          weight >= 1000000000000 ||
          changes.containsKey(roll['id'])) {
        throw const MillError('Enter valid individual roll weights.');
      }
      changes[roll['id'] as String] = weight;
    }
    if (changes.length != originals.length ||
        originals.any((roll) => !changes.containsKey(roll['id']))) {
      throw const MillError('Preserve the original roll records.');
    }
    final corrected = changes.values.fold<int>(
      0,
      (sum, weight) => sum + weight,
    );
    final old = grams(saved['weight_kg']);
    if (saved['version'] != submission['version']) {
      if (corrected == old &&
          originals.every(
            (roll) => changes[roll['id']] == grams(roll['weight_kg']),
          )) {
        return;
      }
      throw const MillError('Approval changed. Reload its latest details.');
    }
    if (reason.trim().isEmpty || reason.length > 1000) {
      throw const MillError('Enter a correction reason.');
    }
    final assignment = _get('assignments', saved['assignment_id']);
    if (_get('programs', assignment['program_id'])['completed'] == true) {
      throw const MillError(
        'Ask an Admin to reopen this completed program before correcting approval.',
      );
    }
    final updated = [
      for (final roll in originals)
        {...roll, 'weight_kg': kg(changes[roll['id']]!)},
    ];
    _recordReview(saved, 'edited', old, corrected, reason, originals, updated);
    saved['rolls'] = updated;
    for (final roll in _rows(
      'rolls',
    ).where((roll) => roll['submission_id'] == saved['id'])) {
      roll['weight_kg'] = kg(changes[roll['id']]!);
      roll['updated_at'] = _version();
    }
    _adjustApproval(saved, assignment, corrected - old);
    saved['weight_kg'] = kg(corrected);
    saved['version'] = _version();
    await _changed();
  }

  @override
  Future<void> cancelApproval({
    required RowData submission,
    required String reason,
  }) async {
    _manager();
    final saved = _get('submissions', submission['id']);
    if (saved['state'] == 'cancelled') return;
    if (saved['state'] != 'approved' ||
        saved['version'] != submission['version']) {
      throw const MillError('Approval changed. Reload its latest details.');
    }
    if (reason.trim().isEmpty || reason.length > 1000) {
      throw const MillError('Enter a cancellation reason.');
    }
    final assignment = _get('assignments', saved['assignment_id']);
    if (_get('programs', assignment['program_id'])['completed'] == true) {
      throw const MillError(
        'Ask an Admin to reopen this completed program before cancelling approval.',
      );
    }
    final old = grams(saved['weight_kg']);
    _recordReview(
      saved,
      'cancelled',
      old,
      0,
      reason,
      rows(saved['rolls']),
      rows(saved['rolls']),
    );
    _adjustApproval(saved, assignment, -old);
    saved.addAll({
      'state': 'cancelled',
      'version': _version(),
      'message': reason.trim(),
    });
    for (final roll in _rows(
      'rolls',
    ).where((roll) => roll['submission_id'] == saved['id'])) {
      roll.addAll({
        'state': 'correction',
        'submission_id': null,
        'updated_at': _version(),
      });
    }
    await _changed();
  }

  void _adjustApproval(RowData submission, RowData assignment, int difference) {
    final entry = _entryFor(
      assignment['program_id'] as String,
      assignment['date'] as String,
      assignment['shift'] as String,
    );
    final operatorWeight = grams(entry['approved_operator_kg']) + difference;
    entry.addAll({
      'approved_operator_kg': kg(operatorWeight),
      'quantity_kg': kg(grams(entry['manual_kg']) + operatorWeight),
      'updated_at': _version(),
    });
  }

  void _recordReview(
    RowData submission,
    String action,
    int old,
    int updated,
    String reason,
    List<RowData> oldRolls,
    List<RowData> newRolls,
  ) {
    (submission['reviews'] as List).add({
      'action': action,
      'old_quantity_kg': kg(old),
      'new_quantity_kg': kg(updated),
      'reason': reason.trim(),
      'actor_name': auth.currentStaff!.name,
      'recorded_at': _version(),
      'old_rolls': [
        for (final roll in oldRolls) {...roll},
      ],
      'new_rolls': [
        for (final roll in newRolls) {...roll},
      ],
    });
  }

  @override
  Future<void> saveOwnOperator({
    required String name,
    String details = '',
    Uint8List? photo,
  }) async {
    final operator = _get('operators', _operatorId);
    if (name.trim().isEmpty ||
        name.trim().length > 120 ||
        details.length > 1000) {
      throw const MillError('Enter your name and concise details.');
    }
    operator.addAll({
      'name': name.trim(),
      'full_name': name.trim(),
      'details': details.trim(),
      if (photo != null)
        'photo_url': 'data:image/jpeg;base64,${base64Encode(photo)}',
    });
    await _auth.restore();
    await _changed();
    _auth._events.add(AuthFlow.profileUpdated);
  }

  RowData _entryFor(String program, String date, String shift) {
    final previous = _rows('entries')
        .where(
          (row) =>
              row['program_id'] == program &&
              row['production_date'] == date &&
              row['shift'] == shift,
        )
        .firstOrNull;
    if (previous != null) return previous;
    final row = <String, dynamic>{
      'id': _id('entry'),
      'program_id': program,
      'production_date': date,
      'shift': shift,
      'manual_kg': '0',
      'approved_operator_kg': '0',
      'quantity_kg': '0',
      'updated_at': null,
    };
    _rows('entries').add(row);
    return row;
  }

  @override
  Future<List<RowData>> registeredMachines() async {
    _staff();
    return _rows('machines').map((row) => {...row}).toList();
  }

  @override
  Future<List<RowData>> jobs() async {
    _staff();
    return [
      for (final row in _rows('jobs'))
        {
          ...row,
          'ordered_kg': kg(
            _rows('programs')
                .where((p) => p['job_id'] == row['id'])
                .fold(0, (sum, p) => sum + grams(p['ordered_kg'])),
          ),
          'produced_kg': kg(
            _rows('programs')
                .where((p) => p['job_id'] == row['id'])
                .fold(0, (sum, p) => sum + _produced(p['id'] as String)),
          ),
          'completed': _rows('programs')
              .where((p) => p['job_id'] == row['id'])
              .every((p) => p['completed'] == true),
        },
    ];
  }

  @override
  Future<List<RowData>> programs(String jobId) async {
    _staff();
    return _rows(
      'programs',
    ).where((row) => row['job_id'] == jobId).map(_program).toList();
  }

  @override
  Future<List<RowData>> names(String table) async {
    _staff();
    return table == 'parties'
        ? [
            for (final row in _rows('jobs'))
              {'id': row['party_id'], 'name': row['party']},
          ]
        : [
            for (final row in _rows('programs'))
              {'id': row['specification'], 'name': row['specification']},
          ];
  }

  @override
  Future<List<RowData>> productionChoices() async => [
    for (final job in await jobs())
      {
        ...job,
        'party': {'name': job['party']},
        'programs': [
          for (final p in await programs(job['id'] as String))
            if (p['completed'] != true) p,
        ],
      },
  ];
  @override
  Future<RowData> productionSheet(
    String jobId,
    DateTime date,
    Shift shift,
  ) async {
    _manager();
    return {
      'job': (await jobs()).firstWhere((row) => row['id'] == jobId),
      'programs': [
        for (final row in await programs(jobId))
          _sheetProgram(row, date, shift),
      ],
    };
  }

  RowData _sheetProgram(RowData p, DateTime date, Shift shift) {
    final entry = _rows('entries')
        .where(
          (row) =>
              row['program_id'] == p['id'] &&
              row['production_date'] == isoDate(date) &&
              row['shift'] == shift.name,
        )
        .firstOrNull;
    return {
      ...p,
      'shift_kg': entry?['quantity_kg'],
      'manual_kg': entry?['manual_kg'],
      'approved_operator_kg': entry?['approved_operator_kg'] ?? '0',
      'previous_kg': kg(grams(p['produced_kg']) - grams(entry?['quantity_kg'])),
      'shift_version': entry?['updated_at'],
    };
  }

  @override
  Future<RowData> saveProduction(
    String jobId,
    DateTime date,
    Shift shift,
    List<RowData> lines,
  ) async {
    _manager();
    for (final line in lines) {
      final p = _get('programs', line['program_id']);
      if (p['job_id'] != jobId || p['completed'] == true) {
        throw const MillError('Select an open program for this job.');
      }
      final amount = parseGrams('${line['quantity_kg']}');
      if (amount == null || amount < 0) {
        throw const MillError('Enter a valid production quantity.');
      }
      final entry = _entryFor(p['id'] as String, isoDate(date), shift.name);
      if (line['version'] != entry['updated_at']) {
        throw const MillError('Production changed. Reload before saving.');
      }
      entry.addAll({
        'manual_kg': kg(amount),
        'quantity_kg': kg(amount + grams(entry['approved_operator_kg'])),
        'updated_at': _version(),
      });
    }
    await _changed();
    return productionSheet(jobId, date, shift);
  }

  @override
  Future<RowData> report({
    DateTime? start,
    DateTime? end,
    Shift? shift,
    String? jobId,
    String? dia,
  }) => productionReport(
    start: start,
    end: end,
    shift: shift,
    jobId: jobId,
    dia: dia,
  );
  @override
  Future<RowData> productionReport({
    DateTime? start,
    DateTime? end,
    Shift? shift,
    String? partyId,
    String? jobId,
    String? dia,
  }) async {
    _staff();
    final selectedJobs = (await jobs())
        .where(
          (j) =>
              (jobId == null || j['id'] == jobId) &&
              (partyId == null || j['party_id'] == partyId),
        )
        .toList();
    final selectedPrograms = [
      for (final j in selectedJobs) ...await programs(j['id'] as String),
    ].where((p) => dia == null || p['dia'] == dia).toList();
    final ids = selectedPrograms.map((p) => p['id']).toSet();
    final selectedEntries = _rows('entries')
        .where(
          (e) =>
              ids.contains(e['program_id']) &&
              (start == null ||
                  (e['production_date'] as String).compareTo(isoDate(start)) >=
                      0) &&
              (end == null ||
                  (e['production_date'] as String).compareTo(isoDate(end)) <=
                      0) &&
              (shift == null || e['shift'] == shift.name),
        )
        .toList();
    return {
      'jobs': selectedJobs,
      'programs': selectedPrograms,
      'entries': [
        for (final e in selectedEntries)
          {
            ...e,
            'cumulative_kg': kg(
              _rows('entries')
                  .where(
                    (r) =>
                        r['program_id'] == e['program_id'] &&
                        (r['production_date'] as String).compareTo(
                              e['production_date'] as String,
                            ) <=
                            0,
                  )
                  .fold(0, (sum, r) => sum + grams(r['quantity_kg'])),
            ),
            'balance_kg': _program(
              _get('programs', e['program_id']),
            )['balance_kg'],
          },
      ],
    };
  }

  @override
  Future<RowData> reportOptions({String? partyId, DateTime? date}) async {
    final selected = (await jobs())
        .where(
          (j) =>
              (partyId == null || j['party_id'] == partyId) &&
              (date == null ||
                  _rows('entries').any(
                    (e) =>
                        e['production_date'] == isoDate(date) &&
                        _get('programs', e['program_id'])['job_id'] == j['id'],
                  )),
        )
        .toList();
    return {
      'jobs': selected,
      'job_dias': [
        for (final j in selected)
          for (final p in await programs(j['id'] as String))
            {'job_id': j['id'], 'dia': p['dia']},
      ],
    };
  }

  @override
  Future<void> deleteProduction(RowData entry) async {
    _manager();
    final row = _get('entries', entry['id']);
    if (grams(row['approved_operator_kg']) > 0) {
      throw const MillError(
        'Approved operator production is protected. Edit only the manual production quantity.',
      );
    }
    _rows('entries').remove(row);
    await _changed();
  }

  @override
  Future<void> completeProgram(RowData program, String reason) async {
    _manager();
    final row = _get('programs', program['id']);
    final produced = _produced(row['id'] as String);
    final ordered = grams(row['ordered_kg']);
    if (produced < ordered * .9 ||
        (produced != ordered && reason.trim().isEmpty)) {
      throw const MillError(
        'Reach 90% production and enter a variance reason.',
      );
    }
    row.addAll({
      'completed': true,
      'completion_reason': reason,
      'completed_at': _version(),
      'completion_version': _version(),
      'completed_by': 'Local Manager',
    });
    await _changed();
  }

  @override
  Future<void> reopenProgram(RowData program, String reason) async {
    if (auth.currentStaff?.role != StaffRole.admin) {
      throw const MillError('Admin access is required.');
    }
    if (reason.trim().isEmpty) {
      throw const MillError('Enter a correction reason.');
    }
    _get('programs', program['id'])['completed'] = false;
    await _changed();
  }

  @override
  Future<RowData> inbox() async => {'unread': 0, 'events': <RowData>[]};
  @override
  Future<void> markRead({int? id, int? through}) async {}
  @override
  Future<List<RowData>> scheduleUpdates() async => [];
  @override
  Future<List<RowData>> machineDay(DateTime date) => registeredMachines();
  @override
  Future<MachineStatus> setRunning(int id, DateTime date, bool running) async {
    _manager();
    final row = _get('machines', id);
    final revision = (row['status_revision'] as int? ?? 0) + 1;
    row.addAll({'running': running, 'status_revision': revision});
    final status = (running: running, revision: revision);
    _statusEvents.add((id: id, date: isoDate(date), status: status));
    await _changed();
    return status;
  }

  @override
  Future<List<RowData>> bookings(DateTime first, DateTime last) async {
    _staff();
    return _rows('bookings');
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
    _staff();
    if (existing != null) {
      _rows('bookings').removeWhere((row) => row['id'] == existing['id']);
    }
    if (!cancel) {
      _rows('bookings').add({
        'id': _id('booking'),
        'machine_id': machine,
        'start_date': isoDate(start),
        'end_date': isoDate(end),
        'remarks': remarks,
        'updated_at': _version(),
      });
    }
    await _changed();
  }

  @override
  Future<List<MachineScheduleRow>> machineSchedule(
    DateTime first,
    DateTime last,
  ) async => [
    for (final m in await registeredMachines())
      (machine: m, bookedDates: <String>{}),
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const MillError('This local review action is unavailable.');
}

class _LocalAuth implements MillAuth {
  _LocalAuth(this.store);
  final LocalOperatorPreview store;
  final _events = StreamController<AuthFlow>.broadcast();
  String? userId;
  @override
  Staff? currentStaff;
  @override
  bool get isPasswordRecovery => false;
  @override
  String? get recoveryError => null;
  @override
  Stream<AuthFlow> get stateChanges => _events.stream;
  @override
  Future<Staff?> restore() async {
    final id = store._data['session'] as String?;
    if (id == null) return null;
    if (id == 'manager' || id == 'admin') {
      userId = id;
      return currentStaff = Staff(
        'Local ${id == 'admin' ? 'Admin' : 'Manager'}',
        StaffRole.values.byName(id),
      );
    }
    final row = store
        ._rows('operators')
        .where((r) => r['id'] == id && r['enabled'] == true)
        .firstOrNull;
    if (row == null) return null;
    userId = id;
    return currentStaff = Staff(
      row['name'] as String,
      StaffRole.operator,
      passwordChangeRequired: row['password_change_required'] == true,
    );
  }

  @override
  Future<Staff> signIn(String email, String password, {StaffRole? role}) async {
    final login = email.trim().toLowerCase();
    String? id;
    if (login == 'admin@example.invalid' && password == 'LocalAdmin!2026') {
      id = 'admin';
    }
    if (login == 'manager@example.invalid' && password == 'LocalManager!2026') {
      id = 'manager';
    }
    for (final row in store._rows('operators')) {
      if ((login == row['login'] ||
              login == '${row['login']}@operators.kmms.invalid') &&
          store._matchesPassword(
            row,
            row['password_change_required'] == true
                ? password.trim()
                : password,
          ) &&
          row['enabled'] == true) {
        id = row['id'] as String;
      }
    }
    if (id == null) {
      throw const MillError('The login or password is incorrect.');
    }
    store._data['session'] = id;
    final staff = (await restore())!;
    if (role != null && staff.role != role) {
      await signOut();
      throw MillError('Use ${staff.role.label} Login for this account.');
    }
    await store._persist();
    return staff;
  }

  @override
  Future<void> signOut() async {
    store._data['session'] = null;
    userId = null;
    currentStaff = null;
    await store._persist();
    _events.add(AuthFlow.signedOut);
  }

  @override
  Future<RowData> profile() async => {
    'id': userId,
    'full_name': currentStaff?.name,
    'role': currentStaff?.role.name,
    'email': currentStaff?.role == StaffRole.operator
        ? '${store._get('operators', userId)['phone']}@operators.kmms.invalid'
        : '$userId@example.invalid',
    'phone': currentStaff?.role == StaffRole.operator
        ? store._get('operators', userId)['phone']
        : '',
    if (currentStaff?.role == StaffRole.operator) ...{
      'details': store._get('operators', userId)['details'],
      'photo_url': store._get('operators', userId)['photo_url'],
      'password_change_required': store._get(
        'operators',
        userId,
      )['password_change_required'],
    },
  };
  @override
  Future<void> changePassword(
    String currentPassword,
    String newPassword,
  ) async {
    if (currentStaff?.role != StaffRole.operator) {
      throw const MillError('Use the supplied local review credentials.');
    }
    final row = store._get('operators', userId);
    if (!store._matchesPassword(
          row,
          row['password_change_required'] == true
              ? currentPassword.trim()
              : currentPassword,
        ) ||
        newPassword.length < 12 ||
        utf8.encode(newPassword).length > 72 ||
        currentPassword == newPassword) {
      throw const MillError(
        'Enter the current password and a new password of at least 12 characters.',
      );
    }
    store._setPassword(row, newPassword);
    row['password_change_required'] = false;
    await restore();
    await store._changed();
    _events.add(AuthFlow.profileUpdated);
  }

  @override
  Future<List<RowData>> managers() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => throw const MillError(
    'This account action is unavailable in the isolated local review.',
  );
}
