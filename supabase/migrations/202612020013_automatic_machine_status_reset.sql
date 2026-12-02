begin;

alter table public.ukm_events
  drop constraint ukm_events_category_check,
  alter column actor_role drop not null,
  add column reset_at timestamptz unique,
  add constraint ukm_events_category_check check (
    (category in ('schedule','job') and actor_role is not null and reset_at is null)
    or (category='machine_status' and action='reset' and reset_at is not null
      and actor is null and actor_role is null)
  );

create or replace function public.ukm_receives_notice(
  p_recipient public.ukm_role,p_category text,p_action text,p_actor_role public.ukm_role
) returns boolean
language sql immutable set search_path='' as $$
  select coalesce(
    (p_recipient='admin' and p_actor_role='manager'
      and p_category='job' and p_action='created')
    or (p_recipient='manager' and p_actor_role='admin'
      and p_category='schedule' and p_action in ('created','rescheduled','cancelled'))
    or (p_recipient in ('admin','manager') and p_actor_role is null
      and p_category='machine_status' and p_action='reset'),
    false
  )
$$;

create function public.ukm_reset_daily_machine_status(p_reset_at timestamptz) returns void
language plpgsql set search_path='' as $$
declare
  local_reset timestamp := p_reset_at at time zone 'Asia/Kolkata';
  reset_date date := local_reset::date;
  reset_time time := local_reset::time;
  affected_machines jsonb;
begin
  if p_reset_at is null or p_reset_at > statement_timestamp()
    or reset_time not in (time '09:30',time '21:00') then
    raise exception 'A valid scheduled machine reset time is required.';
  end if;

  -- Serialize retries and use the same machine locks as the Manager write RPC.
  perform pg_advisory_xact_lock(35680930);
  if exists(select from public.ukm_events where reset_at=p_reset_at) then return; end if;
  perform 1 from public.machines where removed_at is null order by id for update;

  -- The morning reset also closes any status left running overnight on the
  -- previous date. The status audit trigger records each change.
  with reset_dates as (
    select reset_date as status_date
    union all select reset_date-1 where reset_time=time '09:30'
  ), stopped as (
    insert into public.daily_machine_status as current_status
      (machine_id,date,running,updated_at)
    select m.id,day.status_date,false,clock_timestamp()
    from public.machines m cross join reset_dates day
    left join public.daily_machine_status d on d.machine_id=m.id and d.date=day.status_date
    left join lateral (
      -- Match the legacy fallback in ukm_machine_day when no daily row exists.
      select s.status,s.updated_at from (
        select shift,status,updated_at from public.machine_status
          where machine_id=m.id and shift_date=day.status_date
        union all
        select shift,status,updated_at from public.machine_status_history
          where machine_id=m.id and shift_date=day.status_date
      ) s where s.status in ('running','stopped') order by s.shift desc limit 1
    ) legacy on d.machine_id is null
    where m.removed_at is null and coalesce(d.running,legacy.status='running',false)
      and coalesce(d.updated_at,legacy.updated_at)<=p_reset_at
    on conflict(machine_id,date) do update set running=false,
      updated_at=excluded.updated_at,updated_by=null,revision=current_status.revision+1
    where current_status.running and current_status.updated_at<=p_reset_at
    returning machine_id
  )
  select coalesce(jsonb_agg(m.name order by m.name,m.id),'[]'::jsonb)
  into affected_machines
  from public.machines m where m.id in (select machine_id from stopped);

  insert into public.ukm_events(category,action,actor_name,reset_at,subject)
  values('machine_status','reset','Automatic Machine Status Reset',p_reset_at,jsonb_build_object(
    'time_label',to_char(local_reset,'FMHH12:MI AM'),
    'count',jsonb_array_length(affected_machines),'machines',affected_machines));
end
$$;

revoke all on function public.ukm_reset_daily_machine_status(timestamptz)
  from public,anon,authenticated,service_role;

-- Supabase Cron runs in UTC. Resolve the scheduled date in Asia/Kolkata.
select cron.schedule('ukm-machine-reset-evening','30 15 * * *',$cron$
  select public.ukm_reset_daily_machine_status(
    ((statement_timestamp() at time zone 'Asia/Kolkata')::date + time '21:00') at time zone 'Asia/Kolkata');
$cron$);
select cron.schedule('ukm-machine-reset-morning','0 4 * * *',$cron$
  select public.ukm_reset_daily_machine_status(
    ((statement_timestamp() at time zone 'Asia/Kolkata')::date + time '09:30') at time zone 'Asia/Kolkata');
$cron$);

notify pgrst, 'reload schema';
commit;
