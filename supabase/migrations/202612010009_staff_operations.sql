begin;

alter table public.jobs add column archived_at timestamptz;
create index schedules_job_idx on public.schedules(job_id) where job_id is not null;

create or replace view public.ukm_jobs with (security_invoker=true) as
  select j.id,j.job_number,j.job_number_key,j.job_date,j.party_id,j.yarn,
    j.created_at,j.updated_at,j.created_by,j.updated_by,p.name as party,
    coalesce(t.ordered,0) as ordered_kg,coalesce(t.produced,0) as produced_kg,
    coalesce(t.done,false) as completed,j.archived_at
  from public.jobs j join public.parties p on p.id=j.party_id
  left join lateral (
    select sum(ordered_kg) ordered,sum(produced_kg) produced,bool_and(completed) done
    from public.ukm_program_totals where job_id=j.id
  ) t on true;

create table public.ukm_events (
  id bigint generated always as identity primary key,
  category text not null check (category in ('schedule','job')),
  action text not null,
  actor uuid references public.profiles(id) on delete set null,
  actor_name text not null,
  actor_role public.ukm_role not null,
  subject jsonb not null,
  recorded_at timestamptz not null default clock_timestamp()
);
create index ukm_events_category_idx on public.ukm_events(category,id desc);
create table public.ukm_event_reads (
  user_id uuid references public.profiles(id) on delete cascade,
  event_id bigint references public.ukm_events(id) on delete cascade,
  primary key (user_id,event_id)
);
alter table public.ukm_events enable row level security;
alter table public.ukm_event_reads enable row level security;
revoke all on public.ukm_events,public.ukm_event_reads from public,anon,authenticated;
grant select on public.ukm_events,public.ukm_event_reads to authenticated;
create policy ukm_staff_events on public.ukm_events for select to authenticated using (
  (select public.ukm_role_for_user()) = 'admin' or
  ((select public.ukm_role_for_user()) = 'manager' and category='schedule')
);
create policy ukm_own_event_reads on public.ukm_event_reads for select to authenticated using (
  user_id=(select auth.uid()) and (select public.ukm_role_for_user()) is not null
);
alter publication supabase_realtime add table public.ukm_events,public.ukm_event_reads;

create function public.ukm_emit_event(p_category text,p_action text,p_subject jsonb) returns void
language sql security definer set search_path='' as $$
  insert into public.ukm_events(category,action,actor,actor_name,actor_role,subject)
  select p_category,p_action,id,full_name,role,p_subject
  from public.profiles where id=auth.uid() and public.ukm_role_for_user() is not null;
$$;

create function public.ukm_schedule_event() returns trigger
language plpgsql security definer set search_path='' as $$
declare booking public.schedules; before_dates jsonb; after_dates jsonb; kind text;
begin
  booking := case when tg_op='DELETE' then old else new end;
  if tg_op='UPDATE' and
    (old.machine_id,old.dia,old.start_date,old.end_date,old.remarks,old.job_id,old.party_id)
    is not distinct from
    (new.machine_id,new.dia,new.start_date,new.end_date,new.remarks,new.job_id,new.party_id)
  then return null; end if;
  if tg_op<>'INSERT' then before_dates := jsonb_build_array(old.start_date,old.end_date); end if;
  if tg_op<>'DELETE' then after_dates := jsonb_build_array(new.start_date,new.end_date); end if;
  kind := case when tg_op='INSERT' then 'created' when tg_op='DELETE' then 'cancelled'
    when before_dates is distinct from after_dates or old.machine_id is distinct from new.machine_id
    then 'rescheduled' else 'updated' end;
  perform public.ukm_emit_event('schedule',kind,jsonb_build_object(
    'id',booking.id,'dia',booking.dia,'remarks',booking.remarks,
    'machine',(select name from public.machines where id=booking.machine_id),
    'previous',before_dates,'current',after_dates));
  return null;
end $$;
create trigger ukm_schedule_event after insert or update or delete on public.schedules
  for each row execute function public.ukm_schedule_event();

