begin;

-- Only the authorized account handler may inspect Auth identities or repair a
-- never-used provisioned account. A complete account is never reset by a retry.
create function public.ukm_operator_provisioning_state(
  p_login text, p_manager uuid, p_recover boolean default false
) returns jsonb language plpgsql security definer set search_path='' as $$
declare account auth.users; staff jsonb; existing public.profiles; operator_id uuid;
begin
  if p_login is null or p_login !~ '^[0-9]{10,15}$' or not exists(
    select from public.profiles where id=p_manager and role='manager' and disabled_at is null
  ) then raise exception 'Active Manager access and a valid mobile number are required.' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('operator:'||p_login,0));
  select id into operator_id from public.ukm_operators where phone=p_login or login=p_login limit 1;
  if found then return jsonb_build_object('state','existing','id',operator_id); end if;
  select * into account from auth.users where lower(email)=p_login||'@operators.kmms.invalid' for update;
  if not found then return jsonb_build_object('state','available'); end if;
  staff := account.raw_app_meta_data->'ukm_staff_provisioning';
  select * into existing from public.profiles where id=account.id for update;
  -- Legacy ownership is established by the canonical identity and trusted
  -- provisioning metadata. New incomplete accounts also belong to their issuer.
  if staff is null or staff->>'role' is distinct from 'operator'
    or regexp_replace(coalesce(staff->>'phone',''),'[^0-9]','','g')<>p_login
    or (staff ? 'created_by' and staff->>'created_by' is distinct from p_manager::text)
    or account.last_sign_in_at is not null
    or coalesce((staff->>'password_change_required')::boolean,true) is not true
    or length(trim(coalesce(staff->>'full_name',''))) not between 1 and 120
    or length(coalesce(staff->>'details',''))>1000
    or (existing.id is not null and (existing.role<>'operator' or existing.disabled_at is not null
      or regexp_replace(existing.phone,'[^0-9]','','g')<>p_login)) then
    return jsonb_build_object('state','conflict');
  end if;
  if p_recover then
    insert into public.profiles(id,full_name,phone,role)
      values(account.id,staff->>'full_name',p_login,'operator') on conflict(id) do nothing;
    insert into public.ukm_operators(id,phone,login,details,password_change_required)
      values(account.id,p_login,p_login,coalesce(staff->>'details',''),true);
  end if;
  return jsonb_build_object('state',case when p_recover then 'recovered' else 'incomplete' end,
    'id',account.id,'full_name',staff->>'full_name');
end $$;
revoke all on function public.ukm_operator_provisioning_state(text,uuid,boolean) from public,anon,authenticated;
grant execute on function public.ukm_operator_provisioning_state(text,uuid,boolean) to service_role;

-- Reuse the existing attempt counters for both temporary and permanent login.
-- The old temporary-only RPCs remain compatible with older clients/functions.
create function public.ukm_operator_login_attempt(p_login text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare operator public.ukm_operators; attempts integer;
begin
  select o.* into operator from public.ukm_operators o join public.profiles p on p.id=o.id
    where o.login=p_login and p.role='operator' and p.disabled_at is null for update of o;
  if not found or operator.temporary_login_locked_until>clock_timestamp() then return null; end if;
  attempts := case when operator.temporary_login_locked_until is not null then 1 else operator.temporary_login_attempts+1 end;
  update public.ukm_operators set temporary_login_attempts=attempts,
    temporary_login_locked_until=case when attempts>=5 then clock_timestamp()+interval '15 minutes' else null end
    where id=operator.id;
  return jsonb_build_object('id',operator.id,'login',operator.login,'credential_version',operator.credential_version,
    'password_change_required',operator.password_change_required);
end $$;
create function public.ukm_operator_login_success(p_operator uuid,p_version uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  update public.ukm_operators o set temporary_login_attempts=0,temporary_login_locked_until=null
    from public.profiles p where o.id=p_operator and p.id=o.id and p.disabled_at is null
      and p.role='operator' and o.credential_version=p_version;
  return found;
end $$;
revoke all on function public.ukm_operator_login_attempt(text),
  public.ukm_operator_login_success(uuid,uuid) from public,anon,authenticated;
grant execute on function public.ukm_operator_login_attempt(text),
  public.ukm_operator_login_success(uuid,uuid) to service_role;

notify pgrst,'reload schema';
commit;
