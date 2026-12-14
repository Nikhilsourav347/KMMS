import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/supabase_backend.dart';

const _operatorId = 'a0210000-0000-4000-8000-000000000001';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final temporary in [true, false]) {
    test(
      'Operator ${temporary ? 'temporary' : 'permanent'} login uses the authorized backend',
      () async {
        var passwordChangeRequired = temporary;
        final calls = <String>[];
        final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
        String segment(Object value) => base64Url
            .encode(utf8.encode(jsonEncode(value)))
            .replaceAll('=', '');
        final token =
            '${segment({'alg': 'HS256', 'typ': 'JWT'})}.${segment({'sub': _operatorId, 'role': 'authenticated', 'aud': 'authenticated', 'exp': expires})}.signature';
        final user = {
          'id': _operatorId,
          'aud': 'authenticated',
          'role': 'authenticated',
          'email': '9876543210@operators.kmms.invalid',
          'app_metadata': <String, Object>{},
          'user_metadata': <String, Object>{},
          'created_at': '2026-01-01T00:00:00Z',
        };
        final client = SupabaseClient(
          'https://operator-fixture.supabase.co',
          'fixture-anon-key',
          httpClient: MockClient((request) async {
            calls.add(request.url.path);
            if (request.url.path.endsWith('/functions/v1/ukm-create-account')) {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              if (body['action'] == 'change_operator_password') {
                expect(body['current_password'], 'Kumar98765');
                expect(body['new_password'], 'PermanentPassword!2026');
                passwordChangeRequired = false;
                return http.Response(
                  '{"password_changed":true}',
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }
              expect(body['action'], 'operator_login');
              expect(body['login'], '9876543210');
              expect(
                body['password'],
                temporary ? 'Kumar98765' : ' PermanentPassword!2026 ',
              );
              return http.Response(
                '{"refresh_token":"operator-refresh"}',
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            if (request.url.path.endsWith('/auth/v1/token')) {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              if (request.url.queryParameters['grant_type'] == 'password') {
                expect(body['email'], '9876543210@operators.kmms.invalid');
                expect(body['password'], 'PermanentPassword!2026');
              } else {
                expect(body['refresh_token'], 'operator-refresh');
              }
              return http.Response(
                jsonEncode({
                  'access_token': token,
                  'token_type': 'bearer',
                  'expires_in': 3600,
                  'expires_at': expires,
                  'refresh_token': 'established-refresh',
                  'user': user,
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            if (request.url.path.endsWith('/rest/v1/rpc/ukm_profile')) {
              return http.Response(
                jsonEncode({
                  'id': _operatorId,
                  'full_name': 'Kumar',
                  'role': 'operator',
                  'password_change_required': passwordChangeRequired,
                }),
                200,
                request: request,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              '{}',
              200,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        final auth = SupabaseMillAuth(
          client,
          recoveryPending: false,
          recoveryError: null,
          clearRecovery: () async {},
        );
        addTearDown(() async {
          await auth.close();
          await client.dispose();
        });
        final staff = await auth.signIn(
          '9876543210',
          temporary ? 'Kumar98765' : ' PermanentPassword!2026 ',
          role: StaffRole.operator,
        );
        expect(staff.name, 'Kumar');
        expect(staff.passwordChangeRequired, temporary);
        expect(calls.first, '/functions/v1/ukm-create-account');
        if (temporary) {
          await auth.changePassword('Kumar98765', 'PermanentPassword!2026');
          expect(auth.currentStaff!.passwordChangeRequired, false);
        }
      },
    );
  }

  for (final status in [401, 503]) {
    test(
      'Operator backend rejection $status cannot fall back to direct Auth login',
      () async {
        final calls = <String>[];
        final client = SupabaseClient(
          'https://operator-fixture.supabase.co',
          'fixture-anon-key',
          httpClient: MockClient((request) async {
            calls.add(request.url.path);
            return http.Response(
              '{"message":"Operator login unavailable."}',
              status,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        final auth = SupabaseMillAuth(
          client,
          recoveryPending: false,
          recoveryError: null,
          clearRecovery: () async {},
        );
        addTearDown(() async {
          await auth.close();
          await client.dispose();
        });
        await expectLater(
          auth.signIn('9876543210', 'Password!2026', role: StaffRole.operator),
          throwsA(isA<Exception>()),
        );
        expect(calls, ['/functions/v1/ukm-create-account']);
        expect(auth.currentStaff, isNull);
      },
    );
  }
}
