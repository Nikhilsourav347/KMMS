begin;

-- Scope picker options by one production date or by one party. Return every
-- program DIA for the eligible jobs, even when one program has no entries.
create function public.ukm_report_picker_options(p_date date,p_party uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  with eligible as (
    select j.id,j.job_number
    from public.jobs j
    where (p_party is null or j.party_id=p_party)
      and (p_date is null or exists (
        select 1 from public.production_entries e
        join public.job_programs p on p.id=e.program_id
        where e.production_date=p_date and p.job_id=j.id
      ))
  ), job_dias as (
    select distinct p.job_id,p.dia from public.job_programs p
    join eligible j on j.id=p.job_id
  )
  select jsonb_build_object(
    'jobs',coalesce((select jsonb_agg(to_jsonb(j) order by job_number,id) from eligible j),'[]'),
    'job_dias',coalesce((select jsonb_agg(to_jsonb(d)) from job_dias d),'[]')
  );
$$;

create function public.ukm_production_report(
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
    select p.id,p.job_id,p.position,p.dia,p.loop_length,p.ordered_kg,
      s.name as specification,t.lifetime_kg,t.as_of_kg,t.opening_kg
    from scoped_jobs j join public.job_programs p on p.job_id=j.id
    join public.specifications s on s.id=p.specification_id
    cross join lateral (
      select coalesce(sum(e.quantity_kg),0) as lifetime_kg,
        coalesce(sum(e.quantity_kg) filter (where p_end is null or e.production_date<p_end
          or (e.production_date=p_end and (p_shift is distinct from 'morning' or e.shift='morning'))),0) as as_of_kg,
        coalesce(sum(e.quantity_kg) filter (where e.production_date<p_start),0) as opening_kg
      from public.production_entries e where e.program_id=p.id
    ) t
  ), job_status as (
    select job_id,bool_and(lifetime_kg>=ordered_kg) as completed,
      bool_and(as_of_kg>=ordered_kg) as completed_as_of
    from program_totals group by job_id
  ), programs as (
    select id,job_id,position,dia,loop_length,ordered_kg,specification,opening_kg,
      as_of_kg as produced_kg,ordered_kg-as_of_kg as balance_kg
    from program_totals
    where p_dia is null or dia=p_dia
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
    select d.*, p.opening_kg+sum(d.morning_kg+d.night_kg) over (
      partition by d.program_id order by d.production_date rows unbounded preceding
    ) - case when p_shift='morning' then d.night_kg else 0 end as cumulative_kg
    from daily d join programs p on p.id=d.program_id
  )
  select jsonb_build_object(
    'jobs',coalesce((select jsonb_agg(to_jsonb(j) || to_jsonb(s) order by j.job_number,j.id)
      from scoped_jobs j join job_status s on s.job_id=j.id),'[]'),
    'programs',coalesce((select jsonb_agg(to_jsonb(p)-'opening_kg' order by job_id,position,id)
      from programs p),'[]'),
    'days',coalesce((select jsonb_agg(to_jsonb(d)-'has_morning'-'has_night' order by production_date,program_id)
      from period_rows d where p_shift is null or (p_shift='morning' and d.has_morning)
        or (p_shift='night' and d.has_night)),'[]')
  );
$$;

revoke all on function public.ukm_report_picker_options(date,uuid),
  public.ukm_production_report(date,date,public.ukm_shift,uuid,uuid,text)
  from public,anon,authenticated;
grant execute on function public.ukm_report_picker_options(date,uuid),
  public.ukm_production_report(date,date,public.ukm_shift,uuid,uuid,text)
  to authenticated;

notify pgrst, 'reload schema';
commit;
