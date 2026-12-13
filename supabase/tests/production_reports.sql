-- Run in a disposable database against all migrations. Fixtures are rolled back.
begin;

insert into auth.users(id,email,raw_app_meta_data) values
  ('a0150000-0000-4000-8000-000000000001','report-015-admin@example.invalid',
   '{"ukm_staff_provisioning":{"role":"admin","full_name":"Report Admin"}}'),
  ('a0150000-0000-4000-8000-000000000002','report-015-manager@example.invalid',
   '{"ukm_staff_provisioning":{"role":"manager","full_name":"Report Manager"}}');
insert into public.machines(id,name,number,dia,type) values
  (31501,'Report A','UKM-015-A','28A RIB','Single Rib'),
  (31502,'Report B','UKM-015-B','32A','Single Jersey');

set local role authenticated;
select set_config('request.jwt.claim.sub','a0150000-0000-4000-8000-000000000002',true);

do $$
declare
  d date := (now() at time zone 'Asia/Kolkata')::date-5;
  a uuid;
  b uuid;
  c uuid;
  party uuid;
  p1 uuid;
  p2 uuid;
  p3 uuid;
  entry uuid;
  version timestamptz;
  result jsonb;
  expected jsonb;
  shape jsonb := '{"dia":"28A RIB","loop_length":2.5,"ordered_kg":100,"specification":"015 Jersey"}';
