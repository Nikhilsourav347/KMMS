begin;

-- Each confirmation starts a new completion period. Reopening ends that
-- period so a historical report can still see its original reason and totals.
create table public.ukm_program_completions (
  program_id uuid not null references public.job_programs,
  completed_at timestamptz not null default clock_timestamp(),
  completed_by uuid references auth.users on delete set null,
  completed_by_name text,
  completion_reason text check (length(completion_reason)<=1000),
  ordered_kg numeric not null check (ordered_kg>0),
  actual_kg numeric not null check (actual_kg>=ordered_kg*0.90),
  loss_kg numeric generated always as (greatest(ordered_kg-actual_kg,0)) stored,
  excess_kg numeric generated always as (greatest(actual_kg-ordered_kg,0)) stored,
  legacy boolean not null default false,
  reopened_at timestamptz check (reopened_at>completed_at),
  reopened_by uuid references auth.users on delete set null,
  reopen_reason text check (length(trim(reopen_reason)) between 1 and 1000),
  primary key (program_id,completed_at),
  check (legacy or actual_kg=ordered_kg or nullif(trim(completion_reason),'') is not null),
  check ((reopened_at is null)=(reopen_reason is null))
);
create unique index ukm_one_active_program_completion
  on public.ukm_program_completions(program_id) where reopened_at is null;
alter table public.ukm_program_completions enable row level security;
revoke all on public.ukm_program_completions from public,anon,authenticated;
grant select on public.ukm_program_completions to authenticated;
create policy staff_read on public.ukm_program_completions for select to authenticated
  using ((select public.ukm_role_for_user()) is not null);

-- Freeze existing automatic completions using their real totals. The row's
-- effective time is the migration boundary. The original action time, name
-- and reason are unknown and are shown as such.
lock table public.jobs,public.job_programs,public.production_entries in share row exclusive mode;
insert into public.ukm_program_completions(program_id,completed_at,ordered_kg,actual_kg,legacy)
select id,statement_timestamp(),ordered_kg,produced_kg,true
from public.ukm_program_totals where completed;

create trigger record_audit after insert or update on public.ukm_program_completions
  for each row execute function public.ukm_audit();
alter publication supabase_realtime add table public.ukm_program_completions;

create or replace view public.ukm_program_totals with (security_invoker=true) as
  select p.*,s.name as specification,t.produced as produced_kg,
    case when c.program_id is not null then 0 else greatest(p.ordered_kg-t.produced,0) end as balance_kg,
    c.program_id is not null as completed,t.entry_count>0 as has_history,
    coalesce(c.loss_kg,0) as loss_kg,greatest(t.produced-p.ordered_kg,0) as excess_kg,
    t.produced>=p.ordered_kg*0.90 and c.program_id is null as ready,
    c.completed_at as completion_version,case when not c.legacy then c.completed_at end as completed_at,
    c.completed_by_name as completed_by,c.completion_reason,c.legacy as legacy_completion
  from public.job_programs p join public.specifications s on s.id=p.specification_id
  left join lateral (
    select coalesce(sum(e.quantity_kg),0) produced,count(*) entry_count
    from public.production_entries e where e.program_id=p.id
  ) t on true
  left join public.ukm_program_completions c on c.program_id=p.id and c.reopened_at is null;

create or replace view public.ukm_jobs with (security_invoker=true) as
  select j.id,j.job_number,j.job_number_key,j.job_date,j.party_id,j.yarn,
    j.created_at,j.updated_at,j.created_by,j.updated_by,p.name as party,
    coalesce(t.ordered,0) as ordered_kg,coalesce(t.produced,0) as produced_kg,
    coalesce(t.done,false) as completed,j.archived_at,
    coalesce(t.pending,0) as pending_kg,coalesce(t.loss,0) as loss_kg,coalesce(t.excess,0) as excess_kg,
    coalesce(t.ready,false) and not coalesce(t.done,false) as ready
  from public.jobs j join public.parties p on p.id=j.party_id
  left join lateral (
    select sum(ordered_kg) ordered,sum(produced_kg) produced,bool_and(completed) done,
      sum(balance_kg) pending,sum(loss_kg) loss,sum(excess_kg) excess,bool_and(ready or completed) ready
    from public.ukm_program_totals where job_id=j.id
  ) t on true;

