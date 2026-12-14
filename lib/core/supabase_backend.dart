import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'domain.dart';
import 'auth.dart';
import 'auth_callback.dart';
import 'auth_url.dart';
import 'repository.dart';

const _url = String.fromEnvironment('SUPABASE_URL');
const _key = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
const _connectionError = MillError(
  'Could not connect to Supabase. Check your internet connection and try again.',
);
const _authTimeout = Duration(seconds: 12);
bool _handledRecovery = false;

Future<MillData> openSupabaseBackend({Uri? launchUri}) async {
  final callback = parseAuthCallback(launchUri ?? Uri.base);
  final endpoint = Uri.tryParse(_url);
  if (endpoint == null ||
      endpoint.scheme != 'https' ||
      endpoint.host.isEmpty ||
      endpoint.userInfo.isNotEmpty ||
      endpoint.hasQuery ||
      endpoint.hasFragment ||
      !_isClientKey(_key)) {
    throw const MillError(
      'Configure an HTTPS Supabase URL and publishable key.',
    );
  }
  try {
    final response = await http
        .get(
          endpoint.replace(path: '/auth/v1/settings'),
          headers: {'apikey': _key},
        )
        .timeout(_authTimeout);
    if (response.statusCode != 200) throw _connectionError;
  } on http.ClientException {
    throw _connectionError;
  } on TimeoutException {
    throw _connectionError;
  }
  final supabase = await Supabase.initialize(
    url: _url,
    publishableKey: _key,
    authOptions: FlutterAuthClientOptions(
      detectSessionInUri: false,
      localStorage: kIsWeb
          ? null
          : _NativeCloudSession('ukm.supabase.${endpoint.host}'),
    ),
  );
  final client = supabase.client;
  final preferences = SharedPreferencesAsync();
  final recoveryKey = 'ukm_password_recovery_${endpoint.host}';
  String? recoveryError;
  if (!_handledRecovery && callback != null) {
    try {
      final session = await exchangeAuthCallback(client.auth, callback);
      if (session == null) {
        await preferences.remove(recoveryKey);
      } else {
        final sessionId = _sessionIdentifier(session);
        if (sessionId == null) {
          await client.auth.signOut(scope: SignOutScope.local);
          throw const AuthException('Missing recovery session identifier.');
        }
        await preferences.setString(recoveryKey, sessionId);
      }
    } on AuthRetryableFetchException {
      throw _connectionError;
    } on TimeoutException {
      throw _connectionError;
    } on AuthException catch (error) {
      final missingVerifier =
          callback.queryParameters.containsKey('code') &&
          (error.code == 'bad_code_verifier' ||
              error.message ==
                  'Code verifier could not be found in local storage.');
      recoveryError = missingVerifier
          ? 'Request a new reset link. Older links must be opened in the browser that requested them.'
          : 'This recovery link is invalid, expired, or already used. Request a new link.';
    } on FormatException {
      recoveryError =
          'This recovery link is invalid, expired, or already used. Request a new link.';
    }
    _handledRecovery = true;
    clearRecoveryUrl();
  }
  final recoverySession = await preferences.getString(recoveryKey);
  return SupabaseMill(
    client,
    recoveryPending:
        recoverySession != null &&
        recoverySession == _sessionIdentifier(client.auth.currentSession),
    recoveryError: recoveryError,
    clearRecovery: () => preferences.remove(recoveryKey),
  );
}

String? _sessionIdentifier(Session? session) {
  if (session == null) return null;
  try {
    final token = session.accessToken.split('.')[1];
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(token))),
    );
    final sessionId = claims is RowData ? claims['session_id'] : null;
    return sessionId is String ? sessionId : null;
  } on FormatException {
    return null;
  } on RangeError {
    return null;
  }
}

bool _isClientKey(String key) {
  if (key.startsWith('sb_publishable_')) return true;
  try {
    final segments = key.split('.');
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(segments[1]))),
    );
    return segments.length == 3 &&
        claims is RowData &&
        claims['role'] == 'anon';
  } catch (_) {
    return false;
  }
}

class _NativeCloudSession extends LocalStorage {
  const _NativeCloudSession(this.key);
  final String key;
  static const _storage = FlutterSecureStorage();

  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() => _storage.containsKey(key: key);
  @override
  Future<String?> accessToken() => _storage.read(key: key);
  @override
  Future<void> persistSession(String persistSessionString) =>
      _storage.write(key: key, value: persistSessionString);
  @override
  Future<void> removePersistedSession() => _storage.delete(key: key);
}