begin
  a := public.ukm_save_job(null,null,d+1,'UKM-015-A','015 Party A','Cotton',
    jsonb_build_array(shape,shape || '{"ordered_kg":10,"specification":"015 Loop"}'));
  b := public.ukm_save_job(null,null,d-2,'UKM-015-B','015 Party A','Polyester',
    jsonb_build_array(shape || '{"dia":"32A"}'));
  c := public.ukm_save_job(null,null,d-2,'UKM-015-C','015 Party B','Cotton',jsonb_build_array(shape));
  select party_id into strict party from public.jobs where id=a;
  select id into strict p1 from public.job_programs where job_id=a and position=1;
  select id into strict p2 from public.job_programs where job_id=a and position=2;
  select id into strict p3 from public.job_programs where job_id=b;

  result := public.ukm_save_production_sheet(a,d-1,'morning',jsonb_build_array(
    jsonb_build_object('program_id',p1,'quantity_kg',20.125)));
  if (result#>>'{programs,0,produced_kg}')::numeric is distinct from 20.125
    or (result#>>'{programs,0,shift_kg}')::numeric is distinct from 20.125 then
    raise exception 'The save transaction did not return the new production sheet.';
  end if;
  perform public.ukm_save_production(a,d,'morning',jsonb_build_array(
    jsonb_build_object('program_id',p1,'quantity_kg',55.125)));
  perform public.ukm_save_production(a,d,'night',jsonb_build_array(
    jsonb_build_object('program_id',p1,'quantity_kg',24.75),
    jsonb_build_object('program_id',p2,'quantity_kg',5)));
  perform public.ukm_save_production(a,d+2,'night',jsonb_build_array(
    jsonb_build_object('program_id',p2,'quantity_kg',5)));
  perform public.ukm_save_production(b,d+2,'morning',jsonb_build_array(
    jsonb_build_object('program_id',p3,'quantity_kg',7)));

  result := public.ukm_report_picker_options(d,party);
  if jsonb_array_length(result->'jobs')<>1 or result#>>'{jobs,0,id}'<>a::text
    or result->'job_dias'<>jsonb_build_array(jsonb_build_object('job_id',a,'dia','28A RIB')) then
    raise exception 'Date picker lost the completed job or duplicated a shared DIA.';
  end if;
  result := public.ukm_report_picker_options(null,party);
  if jsonb_array_length(result->'jobs')<>2
    or not (result->'jobs' @> jsonb_build_array(jsonb_build_object('id',b)))
    or result->'jobs' @> jsonb_build_array(jsonb_build_object('id',c)) then
    raise exception 'Party picker included an unrelated job or omitted an ongoing job.';
  end if;

  result := public.ukm_report_picker_options(null,null);
  if not (result->'jobs' @> jsonb_build_array(jsonb_build_object('id',a),
      jsonb_build_object('id',b),jsonb_build_object('id',c))) then
    raise exception 'All Parties omitted eligible completed or ongoing jobs.';
  end if;
  result := public.ukm_report_picker_options(d,null);
  if not (result->'jobs' @> jsonb_build_array(jsonb_build_object('id',a)))
    or result->'jobs' @> jsonb_build_array(jsonb_build_object('id',b)) then
    raise exception 'All Parties failed to apply the selected production date.';
  end if;

  result := public.ukm_production_report(d,d,null,party,a,'28A RIB');
  if jsonb_array_length(result->'programs')<>2 or jsonb_array_length(result->'days')<>2
    or (select sum((r->>'morning_kg')::numeric+(r->>'night_kg')::numeric)
        from jsonb_array_elements(result->'days') r) is distinct from 84.875
    or (select (r->>'cumulative_kg')::numeric from jsonb_array_elements(result->'days') r
        where r->>'program_id'=p1::text) is distinct from 100
    or exists (select 1 from jsonb_array_elements(result->'days') r
        where (r->>'production_date')::date is distinct from d)
    or (select (r->>'balance_kg')::numeric from jsonb_array_elements(result->'programs') r
        where r->>'id'=p2::text) is distinct from 5
    or (result#>>'{jobs,0,completed}')::boolean is distinct from false
    or (result#>>'{jobs,0,completed_as_of}')::boolean is distinct from false then
    raise exception 'Job report merged shared-DIA programs or confused period and current totals.';
  end if;
  if jsonb_array_length(result->'entries')<>3
    or (select (r->>'cumulative_kg')::numeric from jsonb_array_elements(result->'entries') r
        where r->>'program_id'=p1::text and r->>'shift'='morning') is distinct from 75.25
    or (select (r->>'balance_kg')::numeric from jsonb_array_elements(result->'entries') r
        where r->>'program_id'=p1::text and r->>'shift'='morning') is distinct from 24.75
    or (select sum((r->>'quantity_kg')::numeric) from jsonb_array_elements(result->'entries') r)
        is distinct from 84.875 then
    raise exception 'Individual shift records lost historical production, quantity or balance.';
  end if;

  result := public.ukm_production_report(d,d,'morning',null,null,null);
  if jsonb_array_length(result->'days')<>1
    or (result#>>'{days,0,cumulative_kg}')::numeric is distinct from 75.25
    or (select (r->>'balance_kg')::numeric from jsonb_array_elements(result->'programs') r
        where r->>'id'=p1::text) is distinct from 24.75
    or (select (r->>'balance_kg')::numeric from jsonb_array_elements(result->'programs') r
        where r->>'id'=p2::text) is distinct from 10 then
    raise exception 'Day report included Night output in the position at cutoff.';
  end if;

  result := public.ukm_production_report(d,d+2,'night',null,null,null);
  if jsonb_array_length(result->'days')<>3 or jsonb_array_length(result->'jobs')<>1
    or (select sum((r->>'night_kg')::numeric) from jsonb_array_elements(result->'days') r)
      is distinct from 34.75
    or (select (r->>'cumulative_kg')::numeric from jsonb_array_elements(result->'days') r
        where r->>'program_id'=p1::text) is distinct from 100 then
    raise exception 'Night range lost a prior shift or included a Day-only job.';
  end if;

  select id,updated_at into strict entry,version from public.production_entries
    where program_id=p2 and production_date=d+2 and shift='night';
  result := public.ukm_save_production_sheet(a,d+2,'night',jsonb_build_array(
    jsonb_build_object('program_id',p2,'version',version,'quantity_kg',4)));
  if (select (r->>'produced_kg')::numeric from jsonb_array_elements(result->'programs') r
      where r->>'id'=p2::text) is distinct from 9 then
    raise exception 'Editing a shift returned an additive total.';
  end if;
  result := public.ukm_production_report(null,null,null,party,null,null);
  if (result#>>'{jobs,0,completed}')::boolean is distinct from false then
    raise exception 'Editing production automatically completed the job.';
  end if;
  select updated_at into strict version from public.production_entries where id=entry;
  perform public.ukm_delete_production(entry,version);
  expected := public.ukm_production_report(null,null,null,party,null,null);
  if jsonb_array_length(expected->'jobs')<>2
    or (select sum((r->>'morning_kg')::numeric+(r->>'night_kg')::numeric)
        from jsonb_array_elements(expected->'days') r) is distinct from 112
    or (select (r->>'balance_kg')::numeric from jsonb_array_elements(expected->'programs') r
        where r->>'id'=p2::text) is distinct from 5 then
    raise exception 'Party report omitted earlier history or used stale totals after a deletion.';
  end if;

  perform set_config('request.jwt.claim.sub','a0150000-0000-4000-8000-000000000001',true);
  result := public.ukm_production_report(null,null,null,party,null,null);
  if result is distinct from expected then
    raise exception 'Admin and Manager received different production snapshots.';
  end if;
  if has_function_privilege('anon','public.ukm_report_picker_options(date,uuid)','EXECUTE')
    or has_function_privilege('anon',
      'public.ukm_production_report(date,date,public.ukm_shift,uuid,uuid,text)','EXECUTE') then
    raise exception 'Anonymous callers can execute a staff report.';
  end if;
end $$;

rollback;