create function public.ukm_job_snapshot(p_id uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select to_jsonb(j) || jsonb_build_object('programs',coalesce((
    select jsonb_agg(jsonb_build_object('position',p.position,'dia',p.dia,
      'loop_length',p.loop_length,'specification',p.specification,'remarks',p.remarks,
      'ordered_kg',p.ordered_kg,'produced_kg',p.produced_kg,'balance_kg',p.balance_kg)
      order by p.position,p.id) from public.ukm_program_totals p where p.job_id=j.id
  ),'[]'))
  from public.ukm_jobs j where j.id=p_id
$$;

create function public.ukm_job_event() returns trigger
language plpgsql security definer set search_path='' as $$
declare details jsonb;
begin
  if public.ukm_role_for_user() is distinct from 'manager' then return null; end if;
  details := public.ukm_job_snapshot(new.id);
  if details is not null then
    perform public.ukm_emit_event('job',case when tg_op='INSERT' then 'created'
      when new.archived_at is not null and old.archived_at is null then 'archived'
      else 'updated' end,details);
  end if;
  return null;
end $$;
-- The job writer saves its programs after writing the parent job.
create constraint trigger ukm_job_event after insert or update on public.jobs
  deferrable initially deferred for each row execute function public.ukm_job_event();

create function public.ukm_require_open_job() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='jobs' then
    if old.archived_at is not null then raise exception 'This job is archived.'; end if;
  elsif exists(
    select from public.job_programs p join public.jobs j on j.id=p.job_id
    where p.id=new.program_id and j.archived_at is not null
  ) then raise exception 'This job is archived.'; end if;
  if tg_op='UPDATE' then
    new.updated_at := greatest(new.updated_at,old.updated_at+interval '1 microsecond');
  end if;
  return new;
end $$;
create trigger ukm_guard_archived_job before update on public.jobs
  for each row execute function public.ukm_require_open_job();
create trigger ukm_guard_archived_production before insert or update on public.production_entries
  for each row execute function public.ukm_require_open_job();

create function public.ukm_remove_job(p_id uuid,p_version timestamptz) returns text
language plpgsql security definer set search_path='' as $$
declare job public.jobs; details jsonb;
begin
  perform public.ukm_require_manager();
  select * into job from public.jobs where id=p_id for update;
  if not found or job.updated_at is distinct from p_version or job.archived_at is not null then
    raise exception 'This job changed in another session. Reload and try again.';
  end if;
  if not (
    exists(select from public.job_programs p join public.production_entries e on e.program_id=p.id where p.job_id=p_id)
    or exists(select from public.schedules where job_id=p_id)
    or exists(select from public.machine_status where job_id=p_id)
  ) then
    begin
      details := public.ukm_job_snapshot(p_id);
      delete from public.job_programs where job_id=p_id;
      delete from public.jobs where id=p_id;
      perform public.ukm_emit_event('job','deleted',details);
      return 'deleted';
    exception when foreign_key_violation then
      -- A dependency added concurrently keeps the job and all of its programs.
    end;
  end if;
  update public.jobs set archived_at=clock_timestamp(),updated_at=clock_timestamp(),
    updated_by=auth.uid() where id=p_id;
  return 'archived';
end $$;

create function public.ukm_delete_production(p_id uuid,p_version timestamptz) returns void
language plpgsql security definer set search_path='' as $$
declare job public.jobs; stamp timestamptz;
begin
  perform public.ukm_require_manager();
  -- Use the same lock order as the production writer.
  select j.* into job from public.production_entries e
    join public.job_programs p on p.id=e.program_id join public.jobs j on j.id=p.job_id
    where e.id=p_id for update of j;
  if not found then raise exception 'This production entry is unavailable.'; end if;
  if job.archived_at is not null then raise exception 'This job is archived.'; end if;
  select updated_at into stamp from public.production_entries where id=p_id for update;
  if not found or stamp is distinct from p_version then
    raise exception 'Production changed in another session. Reload before deleting.';
  end if;
  delete from public.production_entries where id=p_id;
end $$;

create function public.ukm_manage_booking(p_machine smallint,p_id uuid,p_version timestamptz,
    p_start date,p_end date,p_remarks text,p_cancel boolean) returns void
language plpgsql security definer set search_path='' as $$
declare booking public.schedules; diameter text; note text := coalesce(trim(p_remarks),'');
  today date := (clock_timestamp() at time zone 'Asia/Kolkata')::date;
begin
  if public.ukm_role_for_user() is null then raise exception 'Staff access is required.'; end if;
  select dia into diameter from public.machines where id=p_machine and removed_at is null for update;
  if not found then raise exception 'Machine is unavailable.'; end if;
  if p_id is not null then
    select * into booking from public.schedules where id=p_id and machine_id=p_machine for update;
    if not found or booking.updated_at is distinct from p_version then
      raise exception 'This booking changed in another session. Reload and try again.';
    end if;
    if booking.end_date<today then raise exception 'This booking has already ended.'; end if;
  end if;
  if p_cancel is true then
    if p_id is null then raise exception 'Select a booking to cancel.'; end if;
    delete from public.schedules where id=p_id;
    return;
  end if;
  if p_start is null or p_end is null or p_end<p_start or p_end-p_start>365
    or (p_start<today and p_start is distinct from booking.start_date) or p_end<today
    or length(note)>360 then raise exception 'Choose valid booking dates and remarks.'; end if;
  if p_id is null then
    if diameter is null then raise exception 'Assign a DIA to this machine before booking it.'; end if;
    insert into public.schedules(machine_id,dia,start_date,end_date,remarks)
      values(p_machine,diameter,p_start,p_end,note);
  else
    update public.schedules set start_date=p_start,end_date=p_end,remarks=note,
      updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond'),updated_by=auth.uid()
    where id=p_id and (start_date,end_date,remarks) is distinct from (p_start,p_end,note);
  end if;
exception when exclusion_violation then
  raise exception 'This machine already has a booking during the selected dates.';
end $$;

create function public.ukm_bookings(p_first date,p_last date) returns jsonb
language sql stable security invoker set search_path='' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',s.id,'machine_id',s.machine_id,'start_date',s.start_date,'end_date',s.end_date,
    'updated_at',s.updated_at,'remarks',s.remarks) order by s.start_date,s.id),'[]')
  from public.schedules s
  where s.machine_id is not null and s.start_date<=p_last and s.end_date>=p_first
