begin;

-- Production dates determine period inclusion, even when a job was entered
-- later. Keep both shifts in the daily rows for accurate shift balances.
create or replace function public.ukm_report_selection(
  p_start date, p_end date, p_jobs uuid[], p_dias text[]
) returns jsonb language sql stable security invoker set search_path='' as $$
  with matching_programs as (
    select p.*,j.job_number,j.job_date,j.party_id,j.yarn,a.name as party,s.name as specification
    from public.job_programs p join public.jobs j on j.id=p.job_id
    join public.parties a on a.id=j.party_id join public.specifications s on s.id=p.specification_id
    where (p_jobs is null or j.id=any(p_jobs)) and (p_dias is null or p.dia=any(p_dias))
  ), history_days as (
    select e.program_id,e.production_date,
      coalesce(sum(e.quantity_kg) filter (where e.shift='morning'),0) as morning_kg,
      coalesce(sum(e.quantity_kg) filter (where e.shift='night'),0) as night_kg,
      sum(e.quantity_kg) as daily_kg
    from public.production_entries e join matching_programs p on p.id=e.program_id
    where p_end is null or e.production_date<=p_end
    group by e.program_id,e.production_date
  ), history as (
    select d.*,sum(d.daily_kg) over (
      partition by d.program_id order by d.production_date rows unbounded preceding
    ) as cumulative_kg
    from history_days d
  ), period_days as (
    select * from history where p_start is null or production_date>=p_start
  ), period as (
    select program_id,sum(daily_kg) as period_kg from period_days group by program_id
  ), period_jobs as (
    select distinct p.job_id from period r join matching_programs p on p.id=r.program_id
  ), end_totals as (
    select distinct on (program_id) program_id,cumulative_kg
    from history order by program_id,production_date desc
  ), programs as (
    select p.*,coalesce(r.period_kg,0) as period_kg,coalesce(t.cumulative_kg,0) as produced_kg,
      p.ordered_kg-coalesce(t.cumulative_kg,0) as balance_kg,
      case when p_end is not null then p.ordered_kg-coalesce(t.cumulative_kg,0) end as balance_on_end_kg,
      coalesce(t.cumulative_kg,0)>=p.ordered_kg as completed,t.program_id is not null as has_history
    from matching_programs p
    left join period r on r.program_id=p.id
    left join end_totals t on t.program_id=p.id
    left join period_jobs j on j.job_id=p.job_id
    where (p_jobs is not null or (p_start is null and p_end is null) or j.job_id is not null)
      and (p_end is null or p.job_date<=p_end or t.program_id is not null or j.job_id is not null)
      and (p_start is null or p_end is null or p_start<=p_end)
  ), report_jobs as (
    select j.job_id,j.job_number,
      bool_and(coalesce(t.quantity,0)>=p.ordered_kg) as completed
    from (select distinct job_id,job_number from programs) j
    join public.job_programs p on p.job_id=j.job_id
    left join lateral (
      select sum(e.quantity_kg) as quantity from public.production_entries e
      where e.program_id=p.id and (p_end is null or e.production_date<=p_end)
    ) t on true
    group by j.job_id,j.job_number
  ), details as (
    select d.*,p.job_id,p.job_number,p.party_id,p.party,p.dia,p.position as program_position,
      p.loop_length,p.specification,p.ordered_kg,p.ordered_kg-d.cumulative_kg as balance_kg
    from period_days d join programs p on p.id=d.program_id
  ), entries as (
    select e.*,p.dia,p.position as program_position,p.job_id,p.job_number,
      p.party_id,p.party,p.yarn,p.loop_length,p.specification,p.remarks
    from public.production_entries e join programs p on p.id=e.program_id
    where (p_start is null or e.production_date>=p_start)
      and (p_end is null or e.production_date<=p_end)
  )
  select jsonb_build_object(
    'jobs',coalesce((select jsonb_agg(to_jsonb(j) order by job_number,job_id) from report_jobs j),'[]'),
    'programs',coalesce((select jsonb_agg(to_jsonb(p) order by party,job_number,position,id) from programs p),'[]'),
    'entries',coalesce((select jsonb_agg(to_jsonb(e) order by production_date,shift,party,job_number,program_position,id) from entries e),'[]'),
    'days',coalesce((select jsonb_agg(to_jsonb(d) order by production_date,party,job_number,program_position,program_id) from details d),'[]'));
$$;

-- For each picker, apply the other filters and leave its own options open.
create function public.ukm_report_options(
  p_start date,p_end date,p_jobs uuid[],p_dias text[],p_shift public.ukm_shift,p_dates boolean
) returns jsonb language sql stable security invoker set search_path='' as $$
  with production as (
    select p.job_id,p.dia,e.production_date
    from public.production_entries e join public.job_programs p on p.id=e.program_id
    where (p_shift is null or e.shift=p_shift)
      and (p_dates or ((p_start is null or e.production_date>=p_start)
        and (p_end is null or e.production_date<=p_end)))
  ), available as (
    select job_id,dia from public.job_programs
    where p_start is null and p_end is null and not p_dates
    union
    select job_id,dia from production
    where (p_start is null or production_date>=p_start)
      and (p_end is null or production_date<=p_end)
  ), jobs as (
    select j.id,j.job_number from public.jobs j
    where exists (
      select from available a where a.job_id=j.id and (p_dias is null or a.dia=any(p_dias))
    )
  ), dias as (
    select distinct dia::text from available where p_jobs is null or job_id=any(p_jobs)
    union
    select m.dia::text from public.machines m
    where p_start is null and p_end is null and p_jobs is null
      and m.removed_at is null and m.dia is not null
  ), dates as (
    select distinct production_date from production
    where p_dates and (p_jobs is null or job_id=any(p_jobs)) and (p_dias is null or dia=any(p_dias))
  )
  select jsonb_build_object(
    'jobs',coalesce((select jsonb_agg(to_jsonb(j) order by job_number,id) from jobs j),'[]'),
    'dias',coalesce((select jsonb_agg(dia) from dias),'[]'),
    'dates',coalesce((select jsonb_agg(production_date order by production_date desc) from dates),'[]'));
$$;

revoke all on function public.ukm_report_options(date,date,uuid[],text[],public.ukm_shift,boolean)
  from public,anon,authenticated;
grant execute on function public.ukm_report_options(date,date,uuid[],text[],public.ukm_shift,boolean)
  to authenticated;

notify pgrst, 'reload schema';
commit;
