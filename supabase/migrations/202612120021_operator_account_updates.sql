begin;

alter table public.ukm_operators
  add column password_change_required boolean not null default false,
  add column credential_version uuid not null default gen_random_uuid(),
  add column temporary_login_attempts integer not null default 0,
  add column temporary_login_locked_until timestamptz;

-- Active operators with a temporary password may authenticate only to replace it.
create or replace function public.ukm_role_for_user() returns public.ukm_role
language sql stable security definer set search_path='' as $$
  select p.role from public.profiles p where p.id=auth.uid() and p.disabled_at is null
    and not exists(select from public.ukm_operators o where o.id=p.id and o.password_change_required)
$$;

create or replace function public.ukm_profile() returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object('id',p.id,'full_name',p.full_name,'role',p.role,
    'email',u.email,'phone',p.phone,'mill_id','unique-knitting-mills',
    'details',o.details,'photo_path',o.photo_path,'login',o.login,
    'password_change_required',coalesce(o.password_change_required,false))
  from public.profiles p join auth.users u on u.id=p.id
  left join public.ukm_operators o on o.id=p.id
  where p.id=auth.uid() and p.disabled_at is null
$$;

create or replace function public.ukm_provision_staff_profile() returns trigger
language plpgsql security definer set search_path='' as $$
declare staff jsonb := new.raw_app_meta_data->'ukm_staff_provisioning'; normalized_phone text;
begin
  if staff is not null then
    insert into public.profiles(id,full_name,phone,role)
      values(new.id,staff->>'full_name',coalesce(staff->>'phone',''),(staff->>'role')::public.ukm_role);
    if staff->>'role'='operator' then
      normalized_phone := regexp_replace(coalesce(staff->>'phone',''),'[^0-9]','','g');
      insert into public.ukm_operators(id,phone,login,details,password_change_required)
        values(new.id,normalized_phone,normalized_phone,coalesce(staff->>'details',''),
          coalesce((staff->>'password_change_required')::boolean,true));
    end if;
  end if;
  return new;
end $$;

create function public.ukm_edit_own_operator(p_name text,p_details text,p_photo text) returns void
language plpgsql security definer set search_path='' as $$
begin
  if public.ukm_role_for_user() is distinct from 'operator'::public.ukm_role then
    raise exception 'Active Operator access is required.' using errcode='42501'; end if;
  if p_name is null or length(trim(p_name)) not between 1 and 120 or length(coalesce(p_details,''))>1000 then
    raise exception 'Enter a name and additional details of up to 1000 characters.'; end if;
  if p_photo is not null and (p_photo not like auth.uid()::text||'/%' or p_photo like '%..%' or length(p_photo)>240) then
    raise exception 'Invalid operator profile photo.'; end if;
  update public.ukm_operators set details=coalesce(p_details,''),photo_path=p_photo,updated_at=clock_timestamp()
    where id=auth.uid();
  if not found then raise exception 'This operator is unavailable.'; end if;
  update public.profiles set full_name=trim(p_name) where id=auth.uid() and role='operator';
end $$;
revoke all on function public.ukm_edit_own_operator(text,text,text) from public,anon,authenticated;
grant execute on function public.ukm_edit_own_operator(text,text,text) to authenticated;

-- Only the verified Edge handler can change the credential gate. The version
-- prevents an in-flight password change from clearing a later Manager reset.
create function public.ukm_begin_operator_password_reset(p_operator uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare version uuid;
begin
  update public.ukm_operators set password_change_required=true,credential_version=gen_random_uuid(),
    temporary_login_attempts=0,temporary_login_locked_until=null,
    updated_at=clock_timestamp() where id=p_operator returning credential_version into version;
  if not found then raise exception 'This operator is unavailable.'; end if;
  return version;
end $$;
create function public.ukm_finish_operator_password_change(p_operator uuid,p_version uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
  update public.ukm_operators o set password_change_required=false,updated_at=clock_timestamp()
    from public.profiles p where o.id=p_operator and p.id=o.id and p.disabled_at is null
      and p.role='operator' and o.credential_version=p_version;
  if not found then raise exception 'Account access changed. Sign in again before changing the password.'; end if;
end $$;
revoke all on function public.ukm_begin_operator_password_reset(uuid),
  public.ukm_finish_operator_password_change(uuid,uuid) from public,anon,authenticated;
grant execute on function public.ukm_begin_operator_password_reset(uuid),
  public.ukm_finish_operator_password_change(uuid,uuid) to service_role;

-- Password verification stays in the trusted Auth handler. This operation only
-- throttles temporary sign-in attempts and returns the immutable account identity.
create function public.ukm_operator_temporary_attempt(p_login text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare operator public.ukm_operators; attempts integer;
begin
  select o.* into operator from public.ukm_operators o join public.profiles p on p.id=o.id
    where o.login=p_login and p.role='operator' and p.disabled_at is null and o.password_change_required for update of o;
  if not found or operator.temporary_login_locked_until>clock_timestamp() then return null; end if;
  attempts := case when operator.temporary_login_locked_until is not null then 1 else operator.temporary_login_attempts+1 end;
  update public.ukm_operators set temporary_login_attempts=attempts,
    temporary_login_locked_until=case when attempts>=5 then clock_timestamp()+interval '15 minutes' else null end
    where id=operator.id;
  return jsonb_build_object('id',operator.id,'login',operator.login,'credential_version',operator.credential_version);
end $$;
create function public.ukm_operator_temporary_success(p_operator uuid,p_version uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  update public.ukm_operators o set temporary_login_attempts=0,temporary_login_locked_until=null
    from public.profiles p where o.id=p_operator and p.id=o.id and p.disabled_at is null
      and o.password_change_required and o.credential_version=p_version;
  return found;
end $$;
revoke all on function public.ukm_operator_temporary_attempt(text),
  public.ukm_operator_temporary_success(uuid,uuid) from public,anon,authenticated;
grant execute on function public.ukm_operator_temporary_attempt(text),
  public.ukm_operator_temporary_success(uuid,uuid) to service_role;

create policy operator_own_photo_insert on storage.objects for insert to authenticated with check (
  bucket_id='operator-photos' and public.ukm_role_for_user()='operator'
    and (storage.foldername(name))[1]=auth.uid()::text);
create policy operator_own_photo_update on storage.objects for update to authenticated using (
  bucket_id='operator-photos' and public.ukm_role_for_user()='operator'
    and (storage.foldername(name))[1]=auth.uid()::text) with check (
  bucket_id='operator-photos' and public.ukm_role_for_user()='operator'
    and (storage.foldername(name))[1]=auth.uid()::text);

notify pgrst,'reload schema';
commit;