$$;

create function public.ukm_inbox() returns jsonb
language sql stable security invoker set search_path='' as $$
  with inbox as (
    select e.*,r.event_id is not null as is_read
    from public.ukm_events e left join public.ukm_event_reads r on r.event_id=e.id
    where e.actor is distinct from auth.uid()
      and e.recorded_at>=(select created_at from public.profiles where id=auth.uid())
  ), recent as (select * from inbox order by id desc limit 60)
  select jsonb_build_object(
    'unread',(select count(*) from inbox where not is_read),
    'events',coalesce((select jsonb_agg(to_jsonb(recent) order by id desc) from recent),'[]'))
$$;

create function public.ukm_mark_read(p_id bigint,p_through bigint) returns void
language plpgsql security definer set search_path='' as $$
declare staff_role public.ukm_role := public.ukm_role_for_user();
begin
  if staff_role is null then raise exception 'Staff access is required.'; end if;
  insert into public.ukm_event_reads(user_id,event_id)
  select auth.uid(),e.id from public.ukm_events e
  where (e.id=p_id or e.id<=p_through) and e.actor is distinct from auth.uid()
    and (staff_role='admin' or e.category='schedule')
    and e.recorded_at>=(select created_at from public.profiles where id=auth.uid())
  on conflict do nothing;
end $$;

create function public.ukm_recent_activity() returns jsonb
language sql stable security definer set search_path='' as $$
  with recent as (
    select a.*,coalesce(a.after_row,a.before_row) as item
    from public.audit_logs a
    where public.ukm_role_for_user()='admin' and
      a.table_name in ('jobs','production_entries','schedules','machines')
    order by a.recorded_at desc,a.id desc limit 20
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'table',a.table_name,'action',case when a.table_name='jobs'
       and a.after_row->>'archived_at' is not null and a.before_row->>'archived_at' is null
       then 'archive' else lower(a.operation) end,
    'recorded_at',a.recorded_at,'actor_name',p.full_name,
    'label',case a.table_name
      when 'jobs' then a.item->>'job_number'
      when 'machines' then a.item->>'name'
      when 'schedules' then coalesce(m.name,'DIA '||(a.item->>'dia'))
      when 'production_entries' then concat_ws(' · ',j.job_number,'DIA '||pr.dia,a.item->>'production_date')
    end
  ) order by a.recorded_at desc,a.id desc),'[]')
  from recent a left join public.profiles p on p.id=a.actor
  left join public.machines m on a.table_name='schedules' and m.id=(a.item->>'machine_id')::smallint
  left join public.job_programs pr on a.table_name='production_entries' and pr.id=(a.item->>'program_id')::uuid
  left join public.jobs j on j.id=pr.job_id
$$;

revoke all on function public.ukm_emit_event(text,text,jsonb),public.ukm_schedule_event(),
  public.ukm_job_snapshot(uuid),public.ukm_job_event(),public.ukm_require_open_job(),
  public.ukm_remove_job(uuid,timestamptz),public.ukm_delete_production(uuid,timestamptz),
  public.ukm_manage_booking(smallint,uuid,timestamptz,date,date,text,boolean),
  public.ukm_bookings(date,date),public.ukm_inbox(),public.ukm_mark_read(bigint,bigint),
  public.ukm_recent_activity() from public,anon,authenticated;