Future<T> _cloud<T>(Future<T> Function() run) async {
  try {
    return await run();
  } on PostgrestException catch (error) {
    if (error.code == 'P0001' || error.code == '42501') {
      throw MillError(error.message);
    }
    throw const MillError(
      'Supabase could not complete the request. Check the connection or project setup.',
    );
  } on AuthRetryableFetchException {
    throw _connectionError;
  } on http.ClientException {
    throw _connectionError;
  } on TimeoutException {
    throw _connectionError;
  } on AuthException catch (error) {
    if (error.code == 'email_not_confirmed') {
      throw const EmailVerificationRequired();
    }
    if (error.code == 'invalid_credentials') {
      throw const MillError('The email address or password is incorrect.');
    }
    throw MillError(error.message);
  } on FunctionException catch (error) {
    final body = error.details;
    throw MillError(
      body is RowData && body['message'] is String
          ? body['message'] as String
          : 'Staff provisioning is unavailable. Check its Supabase setup.',
    );
  }
}

class SupabaseMill implements MillData, StaffOperations, OperatorOperations {
  SupabaseMill(
    this.client, {
    required bool recoveryPending,
    required String? recoveryError,
    required Future<void> Function() clearRecovery,
  }) : auth = SupabaseMillAuth(
         client,
         recoveryPending: recoveryPending,
         recoveryError: recoveryError,
         clearRecovery: clearRecovery,
       ) {
    _session = client.auth.onAuthStateChange.listen((event) {
      if (event.session == null) {
        final channel = _channel;
        _channel = null;
        if (channel != null) unawaited(client.removeChannel(channel));
      } else {
        _subscribe();
      }
    }, onError: (Object _) {});
    if (client.auth.currentSession != null) _subscribe();
  }

  final SupabaseClient client;
  @override
  final SupabaseMillAuth auth;
  final _changes = StreamController<(Dataset, int)>.broadcast();
  final _machineStatuses = StreamController<MachineStatusUpdate?>.broadcast();
  late final StreamSubscription<AuthState> _session;
  RealtimeChannel? _channel;
  int _revision = 0;
  Timer? _revisionBatch;
  final _pendingChanges = <Dataset>{};
  final _photoUrls = <String, ({String url, DateTime expires})>{};

  @override
  Stream<int> updates(Dataset dataset) => _changes.stream
      .where((event) => event.$1 == dataset)
      .map((event) => event.$2);

  @override
  Stream<MachineStatusUpdate?> get machineStatusUpdates =>
      _machineStatuses.stream;

  void _changed(Iterable<Dataset> datasets) {
    if (_changes.isClosed) return;
    _pendingChanges.addAll(datasets);
    // Multi-row writes and their local/realtime signals share one refresh.
    _revisionBatch ??= Timer(const Duration(milliseconds: 75), () {
      _revisionBatch = null;
      for (final dataset in _pendingChanges) {
        _changes.add((dataset, ++_revision));
      }
      _pendingChanges.clear();
    });
  }

  void _machineStatusChanged([MachineStatusUpdate? update]) {
    if (!_machineStatuses.isClosed) _machineStatuses.add(update);
  }

  MachineStatus _status(RowData row) =>
      (running: row['running'] == true, revision: row['revision'] as int);

  void _recordChanged(String table, PostgresChangePayload payload) {
    switch (table) {
      case 'daily_machine_status':
        _changed([Dataset.operators]);
        final row = payload.newRecord;
        final id = row['machine_id'];
        final date = row['date'];
        if (id is int && date is String && row['revision'] is int) {
          _machineStatusChanged((id: id, date: date, status: _status(row)));
        } else {
          _machineStatusChanged();
        }
      case 'machine_status' || 'machine_status_history':
        _changed([Dataset.operators]);
        _machineStatusChanged();
      case 'machines':
        _changed([Dataset.machines]);
        _machineStatusChanged();
      case 'schedules':
        _changed([Dataset.schedule]);
      case 'production_entries' || 'jobs' || 'ukm_program_completions':
        _changed([Dataset.jobs, Dataset.production, Dataset.operators]);
      case 'job_programs' || 'parties' || 'specifications':
        _changed([Dataset.jobs, Dataset.production, Dataset.operators]);
      case 'ukm_operators' ||
          'ukm_operator_assignments' ||
          'ukm_operator_rolls' ||
          'ukm_roll_submissions' ||
          'ukm_operator_reviews':
        _changed([Dataset.operators]);
      case 'ukm_events' || 'ukm_event_reads':
        _changed([Dataset.notifications]);
    }
  }

