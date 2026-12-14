// Node 24 test harness for the actual Edge handler; Supabase transport is injected.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';

const source = stripTypeScriptTypes((await readFile(new URL('../functions/ukm-create-account/index.ts', import.meta.url), 'utf8'))
  .replace(/^import .*createClient.*\r?\n/, ''));

function handler({ role = 'manager', disabled = false, duplicate = false, target = true, validToken = true,
  temporary = true, throttled = false, wrongCurrentPassword = false, gateChanged = false,
  snapshotName = 'Operator Fixture', displayName = 'Operator Fixture', provisioning = 'available',
  creationCode, collisionState = 'existing', stateError = false } = {}) {
  let endpoint;
  const created = [], resets = [], calls = [];
  const operatorId = 'a0190000-0000-4000-8000-000000000003';
  const actorId = role === 'operator' ? operatorId : 'actor';
  const operatorUser = { id: operatorId, email: '9999901901@operators.kmms.invalid', app_metadata: {
    ukm_staff_provisioning: { full_name: snapshotName, phone: '9999901901', role: 'operator' },
  } };
  const client = {
    async rpc(name, parameters) {
      calls.push({ name, parameters });
      if (name === 'ukm_operator_provisioning_state') return { data: {
        state: duplicate ? 'existing' : parameters.p_recover && (provisioning === 'incomplete' || collisionState === 'incomplete') ? 'recovered' : created.length ? (creationCode ? collisionState : 'existing') :
          provisioning === 'incomplete' && parameters.p_recover ? 'recovered' : provisioning,
        id: operatorId, full_name: snapshotName,
      }, error: stateError ? { message: 'Unavailable' } : null };
      if (name === 'ukm_operator_login_attempt') return { data: !throttled && !disabled ? {
        id: operatorId, login: '9999901901', credential_version: 'version-1', password_change_required: temporary,
      } : null, error: null };
      if (name === 'ukm_operator_login_success') return { data: !gateChanged, error: null };
      if (name === 'ukm_operator_temporary_attempt') return { data: temporary && !throttled && !disabled ? {
        id: operatorId, login: '9999901901', credential_version: 'version-1',
      } : null, error: null };
      if (name === 'ukm_operator_temporary_success') return { data: !gateChanged, error: null };
      return { data: 'version-2', error: gateChanged ? { message: 'Changed' } : null };
    },
    auth: {
      getUser: async () => ({ data: { user: validToken ? { id: actorId, email: operatorUser.email } : null }, error: null }),
      signInWithPassword: async (input) => {
        calls.push({ name: 'signInWithPassword', parameters: input });
        return { data: { user: wrongCurrentPassword ? null : operatorUser,
          session: { refresh_token: 'verified-user-refresh-token' } }, error: wrongCurrentPassword ? {message:'Invalid'} : null };
      },
      verifyOtp: async (input) => {
        assert.equal(input.type, 'email');
        assert.equal(input.token_hash, 'one-time-auth-token');
        return { data: { user: operatorUser, session: { refresh_token: 'verified-user-refresh-token' } }, error: null };
      },
      admin: {
        createUser: async (data) => { created.push(data); return { data: { user: creationCode ? null : { id: operatorId } }, error: creationCode ? { code: creationCode } : null }; },
        updateUserById: async (id, data) => { resets.push({ id, ...data }); return { error: null }; },
        getUserById: async () => ({ data: { user: target ? operatorUser : null }, error: null }),
        generateLink: async () => ({ data: { properties: { hashed_token: 'one-time-auth-token' } }, error: null }),
      },
      resend: async () => ({ error: null }),
    },
    from(table) {
      const query = {
        select() { return query; }, eq(_, value) { query.id = value; return query; }, or() { return query; },
        async limit() { return { data: duplicate ? [{ id: 'existing' }] : [], error: null }; },
        async maybeSingle() { return { data: table === 'profiles' ? {
          role: query.id === actorId ? role : 'operator', disabled_at: disabled ? '2026-01-01' : null,
          full_name: displayName,
        } : target ? { id: operatorId, login: '9999901901', credential_version: 'version-1', password_change_required: temporary } : null, error: null }; },
      };
      return query;
    },
  };
  vm.runInNewContext(source, {
    createClient: () => client, Request, Response, crypto: globalThis.crypto, TextEncoder, btoa,
    Deno: { serve(fn) { endpoint = fn; }, env: { get(name) { return name === 'SUPABASE_URL' ? 'https://fixture.supabase.co' :
      name === 'SUPABASE_SERVICE_ROLE_KEY' ? 'server-only-fixture' : undefined; } } },
  });
  return {
    created, resets, calls,
    async invoke(body, token = 'fixture-token') {
      const response = await endpoint(new Request('https://fixture.invalid/functions/v1/ukm-create-account', {
        method: 'POST', headers: token ? { authorization: `Bearer ${token}` } : {}, body: JSON.stringify(body),
      }));
      return { status: response.status, body: await response.json() };
    },
  };
}

