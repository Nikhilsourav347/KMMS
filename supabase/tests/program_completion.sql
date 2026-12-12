-- Run against a disposable database with all migrations applied.
begin;

insert into auth.users(id,email,raw_app_meta_data) values
  ('a0160000-0000-4000-8000-000000000001','completion-admin@example.invalid',
   '{"ukm_staff_provisioning":{"role":"admin","full_name":"Completion Admin"}}'),
  ('a0160000-0000-4000-8000-000000000002','completion-manager@example.invalid',
   '{"ukm_staff_provisioning":{"role":"manager","full_name":"Completion Manager"}}');
insert into public.machines(id,name,number,dia) values
  (31601,'Completion A','UKM-016-A','26'),(31602,'Completion B','UKM-016-B','32');

set local role authenticated;
select set_config('request.jwt.claim.sub','a0160000-0000-4000-8000-000000000002',true);

do $$
declare
  today date := (clock_timestamp() at time zone 'Asia/Kolkata')::date;
  manager_id text := 'a0160000-0000-4000-8000-000000000002';
  admin_id text := 'a0160000-0000-4000-8000-000000000001';
  job uuid; program uuid; short_program uuid; excess_program uuid; entry uuid; version timestamptz;
  actual numeric; snapshot record; payload jsonb;
  shape jsonb := '{"dia":"26","loop_length":2.6,"ordered_kg":1600,"specification":"Completion Jersey"}';