create view public.ukm_production_choices with (security_invoker=true) as
  select j.id,j.job_number,j.job_date,jsonb_build_object('name',a.name) as party,p.programs
  from public.jobs j join public.parties a on a.id=j.party_id
  join lateral (
    select jsonb_agg(jsonb_build_object('dia',d.dia)) as programs from (
      select distinct pr.dia from public.job_programs pr where pr.job_id=j.id
      and not exists(select from public.ukm_program_completions c
        where c.program_id=pr.id and c.reopened_at is null)
    ) d
  ) p on p.programs is not null
  where j.archived_at is null;
revoke all on public.ukm_production_choices from public,anon,authenticated;
grant select on public.ukm_production_choices to authenticated;

create function public.ukm_complete_program(
  p_program uuid,p_ordered numeric,p_actual numeric,p_reason text
) returns void language plpgsql security definer set search_path='' as $$
declare job public.jobs; program public.job_programs; actual numeric;
  reason text := nullif(regexp_replace(p_reason,'^[[:space:]]+|[[:space:]]+$','','g'),''); actor_name text;
begin
  perform public.ukm_require_manager();
  -- All production writers and the job editor acquire the job lock first.
  select j.* into job from public.jobs j join public.job_programs p on p.job_id=j.id
  where p.id=p_program for update of j;
  if not found or job.archived_at is not null then raise exception 'This job is unavailable for completion.'; end if;
  select * into strict program from public.job_programs where id=p_program and job_id=job.id for update;
  if exists(select from public.ukm_program_completions where program_id=p_program and reopened_at is null) then
    raise exception 'This program is already completed.';
  end if;
  select coalesce(sum(quantity_kg),0) into actual from public.production_entries where program_id=p_program;
  if program.ordered_kg is distinct from p_ordered or actual is distinct from p_actual then
    raise exception 'The order or saved production changed. Reload before completing this program.';
  end if;
  if actual<program.ordered_kg*0.90 then raise exception 'Saved production must reach 90%% before completion.'; end if;
  if actual<>program.ordered_kg and reason is null then raise exception 'Enter a shortage or excess production reason.'; end if;
  if length(reason)>1000 then raise exception 'Use a completion reason of up to 1000 characters.'; end if;
  select full_name into actor_name from public.profiles where id=auth.uid();
  insert into public.ukm_program_completions(program_id,completed_by,completed_by_name,completion_reason,ordered_kg,actual_kg)
  values(p_program,auth.uid(),actor_name,reason,program.ordered_kg,actual);
end $$;