const operator = { role: 'operator', name: 'Operator Fixture', phone: '9999901901', details: 'Day team' };

test('manager creates an operator with server-generated credentials and no personal email', async () => {
  const api = handler();
  const result = await api.invoke({ ...operator, password: 'caller-password-is-ignored' });
  assert.equal(result.status, 201);
  assert.equal(result.body.login, operator.phone);
  assert.equal(result.body.password, 'OperatorFixture99999');
  assert.notEqual(result.body.password, 'caller-password-is-ignored');
  assert.equal(api.created[0].email, '9999901901@operators.kmms.invalid');
  assert.equal(api.created[0].email_confirm, true);
  assert.equal(api.created[0].app_metadata.ukm_staff_provisioning.role, 'operator');
  assert.equal(api.created[0].app_metadata.ukm_staff_provisioning.password_change_required, true);
  assert.notEqual(api.created[0].password, result.body.password);
  assert.ok(api.created[0].password.length >= 32);
});

for (const role of ['admin', 'manager']) {
  test(`manager cannot provision ${role} privileges`, async () => {
    const api = handler();
    assert.equal((await api.invoke({ ...operator, role, email: 'fixture@example.invalid', password: 'LongSafePassword1!' })).status, 403);
    assert.equal(api.created.length, 0);
  });
}

for (const options of [{ role: 'operator' }, { role: 'manager', disabled: true }, { validToken: false }]) {
  test(`untrusted or inactive caller is rejected ${JSON.stringify(options)}`, async () => {
    const api = handler(options);
    assert.ok([401, 403].includes((await api.invoke(operator)).status));
    assert.equal(api.created.length, 0);
  });
}

test('missing bearer token is rejected before privileged mutations', async () => {
  const api = handler();
  assert.equal((await api.invoke(operator, '')).status, 401);
  assert.equal(api.created.length, 0);
});

test('Admin operator monitoring does not grant provisioning or reset access', async () => {
  const api = handler({ role: 'admin' });
  assert.equal((await api.invoke(operator)).status, 403);
  assert.equal((await api.invoke({ action: 'reset_operator_password', operator_id: 'a0190000-0000-4000-8000-000000000003' })).status, 403);
  assert.equal(api.created.length + api.resets.length, 0);
});

test('existing Admin staff provisioning retains email verification behavior', async () => {
  const api = handler({ role: 'admin' });
  assert.equal((await api.invoke({ role: 'manager', name: 'Manager Fixture', email: 'manager@example.invalid', password: 'LongSafePassword1!' })).status, 201);
  assert.equal(api.created[0].email_confirm, false);
});

test('duplicate contact or login mobile does not create another account', async () => {
  const api = handler({ duplicate: true });
  assert.equal((await api.invoke(operator)).status, 409);
  assert.equal(api.created.length, 0);
});

test('invalid mobile, missing name and oversized details are rejected', async () => {
  const api = handler();
  for (const body of [{ ...operator, phone: '123' }, { ...operator, name: '' }, { ...operator, details: 'x'.repeat(1001) }]) {
    assert.equal((await api.invoke(body)).status, 400);
  }
  assert.equal(api.created.length, 0);
});

