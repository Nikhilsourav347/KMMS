-- Account gate, self-service permissions and temporary login throttle use only rolled-back fixtures.
begin;
insert into auth.users(id,email,raw_app_meta_data) values
 ('a0210000-0000-4000-8000-000000000001','9999902101@operators.kmms.invalid',
  '{"ukm_staff_provisioning":{"role":"operator","full_name":"Kumar","phone":"9999902101"}}'),
 ('a0210000-0000-4000-8000-000000000002','operator-account-admin@example.invalid',
  '{"ukm_staff_provisioning":{"role":"admin","full_name":"Account Admin"}}');
select set_config('request.jwt.claim.sub','a0210000-0000-4000-8000-000000000001',true);
set local role authenticated;
do $$ begin
  if public.ukm_role_for_user() is not null or (public.ukm_profile()->>'password_change_required')::boolean is not true then
    raise exception 'Temporary account did not retain profile access with protected operations gated.'; end if;
  begin
    perform public.ukm_operator_workspace(null,null);
    raise exception 'Temporary account accessed production.';
  exception when insufficient_privilege then null; end;
  begin
    perform public.ukm_edit_own_operator('Unsafe','',null);
    raise exception 'Temporary account bypassed its password gate.';
  exception when insufficient_privilege then null; end;
  begin
    perform public.ukm_finish_operator_password_change('a0210000-0000-4000-8000-000000000001',gen_random_uuid());
    raise exception 'Client cleared its own credential gate.';
  exception when insufficient_privilege then null; end;
  if exists(select from public.ukm_operators) then raise exception 'Temporary account inherited operator table reads.'; end if;
end $$;
reset role;
do $$ declare result jsonb; version uuid;
begin
  for attempt in 1..5 loop
    result := public.ukm_operator_temporary_attempt('9999902101');
    if result is null then raise exception 'Temporary login throttle rejected an eligible attempt.'; end if;
  end loop;
  if public.ukm_operator_temporary_attempt('9999902101') is not null then
    raise exception 'Temporary login brute-force throttle did not lock the sixth attempt.'; end if;
  version := (result->>'credential_version')::uuid;
  if public.ukm_operator_temporary_success('a0210000-0000-4000-8000-000000000001',gen_random_uuid()) then
    raise exception 'Stale credential version cleared login throttle.'; end if;
  if not public.ukm_operator_temporary_success('a0210000-0000-4000-8000-000000000001',version) then
    raise exception 'Verified credential attempt could not clear throttle.'; end if;
  perform public.ukm_finish_operator_password_change('a0210000-0000-4000-8000-000000000001',version);
end $$;
set local role authenticated;
do $$ begin
  if public.ukm_role_for_user() is distinct from 'operator'::public.ukm_role then
    raise exception 'Verified permanent password did not restore Operator permissions.'; end if;
  perform public.ukm_edit_own_operator('Kumar Updated','Night team','a0210000-0000-4000-8000-000000000001/profile.png');
  if public.ukm_profile()->>'full_name'<>'Kumar Updated' or public.ukm_profile()->>'phone'<>'9999902101' then
    raise exception 'Self-service personal details altered mobile identity or failed to persist.'; end if;
  begin
    perform public.ukm_edit_own_operator('Unsafe','','a0210000-0000-4000-8000-000000000002/photo.png');
    raise exception 'Operator referenced another profile photo.';
  exception when raise_exception then
    if sqlerrm='Operator referenced another profile photo.' then raise; end if;
  end;
end $$;
reset role;
do $$ declare old_version uuid; new_version uuid;
begin
  select credential_version into old_version from public.ukm_operators where id='a0210000-0000-4000-8000-000000000001';
  new_version := public.ukm_begin_operator_password_reset('a0210000-0000-4000-8000-000000000001');
  begin
    perform public.ukm_finish_operator_password_change('a0210000-0000-4000-8000-000000000001',old_version);
    raise exception 'Stale password change cleared a newer Manager reset.';
  exception when raise_exception then
    if sqlerrm='Stale password change cleared a newer Manager reset.' then raise; end if;
  end;
  update public.profiles set disabled_at=clock_timestamp() where id='a0210000-0000-4000-8000-000000000001';
  if public.ukm_operator_temporary_attempt('9999902101') is not null then raise exception 'Disabled operator could attempt temporary login.'; end if;
end $$;
select set_config('request.jwt.claim.sub','a0210000-0000-4000-8000-000000000002',true);
set local role authenticated;
do $$ begin
  begin
    perform public.ukm_edit_own_operator('Admin writes operator','',null);
    raise exception 'Admin altered Operator self-service details.';
  exception when insufficient_privilege then null; end;
end $$;
rollback;
