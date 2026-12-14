import { createClient } from "npm:@supabase/supabase-js@2.89.0";

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Content-Type": "application/json",
  "Cache-Control": "no-store",
};
const respond = (status: number, body: object) => new Response(JSON.stringify(body), { status, headers });
const initialPassword = (name: string, phone: string) => name.replace(/\s/g, "") + phone.slice(0, 5);
const strongPassword = () => "Km!" + btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(24))));
function sameSecret(actual: string, expected: string): boolean {
  const a = new TextEncoder().encode(actual), b = new TextEncoder().encode(expected);
  let difference = a.length ^ b.length;
  for (let index = 0; index < Math.max(a.length, b.length); index++) difference |= (a[index] ?? 0) ^ (b[index] ?? 0);
  return difference === 0;
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers });
  if (request.method !== "POST") return respond(405, { message: "Use POST." });
  let input: Record<string, unknown>;
  try {
    const body = await request.text();
    if (body.length > 2048) return respond(413, { message: "Account details are too long." });
    input = JSON.parse(body);
    if (!input || typeof input !== "object" || Array.isArray(input)) throw new Error();
  } catch {
    return respond(400, { message: "Invalid account details." });
  }
  const url = Deno.env.get("SUPABASE_URL");
  const projectKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
  const secret = (projectKeys ? JSON.parse(projectKeys).default : undefined) || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !secret) return respond(503, { message: "Staff provisioning is unavailable." });
  const options = { auth: { persistSession: false, autoRefreshToken: false } };
  const service = createClient(url, secret, options);

  type LoginAttempt = { id: string; login: string; credential_version: string; password_change_required: boolean };
  async function verifyTemporary(login: string, password: string, attempt?: LoginAttempt) {
    if (!/^[0-9]{10,15}$/.test(login) || new TextEncoder().encode(password).length > 1024) return null;
    const { data: operator, error } = attempt ? { data: attempt, error: null } :
      await service.rpc("ukm_operator_temporary_attempt", { p_login: login });
    if (error || !operator || (attempt && !attempt.password_change_required)) return null;
    const { data: account, error: accountError } = await service.auth.admin.getUserById(operator.id);
    const snapshot = account.user?.app_metadata?.ukm_staff_provisioning;
    if (accountError || !account.user?.email || snapshot?.role !== "operator" ||
        snapshot.phone?.replace(/[^0-9]/g, "") !== login || typeof snapshot?.full_name !== "string" ||
        !sameSecret(password.trim(), initialPassword(snapshot.full_name, operator.login))) return null;
    const { data: accepted, error: successError } = await service.rpc("ukm_operator_temporary_success", {
      p_operator: operator.id, p_version: operator.credential_version,
    });
    return successError || accepted !== true ? null : { operator, user: account.user };
  }

  if (input.action === "operator_login" || input.action === "operator_temporary_login") {
    const login = typeof input.login === "string" ? input.login.replace(/[^0-9]/g, "") : "";
    const password = typeof input.password === "string" ? input.password : "";
    const invalid = () => respond(401, { message: "The login or password is incorrect." });
    if (!/^[0-9]{10,15}$/.test(login) || !password || new TextEncoder().encode(password).length > 1024) return invalid();
    let attempt: LoginAttempt | undefined;
    if (input.action === "operator_login") {
      const { data, error } = await service.rpc("ukm_operator_login_attempt", { p_login: login });
      if (error) return respond(503, { message: "Operator login is unavailable. Try again shortly." });
      if (!data) return invalid();
      attempt = data;
      if (!attempt!.password_change_required) {
        const { data: account, error: accountError } = await service.auth.admin.getUserById(attempt!.id);
        if (accountError || !account.user?.email) return invalid();
        const verifier = createClient(url, secret, options);
        const { data: session, error: sessionError } = await verifier.auth.signInWithPassword({ email: account.user.email, password });
        if (sessionError || session.user?.id !== attempt!.id || !session.session) return invalid();
        const { data: accepted, error: successError } = await service.rpc("ukm_operator_login_success", {
          p_operator: attempt!.id, p_version: attempt!.credential_version,
        });
        if (successError || accepted !== true) return invalid();
        return respond(200, { refresh_token: session.session.refresh_token });
      }
    }
    const verified = await verifyTemporary(login, password, attempt);
    if (!verified) return invalid();
    // Temporary credentials use a session bridge so the Auth password policy
    // remains at least 12 characters for all ordinary accounts and passwords.
    const { data: link, error: linkError } = await service.auth.admin.generateLink({ type: "magiclink", email: verified.user.email! });
    if (linkError || !link.properties?.hashed_token) return invalid();
    const verifier = createClient(url, secret, options);
    const { data: session, error: sessionError } = await verifier.auth.verifyOtp({ type: "email", token_hash: link.properties.hashed_token });
    if (sessionError || session.user?.id !== verified.operator.id || !session.session) return invalid();
    if (attempt) {
      const { data: accepted, error: successError } = await service.rpc("ukm_operator_login_success", {
        p_operator: attempt.id, p_version: attempt.credential_version,
      });
      if (successError || accepted !== true) return invalid();
    }
    return respond(200, { refresh_token: session.session.refresh_token });
  }

  const token = request.headers.get("authorization")?.match(/^Bearer (.+)$/i)?.[1];
  if (!token) return respond(401, { message: "Sign in again." });
  const { data: { user }, error: tokenError } = await service.auth.getUser(token);
  if (tokenError || !user) return respond(401, { message: "Sign in again." });
  const { data: profile, error: profileError } = await service.from("profiles")
    .select("role,disabled_at,full_name").eq("id", user.id).maybeSingle();
  if (profileError || !["admin", "manager", "operator"].includes(profile?.role) || profile.disabled_at !== null) {
    return respond(403, { message: "Authorized staff access is required." });
  }

  if (input.action === "change_operator_password") {
    if (profile.role !== "operator") return respond(403, { message: "Operator access is required." });
    const current = input.current_password, next = input.new_password;
    if (typeof current !== "string" || typeof next !== "string" || next === current ||
        next.length < 12 || new TextEncoder().encode(next).length > 72) {
      return respond(400, { message: "Choose a different password of 12–72 bytes." });
    }
    const { data: operator, error: operatorError } = await service.from("ukm_operators")
      .select("id,login,credential_version,password_change_required").eq("id", user.id).maybeSingle();
    if (operatorError || !operator || !user.email) return respond(403, { message: "This operator is unavailable." });
    if (operator.password_change_required) {
      const verified = await verifyTemporary(operator.login, current);
      if (!verified || verified.user.id !== user.id || verified.operator.credential_version !== operator.credential_version) {
        return respond(400, { message: "The current password is incorrect." });
      }
    } else {
      const verifier = createClient(url, secret, options);
      const { data: verification, error: verificationError } = await verifier.auth.signInWithPassword({ email: user.email, password: current });
      if (verificationError || verification.user?.id !== user.id) return respond(400, { message: "The current password is incorrect." });
    }
    const { error: updateError } = await service.auth.admin.updateUserById(user.id, { password: next });
    if (updateError) return respond(400, { message: "Could not change the password. Try again." });
    const { error: gateError } = await service.rpc("ukm_finish_operator_password_change", {
      p_operator: user.id, p_version: operator.credential_version,
    });
    if (gateError) return respond(409, { message: "Account access changed. Sign in again before continuing." });
    return respond(200, { password_changed: true });
  }

  if (input.action === "reset_operator_password") {
    if (profile.role !== "manager") return respond(403, { message: "Manager access is required." });
    if (typeof input.operator_id !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(input.operator_id)) {
      return respond(400, { message: "Select a registered operator." });
    }
    const { data: operator, error } = await service.from("ukm_operators").select("id,login").eq("id", input.operator_id).maybeSingle();
    if (error || !operator) return respond(404, { message: "This operator is unavailable." });
    const { data: targetProfile, error: targetError } = await service.from("profiles")
      .select("full_name,role").eq("id", operator.id).maybeSingle();
    const { data: account, error: accountError } = await service.auth.admin.getUserById(operator.id);
    if (targetError || targetProfile?.role !== "operator" || !targetProfile.full_name || accountError || !account.user) {
      return respond(404, { message: "This operator is unavailable." });
    }
    const password = initialPassword(targetProfile.full_name, operator.login);
    const { error: gateError } = await service.rpc("ukm_begin_operator_password_reset", { p_operator: operator.id });
    if (gateError) return respond(400, { message: "Could not prepare the operator password reset." });
    const { error: resetError } = await service.auth.admin.updateUserById(operator.id, {
      password: strongPassword(),
      email_confirm: true,
      app_metadata: { ...account.user.app_metadata, ukm_staff_provisioning: {
        ...account.user.app_metadata.ukm_staff_provisioning,
        full_name: targetProfile.full_name, phone: operator.login, password_change_required: true,
      } },
    });
    if (resetError) return respond(400, { message: "Could not reset operator credentials. Try again." });
    return respond(200, { operator_id: operator.id, login: operator.login, password, password_change_required: false });
  }

  const role = input.role, operator = role === "operator";
  if ((operator && profile.role !== "manager") || (!operator && profile.role !== "admin")) {
    return respond(403, { message: operator ? "Manager access is required." : "Administrator access is required." });
  }
  const name = typeof input.name === "string" ? input.name.trim() : "";
  const rawPhone = typeof input.phone === "string" ? input.phone.trim() : "";
  const phone = operator ? rawPhone.replace(/[^0-9]/g, "") : rawPhone;
  const password = operator ? strongPassword() : input.password;
  const details = typeof input.details === "string" ? input.details.trim() : "";
  const email = operator ? `${phone}@operators.kmms.invalid` : typeof input.email === "string" ? input.email.trim().toLowerCase() : "";
  if ((role !== "admin" && role !== "manager" && role !== "operator") || !name || name.length > 120 ||
      !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email) || email.length > 254 || typeof password !== "string" ||
      password.length < 12 || new TextEncoder().encode(password).length > 72 || phone.length > 40 ||
      (operator && !/^[0-9]{10,15}$/.test(phone)) || details.length > 1000) {
    return respond(400, { message: operator ? "Enter an operator name, a valid 10–15 digit mobile number and concise details." : "Enter a valid name, email, role and password of 12–72 characters." });
  }
  const unavailable = () => respond(503, { message: "Operator provisioning is unavailable. Check the database migration and try again." });
  const duplicate = () => respond(409, { message: "An operator account already uses this mobile number. Use Operator Management to reset its password or enable the account." });
  async function operatorState(recover = false) {
    return await service.rpc("ukm_operator_provisioning_state", { p_login: phone, p_manager: user!.id, p_recover: recover });
  }
  async function recoverOperator(state: { state: string; id: string; full_name: string }) {
    if (state.state === "existing") return duplicate();
    if (state.state !== "incomplete") return respond(409, { message: "This mobile number belongs to an existing account that cannot be safely recovered. Contact your administrator." });
    // Do not change an existing Auth password or overwrite profile/history data.
    const { error: confirmationError } = await service.auth.admin.updateUserById(state.id, { email_confirm: true });
    if (confirmationError) return unavailable();
    const { data: recovered, error } = await operatorState(true);
    if (error || recovered?.id !== state.id || !["recovered", "existing"].includes(recovered?.state)) return unavailable();
    return respond(200, { operator_id: state.id, login: phone, phone,
      password: initialPassword(state.full_name, phone), password_change_required: false });
  }
  if (operator) {
    const { data: state, error } = await operatorState();
    if (error || !state) return unavailable();
    if (state.state !== "available") return recoverOperator(state);
  }
  const { data: account, error: creationError } = await service.auth.admin.createUser({
    email, password, email_confirm: operator,
    app_metadata: { ukm_staff_provisioning: { full_name: name, role, phone, details, password_change_required: operator,
      ...(operator ? { created_by: user.id } : {}) } },
  });
  if (creationError?.code === "email_exists" || creationError?.code === "user_already_exists") {
    if (!operator) return respond(409, { message: "A staff account already uses this email address." });
    const { data: state, error } = await operatorState();
    return error || !state ? unavailable() : recoverOperator(state);
  }
  if (creationError || !account.user) return operator ? unavailable() : respond(400, { message: "Could not create the staff account. Check the password and try again." });
  if (operator) {
    const { data: state, error } = await operatorState(true);
    if (error || state?.id !== account.user.id || !["existing", "recovered"].includes(state?.state)) return unavailable();
    return respond(201, { operator_id: account.user.id, login: phone, phone, password: initialPassword(name, phone), password_change_required: false });
  }
  const { error: verificationError } = await service.auth.resend({ type: "signup", email });
  return respond(201, { verification_requested: !verificationError });
});