test('manager resets only a registered operator and receives fresh credentials', async () => {
  const api = handler();
  const response = await api.invoke({ action: 'reset_operator_password', operator_id: 'a0190000-0000-4000-8000-000000000003' });
  assert.equal(response.status, 200);
  assert.equal(response.body.login, '9999901901');
  assert.equal(response.body.password, 'OperatorFixture99999');
  assert.notEqual(api.resets[0].password, response.body.password);
  assert.equal(response.body.password_change_required, false);
  assert.equal(api.calls[0].name, 'ukm_begin_operator_password_reset');
  assert.equal(api.resets.length, 1);
  const missing = handler({ target: false });
  assert.equal((await missing.invoke({ action: 'reset_operator_password', operator_id: 'a0190000-0000-4000-8000-000000000001' })).status, 404);
  assert.equal(missing.resets.length, 0);
});

test('requested short initial password is issued while underlying Auth keeps a strong password', async () => {
  const api = handler();
  const response = await api.invoke({ role: 'operator', name: 'Kumar', phone: '9876543210' });
  assert.equal(response.status, 201);
  assert.equal(response.body.password, 'Kumar98765');
  assert.ok(api.created[0].password.length >= 32);
  assert.equal(JSON.stringify(api.created).includes('Kumar98765'), false);
});

test('public temporary login bridge verifies the issued credential before returning an Auth session', async () => {
  const api = handler({ validToken: false });
  const response = await api.invoke({ action: 'operator_temporary_login', login: '9999901901', password: 'OperatorFixture99999' }, '');
  assert.equal(response.status, 200);
  assert.equal(response.body.refresh_token, 'verified-user-refresh-token');
  assert.equal(api.created.length + api.resets.length, 0);
});

test('temporary login uses its immutable issued name snapshot after a display-name edit', async () => {
  const api = handler({ snapshotName: 'Original Name', displayName: 'Changed Name' });
  const response = await api.invoke({ action: 'operator_temporary_login', login: '9999901901', password: 'OriginalName99999' }, '');
  assert.equal(response.status, 200);
});

test('temporary login tolerates surrounding spaces from copied issued credentials', async () => {
  const api = handler();
  const response = await api.invoke({ action: 'operator_temporary_login', login: '9999901901', password: ' OperatorFixture99999 ' }, '');
  assert.equal(response.status, 200);
});

for (const options of [{ throttled: true }, { disabled: true }, { temporary: false }, { gateChanged: true }]) {
  test(`temporary login rejects blocked or stale accounts ${JSON.stringify(options)}`, async () => {
    const api = handler(options);
    const response = await api.invoke({ action: 'operator_temporary_login', login: '9999901901', password: 'OperatorFixture99999' }, '');
    assert.equal(response.status, 401);
    assert.equal(response.body.message, 'The login or password is incorrect.');
  });
}

test('incorrect temporary password does not create a session or change account credentials', async () => {
  const api = handler();
  const response = await api.invoke({ action: 'operator_temporary_login', login: '9999901901', password: 'WrongPassword' }, '');
  assert.equal(response.status, 401);
  assert.equal(api.calls.some(call => call.name === 'ukm_operator_temporary_success'), false);
  assert.equal(api.resets.length, 0);
});

test('first password change verifies the temporary credential and clears only its current credential version', async () => {
  const api = handler({ role: 'operator' });
  const response = await api.invoke({ action: 'change_operator_password', current_password: 'OperatorFixture99999', new_password: 'PermanentPassword!2026' });
  assert.equal(response.status, 200);
  assert.equal(api.resets[0].password, 'PermanentPassword!2026');
  assert.equal(api.calls.at(-1).parameters.p_operator, 'a0190000-0000-4000-8000-000000000003');
  assert.equal(api.calls.at(-1).parameters.p_version, 'version-1');
});

test('permanent password change requires the current Auth password and 12-character new password', async () => {
  const api = handler({ role: 'operator', temporary: false, wrongCurrentPassword: true });
  assert.equal((await api.invoke({ action: 'change_operator_password', current_password: 'WrongPassword', new_password: 'PermanentPassword!2026' })).status, 400);
  assert.equal(api.resets.length, 0);
  const short = handler({ role: 'operator' });
  assert.equal((await short.invoke({ action: 'change_operator_password', current_password: 'OperatorFixture99999', new_password: 'short' })).status, 400);
  assert.equal(short.calls.length, 0);
});