create function public.ukm_reopen_program(p_program uuid,p_version timestamptz,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare job public.jobs; reason text := regexp_replace(coalesce(p_reason,''),'^[[:space:]]+|[[:space:]]+$','','g');
begin
  perform public.ukm_require_admin();
  if length(reason) not between 1 and 1000 then raise exception 'Enter a correction reason of up to 1000 characters.'; end if;
  select j.* into job from public.jobs j join public.job_programs p on p.job_id=j.id
  where p.id=p_program for update of j;
  if not found or job.archived_at is not null then raise exception 'This job is unavailable for reopening.'; end if;
  update public.ukm_program_completions
    set reopened_at=greatest(clock_timestamp(),completed_at+interval '1 microsecond'),
      reopened_by=auth.uid(),reopen_reason=reason
    where program_id=p_program and completed_at=p_version and reopened_at is null;
  if not found then raise exception 'Completion changed in another session. Reload the job before reopening.'; end if;
end $$;

revoke all on function public.ukm_complete_program(uuid,numeric,numeric,text),
  public.ukm_reopen_program(uuid,timestamptz,text) from public,anon,authenticated;
grant execute on function public.ukm_complete_program(uuid,numeric,numeric,text),
  public.ukm_reopen_program(uuid,timestamptz,text) to authenticated;

create function public.ukm_guard_completed_production() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if exists(select from public.ukm_program_completions c where c.reopened_at is null and
    (c.program_id=case when tg_op<>'DELETE' then new.program_id end
      or c.program_id=case when tg_op<>'INSERT' then old.program_id end)) then
    raise exception 'This program is completed. Ask an Admin to reopen it before changing production.';
  end if;
  return coalesce(new,old);
end $$;
revoke all on function public.ukm_guard_completed_production() from public,anon,authenticated;
create trigger ukm_guard_completed_production before insert or update or delete on public.production_entries
  for each row execute function public.ukm_guard_completed_production();

create function public.ukm_guard_completed_order() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if (new.ordered_kg,new.job_id,new.dia,new.loop_length,new.specification_id) is distinct from
    (old.ordered_kg,old.job_id,old.dia,old.loop_length,old.specification_id)
    and exists(select from public.ukm_program_completions where program_id=old.id and reopened_at is null) then
    raise exception 'Ask an Admin to reopen this completed program before changing its order.';
  end if;
  return new;
end $$;
revoke all on function public.ukm_guard_completed_order() from public,anon,authenticated;
create trigger ukm_guard_completed_order before update on public.job_programs
  for each row execute function public.ukm_guard_completed_order();

-- Preserve validation and optimistic entry versions. The 110% tolerance is
-- a warning threshold, so recorded production can exceed it.
create or replace function public.ukm_save_production(p_job uuid,p_date date,p_shift public.ukm_shift,p_lines jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare line jsonb; program uuid; quantity numeric; current_entry public.production_entries%rowtype;
  expected timestamptz; archived timestamptz; seen uuid[] := '{}';
begin
  perform public.ukm_require_manager();
  if p_date is null or p_shift is null or jsonb_typeof(p_lines) is distinct from 'array' or jsonb_array_length(p_lines)=0 then
    raise exception 'Select a date and shift and enter at least one quantity.';
  end if;
  if p_date>(clock_timestamp() at time zone 'Asia/Kolkata')::date then raise exception 'Production dates cannot be in the future.'; end if;
  select archived_at into archived from public.jobs where id=p_job for update;
  if not found then raise exception 'The selected job no longer exists.'; end if;
  if archived is not null then raise exception 'This job is archived.'; end if;
  for line in select value from jsonb_array_elements(p_lines) loop
    program := (line->>'program_id')::uuid;
    quantity := (line->>'quantity_kg')::numeric;
    expected := (line->>'version')::timestamptz;
    if quantity is null or quantity<0 or quantity>=1000000000 or quantity<>round(quantity,3) then
      raise exception 'Enter a non-negative quantity below 1 billion kg with up to three decimal places.';
    end if;
    if program=any(seen) then raise exception 'A program occurs more than once.'; end if;
    seen := array_append(seen,program);
    perform 1 from public.job_programs where id=program and job_id=p_job for update;
    if not found then raise exception 'A program does not belong to this job.'; end if;
    if exists(select from public.ukm_program_completions where program_id=program and reopened_at is null) then
      raise exception 'This program is completed. Ask an Admin to reopen it before changing production.';
    end if;
    select * into current_entry from public.production_entries
      where program_id=program and production_date=p_date and shift=p_shift for update;
    if current_entry.updated_at is distinct from expected then
      raise exception 'Production changed in another session. Reload before saving.';
    end if;
    if current_entry.id is null then
      insert into public.production_entries(program_id,production_date,shift,quantity_kg)
      values(program,p_date,p_shift,quantity);
    else
      update public.production_entries set quantity_kg=quantity,updated_at=clock_timestamp(),updated_by=auth.uid()
      where id=current_entry.id and quantity_kg is distinct from quantity;
    end if;
  end loop;
end $$;

-- IST production windows close at the start of the following shift. A
-- report for a calendar date without a shift closes at the next midnight.
create function public.ukm_completion_cutoff(p_date date,p_shift public.ukm_shift)
returns timestamptz language sql immutable security invoker set search_path='' as $$
  select (case p_shift when 'morning' then p_date+time '20:30'
    when 'night' then (p_date+1)+time '08:30' else (p_date+1)::timestamp end) at time zone 'Asia/Kolkata';
$$;

create function public.ukm_program_completion_at(p_program uuid,p_cutoff timestamptz)
returns setof public.ukm_program_completions language sql stable security invoker set search_path='' as $$
  select c.* from public.ukm_program_completions c where c.program_id=p_program and
    case when p_cutoff is null then c.reopened_at is null else
      c.completed_at<p_cutoff and (c.reopened_at is null or c.reopened_at>=p_cutoff) end
  order by c.completed_at desc limit 1;
$$;
revoke all on function public.ukm_completion_cutoff(date,public.ukm_shift),
  public.ukm_program_completion_at(uuid,timestamptz) from public,anon,authenticated;
grant execute on function public.ukm_completion_cutoff(date,public.ukm_shift),
  public.ukm_program_completion_at(uuid,timestamptz) to authenticated;

create or replace function public.ukm_production_report(
  p_start date,p_end date,p_shift public.ukm_shift,p_party uuid,p_job uuid,p_dia text
) returns jsonb language sql stable security invoker set search_path='' as $$
  with period_jobs as (
    select distinct p.job_id
    from public.production_entries e join public.job_programs p on p.id=e.program_id
    where (p_start is null or e.production_date>=p_start)
      and (p_end is null or e.production_date<=p_end)
      and (p_shift is null or e.shift=p_shift)
      and (p_job is null or p.job_id=p_job)
      and (p_start is not null or p_end is not null)
  ), scoped_jobs as (
    select j.id,j.job_number,j.job_date,j.party_id,j.yarn,j.archived_at,a.name as party
    from public.jobs j join public.parties a on a.id=j.party_id
    where (p_party is null or j.party_id=p_party)
      and (p_job is null or j.id=p_job)
      and (p_start is null or p_end is null or p_start<=p_end)
      and ((p_start is null and p_end is null) or j.id in (select job_id from period_jobs))
  ), program_totals as (
    select p.id,p.job_id,p.position,p.dia,p.loop_length,p.ordered_kg as current_ordered_kg,
      coalesce(c.ordered_kg,p.ordered_kg) as ordered_kg,
      s.name as specification,t.as_of_kg as produced_kg,t.opening_kg,
      live.program_id is not null as completed_now,c.program_id is not null as completed,
      t.as_of_kg>=p.ordered_kg*0.90 and c.program_id is null as ready,
      case when c.program_id is not null then 0 else greatest(p.ordered_kg-t.as_of_kg,0) end as balance_kg,
      coalesce(c.loss_kg,0) as loss_kg,coalesce(c.excess_kg,greatest(t.as_of_kg-p.ordered_kg,0)) as excess_kg,
      c.completion_reason,c.completed_by_name as completed_by,
      case when not c.legacy then c.completed_at end as completed_at,c.legacy as legacy_completion
    from scoped_jobs j join public.job_programs p on p.job_id=j.id
    join public.specifications s on s.id=p.specification_id
    left join public.ukm_program_completions live on live.program_id=p.id and live.reopened_at is null
    left join lateral public.ukm_program_completion_at(p.id,public.ukm_completion_cutoff(p_end,p_shift)) c on true
    cross join lateral (
      select coalesce(sum(e.quantity_kg) filter (where p_end is null or e.production_date<p_end
          or (e.production_date=p_end and (p_shift is distinct from 'morning' or e.shift='morning'))),0) as as_of_kg,
        coalesce(sum(e.quantity_kg) filter (where e.production_date<p_start),0) as opening_kg
      from public.production_entries e where e.program_id=p.id
    ) t
  ), job_status as (
    select job_id,bool_and(completed_now) as completed,bool_and(completed) as completed_as_of,
      bool_and(ready or completed) and not bool_and(completed) as ready_as_of
    from program_totals group by job_id
  ), programs as (
    select * from program_totals where p_dia is null or dia=p_dia
  ), daily as (
    select p.id as program_id,e.production_date,
      coalesce(sum(e.quantity_kg) filter (where e.shift='morning'),0) as morning_kg,
      coalesce(sum(e.quantity_kg) filter (where e.shift='night'),0) as night_kg,
      bool_or(e.shift='morning') as has_morning,bool_or(e.shift='night') as has_night
    from programs p join public.production_entries e on e.program_id=p.id
    where (p_start is null or e.production_date>=p_start)
      and (p_end is null or e.production_date<=p_end)
    group by p.id,e.production_date
  ), period_rows as (
    select d.*,p.opening_kg+sum(d.morning_kg+d.night_kg) over (
      partition by d.program_id order by d.production_date rows unbounded preceding
    ) - case when p_shift='morning' then d.night_kg else 0 end as cumulative_kg
    from daily d join programs p on p.id=d.program_id
  ), report_days as (
    select d.*,case when c.program_id is not null then 0
      else greatest(p.current_ordered_kg-d.cumulative_kg,0) end as balance_kg
    from period_rows d join programs p on p.id=d.program_id
    left join lateral public.ukm_program_completion_at(d.program_id,
      public.ukm_completion_cutoff(d.production_date,p_shift)) c on true
    where p_shift is null or (p_shift='morning' and d.has_morning) or (p_shift='night' and d.has_night)
  )
  select jsonb_build_object(
    'jobs',coalesce((select jsonb_agg(to_jsonb(j) || to_jsonb(s) order by j.job_number,j.id)
      from scoped_jobs j join job_status s on s.job_id=j.id),'[]'),
    'programs',coalesce((select jsonb_agg(to_jsonb(p)-'opening_kg'-'current_ordered_kg'-'completed_now'
      order by job_id,position,id) from programs p),'[]'),
    'days',coalesce((select jsonb_agg(to_jsonb(d)-'has_morning'-'has_night' order by production_date,program_id)
      from report_days d),'[]')
  );
$$;

-- The production-history screen needs current write protection for each
-- entry, even when the entry itself belongs to a date before completion.
create function public.ukm_production_history(p_start date,p_end date,p_shift public.ukm_shift,p_job uuid,p_dia text)
returns jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('entries',coalesce(jsonb_agg(to_jsonb(e) || jsonb_build_object(
    'job_id',j.id,'job_number',j.job_number,'party',a.name,'dia',p.dia,'specification',s.name,
    'program_completed',c.program_id is not null,'job_archived',j.archived_at is not null)
    order by e.production_date,e.shift,j.job_number,p.position,e.id),'[]'))
  from public.production_entries e
  join public.job_programs p on p.id=e.program_id join public.jobs j on j.id=p.job_id
  join public.parties a on a.id=j.party_id join public.specifications s on s.id=p.specification_id
  left join public.ukm_program_completions c on c.program_id=p.id and c.reopened_at is null
  where (p_start is null or e.production_date>=p_start) and (p_end is null or e.production_date<=p_end)
    and (p_shift is null or e.shift=p_shift) and (p_job is null or p.job_id=p_job)
    and (p_dia is null or p.dia=p_dia);
$$;
revoke all on function public.ukm_production_history(date,date,public.ukm_shift,uuid,text)
  from public,anon,authenticated;
grant execute on function public.ukm_production_history(date,date,public.ukm_shift,uuid,text)
  to authenticated;

notify pgrst, 'reload schema';
commit;
