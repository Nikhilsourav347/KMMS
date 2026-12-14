-- Isolated fixtures; every Auth/profile change is rolled back.
begin;
insert into auth.users(id,email,raw_app_meta_data) values
 ('a0230000-0000-4000-8000-000000000001','auth-recovery-manager@example.invalid',
  '{"ukm_staff_provisioning":{"role":"manager","full_name":"Recovery Manager"}}'),
 ('a0230000-0000-4000-8000-000000000002','auth-recovery-other@example.invalid',
  '{"ukm_staff_provisioning":{"role":"manager","full_name":"Other Manager"}}');

-- Simulate Auth identities whose server metadata arrived after the insert
-- trigger, including a legacy account and a profile-only partial account.
insert into auth.users(id,email)
select ('a0230000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
  '99999023'||n::text||'@operators.kmms.invalid' from generate_series(11,18) n;
update auth.users set raw_app_meta_data=jsonb_build_object('ukm_staff_provisioning',jsonb_build_object(
  'role','operator','full_name','Original Name','phone',split_part(email,'@',1),
  'details','Original details','password_change_required',true))
  where id::text like 'a0230000-%' and email like '%@operators.kmms.invalid' and email not like '9999902318@%';
update auth.users set raw_app_meta_data=jsonb_set(raw_app_meta_data,'{ukm_staff_provisioning,created_by}',
  '"a0230000-0000-4000-8000-000000000001"') where email='9999902312@operators.kmms.invalid';
update auth.users set raw_app_meta_data=jsonb_set(raw_app_meta_data,'{ukm_staff_provisioning,role}','"manager"')
  where email='9999902313@operators.kmms.invalid';
update auth.users set raw_app_meta_data=jsonb_set(raw_app_meta_data,'{ukm_staff_provisioning,created_by}',
  '"a0230000-0000-4000-8000-000000000002"') where email='9999902314@operators.kmms.invalid';
update auth.users set last_sign_in_at=clock_timestamp() where email='9999902315@operators.kmms.invalid';
update auth.users set raw_user_meta_data='{"ukm_staff_provisioning":{"role":"operator","phone":"9999902318","full_name":"Spoofed"}}'
  where email='9999902318@operators.kmms.invalid';
insert into public.profiles(id,full_name,phone,role,disabled_at) values
 ('a0230000-0000-4000-8000-000000000016','Disabled','9999902316','operator',clock_timestamp()),
 ('a0230000-0000-4000-8000-000000000017','Preserved Name','9999902317','operator',null);

do $$ declare result jsonb; mobile text; manager_id uuid := 'a0230000-0000-4000-8000-000000000001';
begin
  if public.ukm_operator_provisioning_state('9999902399',manager_id)->>'state'<>'available' then
    raise exception 'Distinct new mobile was unavailable.'; end if;
  foreach mobile in array array['9999902313','9999902314','9999902315','9999902316','9999902318'] loop
    if public.ukm_operator_provisioning_state(mobile,manager_id,true)->>'state'<>'conflict' then
      raise exception 'Unsafe account recovery was accepted for %.',mobile; end if;
  end loop;
  foreach mobile in array array['9999902311','9999902312','9999902317'] loop
    if public.ukm_operator_provisioning_state(mobile,manager_id)->>'state'<>'incomplete' then
      raise exception 'Trusted incomplete account was not identified.'; end if;
    result := public.ukm_operator_provisioning_state(mobile,manager_id,true);
    if result->>'state'<>'recovered' or result->>'full_name'<>'Original Name' then
      raise exception 'Recovery did not preserve the issued name snapshot.'; end if;
    if public.ukm_operator_provisioning_state(mobile,manager_id,true)->>'state'<>'existing' then
      raise exception 'Retry did not identify the complete account.'; end if;
    if (select count(*) from auth.users where email=mobile||'@operators.kmms.invalid')<>1
      or (select count(*) from public.ukm_operators where login=mobile)<>1 then
      raise exception 'Recovery duplicated an account.'; end if;
  end loop;
  if (select full_name from public.profiles where phone='9999902317')<>'Preserved Name' then
    raise exception 'Recovery overwrote existing profile details.'; end if;
  if public.ukm_operator_provisioning_state('9999902314','a0230000-0000-4000-8000-000000000002',true)->>'state'<>'recovered' then
    raise exception 'Issuing Manager could not recover their own account.'; end if;
end $$;

select set_config('request.jwt.claim.sub','a0230000-0000-4000-8000-000000000011',true);
set local role authenticated;
do $$ begin
  if public.ukm_role_for_user() is distinct from 'operator'::public.ukm_role then raise exception 'Recovered account could not access its Operator dashboard.'; end if;
  begin
    perform public.ukm_operator_provisioning_state('9999902399','a0230000-0000-4000-8000-000000000001',true);
    raise exception 'Client acquired privileged recovery access.';
  exception when insufficient_privilege then null; end;
  begin
    perform public.ukm_operator_login_attempt('9999902311');
    raise exception 'Client bypassed the trusted login handler.';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
do $$ declare result jsonb; version uuid;
begin
  for attempt in 1..5 loop
    result := public.ukm_operator_login_attempt('9999902311');
    if result is null then raise exception 'Eligible temporary login was blocked.'; end if;
  end loop;
  if public.ukm_operator_login_attempt('9999902311') is not null then raise exception 'Sixth attempt escaped throttling.'; end if;
  version := (result->>'credential_version')::uuid;
  if not public.ukm_operator_login_success('a0230000-0000-4000-8000-000000000011',version) then
    raise exception 'Verified login could not clear its attempts.'; end if;
  perform public.ukm_finish_operator_password_change('a0230000-0000-4000-8000-000000000011',version);
  result := public.ukm_operator_login_attempt('9999902311');
  if (result->>'password_change_required')::boolean is distinct from false then
    raise exception 'Permanent login did not use the same authorized lookup.'; end if;
  for attempt in 2..5 loop perform public.ukm_operator_login_attempt('9999902311'); end loop;
  if public.ukm_operator_login_attempt('9999902311') is not null then raise exception 'Permanent login escaped throttling.'; end if;
end $$;

select set_config('request.jwt.claim.sub','a0230000-0000-4000-8000-000000000001',true);
set local role authenticated;
select public.ukm_save_operator('a0230000-0000-4000-8000-000000000011','Original Name','9999902311','Original details',false,null);
reset role;
do $$ begin
  if public.ukm_operator_login_attempt('9999902311') is not null then raise exception 'Disabled account could log in.'; end if;
end $$;
select set_config('request.jwt.claim.sub','a0230000-0000-4000-8000-000000000011',true);
set local role authenticated;
do $$ begin
  if public.ukm_role_for_user() is not null or public.ukm_profile() is not null then
    raise exception 'Disabled account retained protected access.'; end if;
end $$;
reset role;
select set_config('request.jwt.claim.sub','a0230000-0000-4000-8000-000000000001',true);
set local role authenticated;
select public.ukm_save_operator('a0230000-0000-4000-8000-000000000011','Original Name','9999902311','Original details',true,null);
reset role;
do $$ begin
  if not public.ukm_operator_login_success('a0230000-0000-4000-8000-000000000011',
    (select credential_version from public.ukm_operators where login='9999902311')) then
    raise exception 'Manager could not enable the account.'; end if;
  if public.ukm_operator_login_attempt('9999902311') is null then raise exception 'Enabled account could not log in.'; end if;
end $$;
rollback;