test('Manager reset snapshots the current operator name without storing its temporary password', async () => {
  const api = handler({ displayName: 'New Operator Name', snapshotName: 'Original Name' });
  const response = await api.invoke({ action: 'reset_operator_password', operator_id: 'a0190000-0000-4000-8000-000000000003' });
  assert.equal(response.body.password, 'NewOperatorName99999');
  assert.equal(api.resets[0].app_metadata.ukm_staff_provisioning.full_name, 'New Operator Name');
  assert.equal(JSON.stringify(api.resets).includes(response.body.password), false);
});

test('distinct normalized mobile numbers get distinct deterministic hidden identifiers', async () => {
  const emails = [];
  for (const phone of ['98765-43210', '+91 98765 43210', '9876543211']) {
    const api = handler();
    const result = await api.invoke({ ...operator, phone });
    assert.equal(result.status, 201);
    assert.equal(result.body.login, phone.replace(/[^0-9]/g, ''));
    emails.push(api.created[0].email);
    assert.equal(api.created[0].app_metadata.ukm_staff_provisioning.created_by, 'actor');
    assert.equal(JSON.stringify(result.body).includes('@'), false);
  }
  assert.equal(new Set(emails).size, 3);
});

for (const creationCode of ['email_exists', 'user_already_exists']) {
  test(`Auth collision ${creationCode} reports a mobile error without another account`, async () => {
    const api = handler({ creationCode });
    const response = await api.invoke(operator);
    assert.equal(response.status, 409);
    assert.match(response.body.message, /mobile number/);
    assert.doesNotMatch(response.body.message, /email/i);
    assert.equal(api.created.length, 1);
    assert.equal(api.resets.length, 0);
  });
}

for (const options of [{ provisioning: 'incomplete' }, { creationCode: 'email_exists', collisionState: 'incomplete' }]) {
  test(`incomplete account recovers its original issued credential ${JSON.stringify(options)}`, async () => {
    const api = handler({ ...options, snapshotName: 'Original Name' });
    const response = await api.invoke({ ...operator, name: 'Retry Changed Name' });
    assert.equal(response.status, 200);
    assert.equal(response.body.password, 'OriginalName99999');
    assert.deepEqual(api.resets[0], { id: 'a0190000-0000-4000-8000-000000000003', email_confirm: true });
    assert.ok(api.calls.some(call => call.name === 'ukm_operator_provisioning_state' && call.parameters.p_recover));
  });
}

test('unsafe recovery and missing migration fail closed before account mutation', async () => {
  for (const options of [{ provisioning: 'conflict' }, { stateError: true }]) {
    const api = handler(options);
    const result = await api.invoke(operator);
    assert.ok([409, 503].includes(result.status));
    assert.equal(api.created.length + api.resets.length, 0);
    assert.doesNotMatch(result.body.message, /email/i);
  }
});

for (const temporary of [true, false]) {
  test(`unified ${temporary ? 'temporary' : 'permanent'} mobile login uses backend role checks`, async () => {
    const api = handler({ temporary });
    const result = await api.invoke({ action: 'operator_login', login: '99999-01901',
      password: temporary ? 'OperatorFixture99999' : ' PermanentPassword!2026 ' }, '');
    assert.equal(result.status, 200);
    assert.equal(result.body.refresh_token, 'verified-user-refresh-token');
    assert.equal(api.calls[0].name, 'ukm_operator_login_attempt');
    assert.equal(api.calls.at(-1).name, 'ukm_operator_login_success');
    if (!temporary) assert.equal(api.calls.find(call => call.name === 'signInWithPassword').parameters.password, ' PermanentPassword!2026 ');
  });
}

for (const options of [{ disabled: true }, { throttled: true }, { gateChanged: true }, { temporary: false, wrongCurrentPassword: true }]) {
  test(`unified login rejects unavailable credentials ${JSON.stringify(options)}`, async () => {
    const api = handler(options);
    const result = await api.invoke({ action: 'operator_login', login: '9999901901', password: 'OperatorFixture99999' }, '');
    assert.equal(result.status, 401);
    if (options.disabled || options.throttled) assert.equal(api.calls.some(call => call.name === 'signInWithPassword'), false);
  });
}