begin
  foreach actual in array array[1300,1439,1440,1500,1550,1600,1650,1760,1800] loop
    job := public.ukm_save_job(null,null,today,'UKM-016-'||actual,'016 Party','Cotton',jsonb_build_array(shape));
    select id into strict program from public.job_programs where job_id=job;
    perform public.ukm_save_production(job,today-1,'morning',jsonb_build_array(
      jsonb_build_object('program_id',program,'quantity_kg',actual)));
    if (select completed from public.ukm_jobs where id=job) then
      raise exception 'Saving % auto-completed the job.',actual;
    end if;
    if (select ready from public.ukm_program_totals where id=program) is distinct from (actual>=1440) then
      raise exception 'Eligibility did not match the 90%% threshold for %.',actual;
    end if;
    if actual=1800 and (public.ukm_production_report(today-1,today-1,'morning',null,job,null)
      #>>'{entries,0,balance_kg}')::numeric is distinct from -200 then
      raise exception 'The historical shift balance lost the recorded excess.';
    end if;
    if actual<1440 then
      begin
        perform public.ukm_complete_program(program,1600,actual,'Test loss');
        raise exception 'Completion below 90%% should fail.' using errcode='XX000';
      exception when raise_exception then
        if sqlerrm not like '%reach 90%' then raise; end if;
      end;
      continue;
    elsif actual<>1600 then
      begin
        perform public.ukm_complete_program(program,1600,actual,E'\t\n ');
        raise exception 'Whitespace reason should fail.' using errcode='XX000';
      exception when raise_exception then
        if sqlerrm not like '%production reason%' then raise; end if;
      end;
    end if;
    perform public.ukm_complete_program(program,1600,actual,case when actual=1600 then '' else 'Test variance' end);
    select * into strict snapshot from public.ukm_program_totals where id=program;
    if not snapshot.completed or snapshot.balance_kg<>0 or snapshot.produced_kg<>actual
      or snapshot.loss_kg<>greatest(1600-actual,0) or snapshot.excess_kg<>greatest(actual-1600,0)
      or snapshot.completed_by<>'Completion Manager' or snapshot.completed_at is null
      or not (select completed from public.ukm_jobs where id=job) then
      raise exception 'Final balance, status, actuals or variance incorrect for %.',actual;
    end if;
    if exists(select from public.ukm_production_choices where id=job) then
      raise exception 'A finalized program is still selectable.';
    end if;
  end loop;

  job := public.ukm_save_job(null,null,today,'UKM-016-MULTIPLE','016 Party','Cotton',
    jsonb_build_array(shape || '{"ordered_kg":1600.001}',shape || '{"dia":"32","ordered_kg":600}'));
  select id into strict short_program from public.job_programs where job_id=job and position=1;
  select id into strict excess_program from public.job_programs where job_id=job and position=2;
  perform public.ukm_save_production(job,today-1,'morning',jsonb_build_array(
    jsonb_build_object('program_id',short_program,'quantity_kg',1440),
    jsonb_build_object('program_id',excess_program,'quantity_kg',650.125)));
  perform public.ukm_complete_program(excess_program,600,650.125,'Recorded excess');
  if (select completed or ready from public.ukm_jobs where id=job) then
    raise exception 'Excess from one program offset a different program shortage.';
  end if;
  select id,updated_at into strict entry,version from public.production_entries where program_id=short_program;
  perform public.ukm_save_production(job,today-1,'morning',jsonb_build_array(
    jsonb_build_object('program_id',short_program,'quantity_kg',1440.001,'version',version)));
  if not (select ready from public.ukm_program_totals where id=short_program) then
    raise exception 'Exact decimal tolerance was rounded incorrectly.';
  end if;
  begin
    perform public.ukm_complete_program(short_program,1600.001,1440,'Stale confirmation');
    raise exception 'Stale completion should fail.' using errcode='XX000';
  exception when raise_exception then
    if sqlerrm not like '%saved production changed%' then raise; end if;
  end;
  perform public.ukm_complete_program(short_program,1600.001,1440.001,'Recorded shortage');
  select * into strict snapshot from public.ukm_jobs where id=job;
  if not snapshot.completed or snapshot.loss_kg<>160 or snapshot.excess_kg<>50.125 or snapshot.pending_kg<>0 then
    raise exception 'Whole-job loss, excess or status did not sum independent programs.';
  end if;
  begin
    perform public.ukm_complete_program(short_program,1600.001,1440.001,'Duplicate');
    raise exception 'Duplicate completion should fail.' using errcode='XX000';
  exception when raise_exception then
    if sqlerrm not like '%already completed%' then raise; end if;
  end;
  select updated_at into strict version from public.production_entries where id=entry;
  begin
    perform public.ukm_delete_production(entry,version);
    raise exception 'Deleting finalized production should fail.' using errcode='XX000';
  exception when raise_exception then
    if sqlerrm not like '%Admin to reopen%' then raise; end if;
  end;
  begin
    perform public.ukm_save_production(job,today,'night',jsonb_build_array(
      jsonb_build_object('program_id',short_program,'quantity_kg',10)));
    raise exception 'Adding finalized production should fail.' using errcode='XX000';
  exception when raise_exception then
    if sqlerrm not like '%Admin to reopen%' then raise; end if;
  end;
  payload := public.ukm_production_report(today-1,today-1,'morning',null,job,null);
  if (payload#>>'{jobs,0,completed_as_of}')::boolean is distinct from false
    or (payload#>>'{programs,0,balance_kg}')::numeric is distinct from 160
    or payload#>>'{programs,0,completion_reason}' is not null then
    raise exception 'A historic shift showed a completion that had not yet occurred.';
  end if;
  payload := public.ukm_production_report(null,null,null,null,job,null);
  if (payload#>>'{jobs,0,completed_as_of}')::boolean is distinct from true
    or payload#>>'{programs,0,completion_reason}' is distinct from 'Recorded shortage' then
    raise exception 'Current report omitted confirmed completion.';
  end if;
  select completion_version into strict version from public.ukm_program_totals where id=short_program;
  begin
    perform public.ukm_reopen_program(short_program,version,'Manager attempt');
    raise exception 'Managers cannot reopen programs.' using errcode='XX000';
  exception when insufficient_privilege then
    if sqlerrm not like '%Admin%' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',admin_id,true);
  begin
    perform public.ukm_reopen_program(short_program,version,' ');
    raise exception 'Reopening without a reason should fail.' using errcode='XX000';
  exception when raise_exception then
    if sqlerrm not like '%correction reason%' then raise; end if;
  end;
  perform public.ukm_reopen_program(short_program,version,'Correct the shift entry');
  if (select completed from public.ukm_jobs where id=job)
    or (select pending_kg from public.ukm_jobs where id=job)<>160
    or not exists(select from public.ukm_program_completions where program_id=short_program
      and reopened_at is not null and completion_reason='Recorded shortage' and reopen_reason='Correct the shift entry') then
    raise exception 'Reopening did not restore the pending quantity or preserve completion history.';
  end if;
  if not exists(select from public.ukm_production_choices where id=job and programs='[{"dia":"26"}]') then
    raise exception 'Only the reopened DIA should be available for production.';
  end if;
  perform set_config('request.jwt.claim.sub',manager_id,true);
  select updated_at into strict version from public.production_entries where id=entry;
  perform public.ukm_save_production(job,today-1,'morning',jsonb_build_array(
    jsonb_build_object('program_id',short_program,'quantity_kg',1450.125,'version',version)));
  perform public.ukm_complete_program(short_program,1600.001,1450.125,'Accepted corrected shortage');
  if (select count(*) from public.ukm_program_completions where program_id=short_program)<>2 then
    raise exception 'Recompletion replaced the previous historical record.';
  end if;
  if has_table_privilege('authenticated','public.ukm_program_completions','UPDATE')
    or has_function_privilege('anon','public.ukm_complete_program(uuid,numeric,numeric,text)','EXECUTE') then
    raise exception 'Completion privileges were granted too broadly.';
  end if;
end $$;

rollback;
