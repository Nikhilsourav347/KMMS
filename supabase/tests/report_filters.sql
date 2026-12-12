-- Run only in a disposable database. Fixtures are rolled back.
begin;
insert into auth.users(id,email,raw_app_meta_data) values
  ('a0140000-0000-4000-8000-000000000001','report-014-admin@example.invalid',
   '{"ukm_staff_provisioning":{"role":"admin","full_name":"Report Admin"}}'),
  ('a0140000-0000-4000-8000-000000000002','report-014-manager@example.invalid',
   '{"ukm_staff_provisioning":{"role":"manager","full_name":"Report Manager"}}');
insert into public.machines(id,name,number,dia) values
  (31401,'Report A','UKM-014-A','28A'),
  (31402,'Report B','UKM-014-B','32B'),
  (31403,'Report C','UKM-014-C','9');

set local role authenticated;
select set_config('request.jwt.claim.sub','a0140000-0000-4000-8000-000000000002',true);
do $$
declare
  day date := (now() at time zone 'Asia/Kolkata')::date-5;
  completed_job uuid;
  second_job uuid;
  first_program uuid;
  second_program uuid;
  other_program uuid;
  version timestamptz;
  entry_id uuid;
  report jsonb;
  filters jsonb;
  shape jsonb := '{"loop_length":"2.5","ordered_kg":"100","specification":"014 Jersey"}';
begin
  completed_job := public.ukm_save_job(null,null,day+2,'UKM-014-A','Report party','Cotton',
    jsonb_build_array(shape || '{"dia":"28A"}',shape || '{"dia":"32B","ordered_kg":"5"}'));
  second_job := public.ukm_save_job(null,null,day,'UKM-014-B','Report party','Cotton',
    jsonb_build_array(shape || '{"dia":"9"}'));
  select id into strict first_program from public.job_programs where job_id=completed_job and dia='28A';
  select id into strict second_program from public.job_programs where job_id=completed_job and dia='32B';
  select id into strict other_program from public.job_programs where job_id=second_job;

  perform public.ukm_save_production(completed_job,day-1,'morning',
    jsonb_build_array(jsonb_build_object('program_id',first_program,'quantity_kg',20)));
  perform public.ukm_save_production(completed_job,day,'morning',
    jsonb_build_array(jsonb_build_object('program_id',first_program,'quantity_kg',55)));
  perform public.ukm_save_production(completed_job,day,'night',
    jsonb_build_array(jsonb_build_object('program_id',first_program,'quantity_kg',25)));
  perform public.ukm_save_production(completed_job,day+1,'night',
    jsonb_build_array(jsonb_build_object('program_id',second_program,'quantity_kg',5)));
  perform public.ukm_save_production(second_job,day,'morning',
    jsonb_build_array(jsonb_build_object('program_id',other_program,'quantity_kg',7)));

  if (select completed or not ready from public.ukm_jobs where id=completed_job) then
    raise exception 'Initial production did not make the job ready for manual completion.';
  end if;
  select id,updated_at into strict entry_id,version from public.production_entries
    where program_id=second_program and production_date=day+1;
  perform public.ukm_save_production(completed_job,day+1,'night',
    jsonb_build_array(jsonb_build_object('program_id',second_program,'version',version,'quantity_kg',4)));
  if (select completed from public.ukm_jobs where id=completed_job) then
    raise exception 'Editing production automatically completed the job.';
  end if;
  select updated_at into strict version from public.production_entries where id=entry_id;
  perform public.ukm_delete_production(entry_id,version);
  if (select produced_kg from public.ukm_program_totals where id=second_program) <> 0 then
    raise exception 'Deleting production did not update the program total.';
  end if;
  perform public.ukm_save_production(completed_job,day+1,'night',
    jsonb_build_array(jsonb_build_object('program_id',second_program,'quantity_kg',5)));
  perform public.ukm_complete_program(first_program,100,100,null);
  perform public.ukm_complete_program(second_program,5,5,null);

  report := public.ukm_report_selection(day,day,array[completed_job],array['28A']);
  if jsonb_array_length(report->'entries')<>2 or jsonb_array_length(report->'days')<>1
    or (report#>>'{days,0,daily_kg}')::numeric is distinct from 80
    or (report#>>'{days,0,cumulative_kg}')::numeric is distinct from 100
    or (report#>>'{programs,0,balance_kg}')::numeric is distinct from 0
    or (report#>>'{jobs,0,completed}')::boolean is distinct from false then
    raise exception 'Selected period, balance or whole-job completion is incorrect.';
  end if;

  report := public.ukm_report_selection(null,null,array[completed_job],null);
  if jsonb_array_length(report->'programs')<>2
    or (select sum((item->>'daily_kg')::numeric) from jsonb_array_elements(report->'days') item)
      is distinct from 105
    or (report#>>'{jobs,0,completed}')::boolean is distinct from true then
    raise exception 'All Dates failed to return the full completed job.';
  end if;

  filters := public.ukm_report_options(day,day,array[completed_job],array['28A'],'night',true);
  if jsonb_array_length(filters->'jobs')<>1 or filters#>>'{jobs,0,id}'<>completed_job::text
    or filters->'dias'<>'["28A"]'::jsonb or filters->'dates'<>jsonb_build_array(day) then
    raise exception 'Combined job, DIA, date and shift options are incorrect.';
  end if;
  filters := public.ukm_report_options(null,null,array[completed_job],null,'night',true);
  if filters->'dates'<>jsonb_build_array(day+1,day) then
    raise exception 'Job-first shift dates are incorrect.';
  end if;
  filters := public.ukm_report_options(day,day,null,null,null,false);
  if jsonb_array_length(filters->'jobs')<>2 then
    raise exception 'Date-first All Jobs omitted a relevant job.';
  end if;

  select updated_at into strict version from public.jobs where id=completed_job;
  if public.ukm_remove_job(completed_job,version)<>'archived' then
    raise exception 'The job with production was not archived.';
  end if;
  perform set_config('request.jwt.claim.sub','a0140000-0000-4000-8000-000000000001',true);
  report := public.ukm_report_selection(day,day,null,array['28A']);
  if (report#>>'{days,0,daily_kg}')::numeric is distinct from 80
    or jsonb_array_length(public.ukm_report_options(day,day,null,array['28A'],null,false)->'jobs')<>1 then
    raise exception 'Admin historical report or options lost the archived job.';
  end if;
end
$$;
rollback;