grant execute on function public.ukm_remove_job(uuid,timestamptz),
  public.ukm_delete_production(uuid,timestamptz),
  public.ukm_manage_booking(smallint,uuid,timestamptz,date,date,text,boolean),
  public.ukm_bookings(date,date),public.ukm_inbox(),public.ukm_mark_read(bigint,bigint),
  public.ukm_recent_activity() to authenticated;

create function public.ukm_report_selection(p_start date,p_end date,p_jobs uuid[],p_dias text[])
returns jsonb language sql stable security invoker set search_path='' as $$
  with matching_programs as (
    select pr.*, j.job_number,j.job_date,j.party_id,p.name as party,j.yarn,s.name as specification
    from public.job_programs pr join public.jobs j on j.id=pr.job_id
    join public.parties p on p.id=j.party_id join public.specifications s on s.id=pr.specification_id
    where (p_jobs is null or (j.id=any(p_jobs) and j.job_date<=p_end))
      and (p_dias is null or pr.dia=any(p_dias))
  ), entries as (
    select e.*, pr.dia,pr.position as program_position,pr.job_id,pr.job_number,
      pr.party_id,pr.party,pr.yarn,pr.loop_length,pr.specification,pr.remarks
    from public.production_entries e join matching_programs pr on pr.id=e.program_id
    where p_start is not null and p_end is not null and p_start<=p_end and e.production_date>=p_start
      and e.production_date<=p_end
  ), period_days as (
    select program_id,production_date,
      coalesce(sum(quantity_kg) filter (where shift='morning'),0) as morning_kg,
      coalesce(sum(quantity_kg) filter (where shift='night'),0) as night_kg,
      sum(quantity_kg) as daily_kg
    from entries group by program_id,production_date
  ), period as (
    select program_id,sum(daily_kg) as period_kg from period_days group by program_id
  ), included as (
    select pr.*,coalesce(period.period_kg,0) as period_kg
    from matching_programs pr left join period on period.program_id=pr.id
    where period.program_id is not null or p_jobs is not null
  ), history_days as (
    select e.program_id,e.production_date,sum(e.quantity_kg) as all_shifts_kg
    from public.production_entries e join included pr on pr.id=e.program_id
    where e.production_date<=p_end
    group by e.program_id,e.production_date
  ), history as (
    select program_id,production_date,sum(all_shifts_kg) over (
      partition by program_id order by production_date rows unbounded preceding
    ) as cumulative_kg
    from history_days
  ), end_totals as (
    select distinct on (program_id) program_id,cumulative_kg
    from history order by program_id,production_date desc
  ), programs as (
    select pr.*,coalesce(t.cumulative_kg,0) as produced_kg,
      pr.ordered_kg-coalesce(t.cumulative_kg,0) as balance_kg,
      case when p_end is not null then pr.ordered_kg-coalesce(t.cumulative_kg,0) end as balance_on_end_kg,
      coalesce(t.cumulative_kg,0)>=pr.ordered_kg as completed,t.program_id is not null as has_history
    from included pr left join end_totals t on t.program_id=pr.id
  ), details as (
    select d.*,pr.job_id,pr.job_number,pr.party_id,pr.party,pr.dia,pr.position as program_position,
      pr.loop_length,pr.specification,pr.ordered_kg,h.cumulative_kg,
      pr.ordered_kg-h.cumulative_kg as balance_kg
    from period_days d join included pr on pr.id=d.program_id
    join history h on h.program_id=d.program_id and h.production_date=d.production_date
  )
  select jsonb_build_object(
    'programs',coalesce((select jsonb_agg(to_jsonb(p) order by party,job_number,position,id) from programs p),'[]'),
    'entries',coalesce((select jsonb_agg(to_jsonb(e) order by production_date,shift,party,job_number,program_position,id) from entries e),'[]'),
    'days',coalesce((select jsonb_agg(to_jsonb(d) order by production_date,party,job_number,program_position,program_id) from details d),'[]'));
$$;

revoke all on function public.ukm_report_selection(date,date,uuid[],text[]) from public,anon,authenticated;
grant execute on function public.ukm_report_selection(date,date,uuid[],text[]) to authenticated;

notify pgrst, 'reload schema';
commit;
