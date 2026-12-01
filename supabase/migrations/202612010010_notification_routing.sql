begin;

create function public.ukm_receives_notice(
  p_recipient public.ukm_role,p_category text,p_action text,p_actor_role public.ukm_role
) returns boolean
language sql immutable set search_path='' as $$
  select coalesce(
    (p_recipient='admin' and p_actor_role='manager'
      and p_category='job' and p_action in ('created','deleted'))
    or (p_recipient='manager' and p_actor_role='admin'
      and p_category='schedule' and p_action in ('created','rescheduled','cancelled')),
    false
  )
$$;
revoke all on function public.ukm_receives_notice(public.ukm_role,text,text,public.ukm_role)
  from public,anon,authenticated;
grant execute on function public.ukm_receives_notice(public.ukm_role,text,text,public.ukm_role)
  to authenticated;

-- Existing events and audit records stay stored. The policy also filters older inbox entries.
alter policy ukm_staff_events on public.ukm_events using (
  public.ukm_receives_notice((select public.ukm_role_for_user()),category,action,actor_role)
);

create or replace function public.ukm_emit_event(p_category text,p_action text,p_subject jsonb)
returns void language sql security definer set search_path='' as $$
  insert into public.ukm_events(category,action,actor,actor_name,actor_role,subject)
  select p_category,p_action,id,full_name,role,p_subject
  from public.profiles where id=auth.uid() and public.ukm_role_for_user() is not null
    and (public.ukm_receives_notice('admin',p_category,p_action,role)
      or public.ukm_receives_notice('manager',p_category,p_action,role));
$$;

create or replace function public.ukm_job_event() returns trigger
language plpgsql security definer set search_path='' as $$
declare details jsonb;
begin
  if public.ukm_role_for_user() is distinct from 'manager' then return null; end if;
  details := public.ukm_job_snapshot(new.id);
  if details is not null then
    perform public.ukm_emit_event('job','created',details);
  end if;
  return null;
end $$;

drop trigger ukm_job_event on public.jobs;
create constraint trigger ukm_job_event after insert on public.jobs
  deferrable initially deferred for each row execute function public.ukm_job_event();

create or replace function public.ukm_mark_read(p_id bigint,p_through bigint) returns void
language plpgsql security definer set search_path='' as $$
declare staff_role public.ukm_role := public.ukm_role_for_user();
begin
  if staff_role is null then raise exception 'Staff access is required.'; end if;
  insert into public.ukm_event_reads(user_id,event_id)
  select auth.uid(),e.id from public.ukm_events e
  where (e.id=p_id or e.id<=p_through) and e.actor is distinct from auth.uid()
    and public.ukm_receives_notice(staff_role,e.category,e.action,e.actor_role)
    and e.recorded_at>=(select created_at from public.profiles where id=auth.uid())
  on conflict do nothing;
end $$;

notify pgrst, 'reload schema';
commit;