  void _subscribe() {
    if (_channel != null) return;
    final channel = client.channel('ukm-mill-data');
    _channel = channel;
    for (final table in [
      'machines',
      'daily_machine_status',
      'machine_status',
      'machine_status_history',
      'schedules',
      'jobs',
      'job_programs',
      'production_entries',
      'ukm_program_completions',
      'parties',
      'specifications',
      'ukm_events',
      'ukm_event_reads',
      'ukm_operators',
      'ukm_operator_assignments',
      'ukm_operator_rolls',
      'ukm_roll_submissions',
      'ukm_operator_reviews',
    ]) {
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: table,
        callback: (payload) {
          if (identical(_channel, channel)) _recordChanged(table, payload);
        },
      );
    }
    channel.subscribe((status, _) {
      if (identical(_channel, channel) &&
          status == RealtimeSubscribeStatus.subscribed) {
        _changed(Dataset.values);
        _machineStatusChanged();
      }
    });
  }

  @override
  Future<void> close() async {
    await _session.cancel();
    await auth.close();
    final channel = _channel;
    _channel = null;
    if (channel != null) await client.removeChannel(channel);
    _revisionBatch?.cancel();
    _revisionBatch = null;
    await _changes.close();
    await _machineStatuses.close();
  }

  Future<dynamic> _rpc(String name, [RowData? parameters]) =>
      _cloud(() async => await client.rpc(name, params: parameters));
  Future<void> _mutate(
    String name,
    RowData parameters,
    List<Dataset> datasets, {
    bool requireResult = false,
  }) async {
    final result = await _rpc(name, parameters);
    _changed(datasets);
    if (datasets.contains(Dataset.machines)) _machineStatusChanged();
    if (requireResult && result == null) {
      throw const MillError(
        'This assignment has ended. Its pending rolls were submitted for Manager approval.',
      );
    }
  }

  Future<List<RowData>> _pages(
    Future<List<RowData>> Function(int, int) fetch,
  ) async {
    const size = 250;
    final records = <RowData>[];
    for (var offset = 0; ; offset += size) {
      final page = await _cloud(() => fetch(offset, offset + size - 1));
      records.addAll(page);
      if (page.length < size) return records;
    }
  }

  @override
  Future<List<RowData>> registeredMachines() => _pages(
    (start, end) => client
        .from('machines')
        .select()
        .isFilter('removed_at', null)
        .order('name')
        .order('id')
        .range(start, end),
  );

  @override
  Future<void> saveMachine({
    int? id,
    required String number,
    required String dia,
    String type = '',
    String specifications = '',
  }) => _mutate(
    'ukm_save_machine_label',
    {
      'p_id': id,
      'p_number': number,
      'p_dia_label': dia,
      'p_type': type,
      'p_specifications': specifications,
    },
    [Dataset.machines],
  );

  @override
  Future<bool> removeMachine(int id) async {
    final deleted = await _rpc('ukm_remove_machine', {'p_id': id}) == true;
    _changed([Dataset.machines]);
    _machineStatusChanged();
    return deleted;
  }

  @override
  Future<List<RowData>> machineDay(DateTime date) async =>
      rows(await _rpc('ukm_machine_day', {'p_date': isoDate(date)}));

  @override
  Future<MachineStatus> setRunning(int id, DateTime date, bool running) async {
    final day = isoDate(date);
    final status = _status(
      await _rpc('ukm_write_running', {
            'p_id': id,
            'p_date': day,
            'p_running': running,
          })
          as RowData,
    );
    _machineStatusChanged((id: id, date: day, status: status));
    return status;
  }

  @override
  Future<List<MachineScheduleRow>> machineSchedule(
    DateTime first,
    DateTime last,
  ) async => [
    for (final machine in rows(
      await _rpc('ukm_calendar', {
        'p_first': isoDate(first),
        'p_last': isoDate(last),
      }),
    ))
      (
        machine: machine,
        bookedDates: (machine['booked_dates'] as List).cast<String>().toSet(),
      ),
  ];

  @override
  Future<void> scheduleMachine(int id, DateTime date) =>
      _booking(id, date, true);
  @override
  Future<void> cancelMachineSchedule(int id, DateTime date) =>
      _booking(id, date, false);
  Future<void> _booking(int id, DateTime date, bool booked) => _mutate(
    'ukm_set_booking',
    {'p_id': id, 'p_date': isoDate(date), 'p_booked': booked},
    [Dataset.schedule],
  );

  @override
  Future<List<RowData>> bookings(DateTime first, DateTime last) async => rows(
    await _rpc('ukm_bookings', {
      'p_first': isoDate(first),
      'p_last': isoDate(last),
    }),
  );

  @override
  Future<void> saveBooking(
    int machine,
    DateTime start,
    DateTime end,
    String remarks, {
    RowData? existing,
    bool cancel = false,
  }) => _mutate(
    'ukm_manage_booking',
    {
      'p_machine': machine,
      'p_id': existing?['id'],
      'p_version': existing?['updated_at'],
      'p_start': isoDate(start),
      'p_end': isoDate(end),
      'p_remarks': remarks,
      'p_cancel': cancel,
    },
    [Dataset.schedule, Dataset.notifications],
  );

  @override
  Future<bool> removeJob(RowData job) async {
    final result = await _rpc('ukm_remove_job', {
      'p_id': job['id'],
      'p_version': job['updated_at'],
    });
    _changed([Dataset.jobs, Dataset.production, Dataset.notifications]);
    return result == 'archived';
  }

  @override
  Future<void> deleteProduction(RowData entry) => _mutate(
    'ukm_delete_production',
    {'p_id': entry['id'], 'p_version': entry['updated_at']},
    [Dataset.jobs, Dataset.production],
  );

  @override
  Future<RowData> inbox() async => await _rpc('ukm_inbox') as RowData;

  @override
  Future<void> markRead({int? id, int? through}) => _mutate(
    'ukm_mark_read',
    {'p_id': id, 'p_through': through},
    [Dataset.notifications],
  );

  @override
  Future<List<RowData>> scheduleUpdates() => _cloud(
    () => client
        .from('ukm_events')
        .select()
        .eq('category', 'schedule')
        .order('id', ascending: false)
        .limit(20),
  );

  @override
  Future<List<RowData>> names(String table) => _pages(
    (start, end) => client
        .from(table == 'parties' ? 'parties' : 'specifications')
        .select('id,name')
        .order('name')
        .order('id')
        .range(start, end),
  );

  @override
  Future<void> saveJob({
    RowData? existing,
    required DateTime date,
    required String number,
    required String party,
    required String yarn,
    required List<RowData> programs,
  }) => _mutate(
    'ukm_save_job',
    {
      'p_id': existing?['id'],
      'p_version': existing?['updated_at'],
      'p_date': isoDate(date),
      'p_number': number,
      'p_party': party,
      'p_yarn': yarn,
      'p_programs': programs,
    },
    [Dataset.jobs, Dataset.production],
  );

  @override
  Future<List<RowData>> jobs() => _pages(
    (start, end) => client
        .from('ukm_jobs')
        .select()
        .order('job_date', ascending: false)
        .order('id')
        .range(start, end),
  );

  @override
  Future<List<RowData>> programs(String jobId) => _pages(
    (start, end) => client
        .from('ukm_program_totals')
        .select()
        .eq('job_id', jobId)
        .order('position')
        .order('id')
        .range(start, end),
  );

  @override
  Future<List<RowData>> productionChoices() => _pages(
    (start, end) => client
        .from('ukm_production_choices')
        .select('id,job_number,party,programs')
        .order('job_date', ascending: false)
        .order('id')
        .range(start, end),
  );

  @override
  Future<void> completeProgram(RowData program, String reason) => _mutate(
    'ukm_complete_program',
    {
      'p_program': program['id'],
      'p_ordered': kg(grams(program['ordered_kg'])),
      'p_actual': kg(grams(program['produced_kg'])),
      'p_reason': reason,
    },
    [Dataset.jobs, Dataset.production],
  );

  @override
  Future<void> reopenProgram(RowData program, String reason) => _mutate(
    'ukm_reopen_program',
    {
      'p_program': program['id'],
      'p_version': program['completion_version'],
      'p_reason': reason,
    },
    [Dataset.jobs, Dataset.production],
  );

  @override
  Future<RowData> productionSheet(
    String jobId,
    DateTime date,
    Shift shift,
  ) async =>
      await _rpc('ukm_production_sheet', {
            'p_job': jobId,
            'p_date': isoDate(date),
            'p_shift': shift.name,
          })
          as RowData;

  @override
  Future<RowData> saveProduction(
    String jobId,
    DateTime date,
    Shift shift,
    List<RowData> lines,
  ) async {
    final result =
        await _rpc('ukm_save_production_sheet', {
              'p_job': jobId,
              'p_date': isoDate(date),
              'p_shift': shift.name,
              'p_lines': lines,
            })
            as RowData;
    _changed([Dataset.jobs, Dataset.production]);
    return result;
  }

  @override
  Future<RowData> report({
    DateTime? start,
    DateTime? end,
    Shift? shift,
    String? jobId,
    String? dia,
  }) async =>
      await _rpc('ukm_production_history', {
            'p_start': start == null ? null : isoDate(start),
            'p_end': end == null ? null : isoDate(end),
            'p_shift': shift?.name,
            'p_job': jobId,
            'p_dia': dia,
          })
          as RowData;

  @override
  Future<RowData> productionReport({
    DateTime? start,
    DateTime? end,
    Shift? shift,
    String? partyId,
    String? jobId,
    String? dia,
  }) async =>
      await _rpc('ukm_production_report', {
            'p_start': start == null ? null : isoDate(start),
            'p_end': end == null ? null : isoDate(end),
            'p_shift': shift?.name,
            'p_party': partyId,
            'p_job': jobId,
            'p_dia': dia,
          })
          as RowData;

  @override
  Future<RowData> reportOptions({String? partyId, DateTime? date}) async =>
      await _rpc('ukm_report_picker_options', {
            'p_date': date == null ? null : isoDate(date),
            'p_party': partyId,
          })
          as RowData;

  @override
  Future<RowData> operatorWorkspace({DateTime? date, Shift? shift}) async {
    final workspace = Map<String, dynamic>.from(
      await _rpc('ukm_operator_workspace', {
            'p_date': date == null ? null : isoDate(date),
            'p_shift': shift?.name,
          })
          as RowData,
    );
    workspace['operators'] = await Future.wait([
      for (final operator in rows(workspace['operators']))
        () async {
          final path = operator['photo_path'] as String?;
          if (path == null || path.isEmpty) return operator;
          try {
            var cached = _photoUrls[path];
            if (cached == null || cached.expires.isBefore(DateTime.now())) {
              cached = (
                url: await client.storage
                    .from('operator-photos')
                    .createSignedUrl(path, 3600),
                expires: DateTime.now().add(const Duration(minutes: 55)),
              );
              _photoUrls[path] = cached;
            }
            return {...operator, 'photo_url': cached.url};
          } catch (_) {
            // A missing optional image must not hide assignments or production.
            return operator;
          }
        }(),
    ]);
    return workspace;
  }

  Future<String> _uploadOperatorPhoto(String id, Uint8List bytes) => _cloud(
    () async {
      final png =
          bytes.length >= 8 &&
          listEquals(bytes.take(8).toList(), [137, 80, 78, 71, 13, 10, 26, 10]);
      final jpeg =
          bytes.length >= 3 &&
          bytes[0] == 255 &&
          bytes[1] == 216 &&
          bytes[2] == 255;
      if (bytes.length > 2 * 1024 * 1024 || (!png && !jpeg)) {
        throw const MillError('Choose a PNG or JPEG photo up to 2 MB.');
      }
      final path =
          '$id/${DateTime.now().microsecondsSinceEpoch}.${png ? 'png' : 'jpg'}';
      await client.storage
          .from('operator-photos')
          .uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(
              contentType: png ? 'image/png' : 'image/jpeg',
            ),
          );
      return path;
    },
  );

  @override
  Future<void> saveOwnOperator({
    required String name,
    String details = '',
    Uint8List? photo,
  }) async {
    final profile = await auth.profile();
    final path = photo == null
        ? profile['photo_path']
        : await _uploadOperatorPhoto(profile['id'] as String, photo);
    await _rpc('ukm_edit_own_operator', {
      'p_name': name.trim(),
      'p_details': details.trim(),
      'p_photo': path,
    });
    await auth._readStaff();
    auth._stateChanges.add(AuthFlow.profileUpdated);
    _changed([Dataset.operators]);
  }

  @override
  Future<void> editApproval({
    required RowData submission,
    required List<RowData> rolls,
    required String reason,
  }) => _mutate(
    'ukm_edit_roll_approval',
    {
      'p_submission': submission['id'],
      'p_version': submission['version'],
      'p_rolls': [
        for (final roll in rolls)
          {'id': roll['id'], 'weight_kg': roll['weight_kg']},
      ],
      'p_reason': reason.trim(),
    },
    [Dataset.operators, Dataset.production, Dataset.jobs],
  );

  @override
  Future<void> cancelApproval({
    required RowData submission,
    required String reason,
  }) => _mutate(
    'ukm_cancel_roll_approval',
    {
      'p_submission': submission['id'],
      'p_version': submission['version'],
      'p_reason': reason.trim(),
    },
    [Dataset.operators, Dataset.production, Dataset.jobs],
  );

  Future<RowData> _operatorAccount(RowData body) => _cloud(() async {
    final token = client.auth.currentSession?.accessToken;
    if (token == null) throw const MillError('Sign in again.');
    final result = await client.functions.invoke(
      'ukm-create-account',
      headers: {'Authorization': 'Bearer $token'},
      body: body,
    );
    if (result.data is! RowData) {
      throw const MillError('Operator account details are unavailable.');
    }
    return Map<String, dynamic>.from(result.data as RowData);
  });

  @override
  Future<RowData> createOperator({
    required String name,
    required String phone,
    String details = '',
    Uint8List? photo,
  }) async {
    final result = await _operatorAccount({
      'role': StaffRole.operator.name,
      'name': name.trim(),
      'phone': operatorLogin(phone),
      'details': details.trim(),
    });
    if (photo != null) {
      try {
        final path = await _uploadOperatorPhoto(
          result['operator_id'] as String,
          photo,
        );
        await _rpc('ukm_save_operator', {
          'p_operator': result['operator_id'],
          'p_name': name.trim(),
          'p_phone': operatorLogin(phone),
          'p_details': details.trim(),
          'p_enabled': true,
          'p_photo': path,
        });
      } catch (_) {
        result['photo_warning'] =
            'Account created. Edit the operator to retry saving the photo.';
      }
    }
    _changed([Dataset.operators]);
    return result;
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
    final path = photo == null
        ? operator['photo_path']
        : await _uploadOperatorPhoto(operator['id'] as String, photo);
    await _mutate(
      'ukm_save_operator',
      {
        'p_operator': operator['id'],
        'p_name': name.trim(),
        'p_phone': operatorLogin(phone),
        'p_details': details.trim(),
        'p_enabled': enabled,
        'p_photo': path,
      },
      [Dataset.operators],
    );
  }

  @override
  Future<RowData> resetOperatorPassword(String operatorId) => _operatorAccount({
    'action': 'reset_operator_password',
    'operator_id': operatorId,
  });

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
  }) => _mutate(
    'ukm_schedule_operator_assignment',
    {
      'p_operator': operatorId,
      'p_machine': machineId,
      'p_program': programId,
      'p_date': isoDate(date),
      'p_shift': shift.name,
      'p_assignment': assignmentId,
      'p_start': startsAt?.toUtc().toIso8601String(),
      'p_end': endsAt?.toUtc().toIso8601String(),
    },
    [Dataset.operators],
  );

  @override
  Future<void> endOperatorAssignment(String assignmentId) => _mutate(
    'ukm_end_operator_assignment',
    {'p_assignment': assignmentId},
    [Dataset.operators],
  );

  @override
  Future<void> saveRoll({
    required String assignmentId,
    RowData? existing,
    required int weightGrams,
  }) => _mutate(
    'ukm_save_roll',
    {
      'p_assignment': assignmentId,
      'p_roll': existing?['id'],
      'p_weight': kg(weightGrams),
      'p_version': existing?['updated_at'],
    },
    [Dataset.operators],
    requireResult: true,
  );

  @override
  Future<void> submitRolls(String assignmentId) => _mutate(
    'ukm_submit_rolls',
    {'p_assignment': assignmentId},
    [Dataset.operators],
  );

  @override
  Future<void> reviewRolls({
    required String submissionId,
    required bool approve,
    String message = '',
    RowData? expectedSubmission,
    int? expectedProduction,
  }) => _mutate(
    approve && expectedProduction != null
        ? 'ukm_approve_session_rolls'
        : 'ukm_review_rolls',
    {
      'p_submission': submissionId,
      if (approve && expectedProduction != null) ...{
        'p_version': expectedSubmission?['version'],
        'p_expected_production': kg(expectedProduction),
      } else ...{
        'p_approve': approve,
        'p_message': message.trim(),
      },
    },
    [Dataset.operators, Dataset.production, Dataset.jobs],
  );
}

