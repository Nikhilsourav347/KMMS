begin;

-- Save and reload in one transaction. A client receives the authoritative
-- sheet only after the selected shift entry has been replaced successfully.
create function public.ukm_save_production_sheet(
  p_job uuid,p_date date,p_shift public.ukm_shift,p_lines jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $$
begin
  perform public.ukm_save_production(p_job,p_date,p_shift,p_lines);
  return public.ukm_production_sheet(p_job,p_date,p_shift);
end $$;

revoke all on function public.ukm_save_production_sheet(uuid,date,public.ukm_shift,jsonb)
  from public,anon,authenticated;
grant execute on function public.ukm_save_production_sheet(uuid,date,public.ukm_shift,jsonb)
  to authenticated;

-- Keep the daily payload for existing consumers and expose individual shift
-- records, including saved zero quantities, with their own historical cutoff.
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
  ), report_entries as (
    select d.program_id,d.production_date,v.shift,v.quantity_kg,v.cumulative_kg,
      case when c.program_id is not null then 0
        else p.current_ordered_kg-v.cumulative_kg end as balance_kg
    from period_rows d join programs p on p.id=d.program_id
    cross join lateral (values
      ('morning'::public.ukm_shift,d.morning_kg,d.has_morning,
        d.cumulative_kg-case when p_shift is distinct from 'morning' then d.night_kg else 0 end),
      ('night'::public.ukm_shift,d.night_kg,d.has_night,d.cumulative_kg)
    ) v(shift,quantity_kg,recorded,cumulative_kg)
    left join lateral public.ukm_program_completion_at(d.program_id,
      least(public.ukm_completion_cutoff(d.production_date,v.shift),
        public.ukm_completion_cutoff(p_end,p_shift))) c on true
    where v.recorded and (p_shift is null or v.shift=p_shift)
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
    'entries',coalesce((select jsonb_agg(to_jsonb(e) order by production_date,shift,program_id)
      from report_entries e),'[]'),
    'days',coalesce((select jsonb_agg(to_jsonb(d)-'has_morning'-'has_night' order by production_date,program_id)
      from report_days d),'[]')
  );
$$;

notify pgrst, 'reload schema';
commit;