class SupabaseMillAuth implements MillAuth {
  SupabaseMillAuth(
    this.client, {
    required bool recoveryPending,
    required this.recoveryError,
    required this.clearRecovery,
  }) : _isPasswordRecovery = recoveryPending {
    _authEvents = client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.signedOut) {
        currentStaff = null;
        _isPasswordRecovery = false;
        _stateChanges.add(AuthFlow.signedOut);
      }
    }, onError: (Object _) {});
  }
  final SupabaseClient client;
  final _stateChanges = StreamController<AuthFlow>.broadcast();
  late final StreamSubscription<AuthState> _authEvents;
  bool _isPasswordRecovery;
  @override
  final String? recoveryError;
  final Future<void> Function() clearRecovery;

  @override
  Staff? currentStaff;
  @override
  bool get isPasswordRecovery => _isPasswordRecovery;
  @override
  Stream<AuthFlow> get stateChanges => _stateChanges.stream;

  Future<void> close() async {
    await _authEvents.cancel();
    await _stateChanges.close();
  }

  @override
  Future<Staff?> restore() async {
    if (isPasswordRecovery || client.auth.currentSession == null) return null;
    return _readStaff();
  }

  Future<Staff?> _readStaff() => _cloud(() async {
    final user = await client.rpc('ukm_profile').timeout(_authTimeout);
    if (user is! RowData) {
      await signOut();
      return null;
    }
    return currentStaff = Staff.fromRow(user);
  });

  @override
  Future<Staff> signIn(String email, String password, {StaffRole? role}) =>
      _cloud(() async {
        if (role == StaffRole.operator) {
          if (!validOperatorLogin(email)) {
            throw const MillError('Enter your 10–15 digit mobile number.');
          }
          final result = await client.functions
              .invoke(
                'ukm-create-account',
                body: {
                  'action': 'operator_login',
                  'login': operatorLogin(email),
                  'password': password,
                },
              )
              .timeout(_authTimeout);
          final refreshToken = result.data is RowData
              ? result.data['refresh_token']
              : null;
          if (refreshToken is! String) {
            throw const MillError(
              'Operator login is unavailable. Try again shortly.',
            );
          }
          await client.auth.setSession(refreshToken);
        } else {
          await client.auth
              .signInWithPassword(
                email: normalizedEmail(email),
                password: password,
              )
              .timeout(_authTimeout);
        }
        final staff = await _readStaff();
        if (staff == null) {
          throw MillError(
            role == StaffRole.operator
                ? 'Ask your Manager to enable your operator account.'
                : 'Ask an administrator to enable your staff profile.',
          );
        }
        if (role != null && staff.role != role) {
          await signOut();
          throw MillError('Use ${staff.role.label} Login for this account.');
        }
        return staff;
      });

  @override
  Future<void> signOut() => _cloud(() async {
    await client.auth.signOut(scope: SignOutScope.local);
    await clearRecovery();
    currentStaff = null;
  });

  @override
  Future<RowData> profile() => _cloud(() async {
    final row = await client.rpc('ukm_profile');
    if (row is! RowData) {
      throw const MillError('Your staff profile is unavailable.');
    }
    final path = row['photo_path'] as String?;
    if (path != null && path.isNotEmpty) {
      try {
        return {
          ...row,
          'photo_url': await client.storage
              .from('operator-photos')
              .createSignedUrl(path, 3600),
        };
      } catch (_) {
        // The optional photo must not prevent account access.
      }
    }
    return row;
  });

  @override
  Future<void> editProfile(String name, String email, String phone) =>
      _cloud(() async {
        final user = client.auth.currentUser;
        if (user == null) throw const MillError('Sign in again.');
        if (!validEmail(email)) {
          throw const MillError('Enter a valid work email.');
        }
        await client.rpc(
          'ukm_edit_profile',
          params: {'p_name': name, 'p_phone': phone},
        );
        if (normalizedEmail(email) != normalizedEmail(user.email ?? '')) {
          await client.auth.updateUser(
            UserAttributes(email: normalizedEmail(email)),
          );
        }
        currentStaff = Staff.fromRow(await profile());
      });

  @override
  Future<void> changePassword(
    String currentPassword,
    String newPassword,
  ) => _cloud(() async {
    if (newPassword.length < 12) {
      throw const MillError('Use at least 12 characters.');
    }
    final email = client.auth.currentUser?.email;
    if (email == null) throw const MillError('Sign in again.');
    if (currentStaff?.role == StaffRole.operator) {
      if (utf8.encode(newPassword).length > 72 ||
          newPassword == currentPassword) {
        throw const MillError('Choose a different password of 12–72 bytes.');
      }
      final token = client.auth.currentSession?.accessToken;
      if (token == null) throw const MillError('Sign in again.');
      await client.functions.invoke(
        'ukm-create-account',
        headers: {'Authorization': 'Bearer $token'},
        body: {
          'action': 'change_operator_password',
          'current_password': currentPassword,
          'new_password': newPassword,
        },
      );
      await client.auth.signInWithPassword(email: email, password: newPassword);
      await _readStaff();
      _stateChanges.add(AuthFlow.profileUpdated);
      return;
    }
    await client.auth.signInWithPassword(
      email: email,
      password: currentPassword,
    );
    await client.auth.updateUser(UserAttributes(password: newPassword));
  });

  @override
  Future<bool> addAccount(
    StaffRole role,
    AccountSetup account, {
    String phone = '',
  }) => _cloud(() async {
    if (role == StaffRole.operator) {
      throw const MillError('Create operators through Operator Management.');
    }
    final token = client.auth.currentSession?.accessToken;
    if (token == null) throw const MillError('Sign in again.');
    final result = await client.functions.invoke(
      'ukm-create-account',
      headers: {'Authorization': 'Bearer $token'},
      body: {
        'role': role.name,
        'name': account.name,
        'email': normalizedEmail(account.email),
        'password': account.password,
        'phone': phone,
      },
    );
    return result.data is RowData &&
        result.data['verification_requested'] == true;
  });

  @override
  Future<List<RowData>> managers() =>
      _cloud(() async => rows(await client.rpc('ukm_managers')));

  @override
  Future<void> setManagerEnabled(String email, bool enabled) =>
      _cloud(() async {
        await client.rpc(
          'ukm_set_manager_enabled',
          params: {'p_email': email, 'p_enabled': enabled},
        );
      });

  @override
  Future<void> requestRecovery(String email) => _cloud(() async {
    if (!validEmail(email)) {
      throw const MillError('Enter your work email first.');
    }
    await client.auth.resetPasswordForEmail(normalizedEmail(email));
  });

  @override
  Future<void> requestEmailVerification(String email) => _cloud(() async {
    if (!validEmail(email)) throw const MillError('Enter a valid work email.');
    await client.auth.resend(
      type: OtpType.signup,
      email: normalizedEmail(email),
    );
  });

  @override
  Future<void> recoverWithCode(String email, String code, String password) =>
      _cloud(() async {
        if (!validEmail(email) || !RegExp(r'^\d{6,8}$').hasMatch(code.trim())) {
          throw const MillError('Enter your email address and recovery code.');
        }
        if (password.length < 12) {
          throw const MillError('Use at least 12 characters.');
        }
        await client.auth.verifyOTP(
          email: normalizedEmail(email),
          token: code.trim(),
          type: OtpType.recovery,
        );
        try {
          await client.auth.updateUser(UserAttributes(password: password));
        } finally {
          await signOut();
        }
      });

  @override
  Future<void> completeRecovery(String newPassword) => _cloud(() async {
    if (newPassword.length < 12) {
      throw const MillError('Use at least 12 characters.');
    }
    if (!_isPasswordRecovery || client.auth.currentSession == null) {
      throw const MillError(
        'This recovery link is invalid or expired. Request a new link.',
      );
    }
    await client.auth.updateUser(UserAttributes(password: newPassword));
    await signOut();
  });
}
