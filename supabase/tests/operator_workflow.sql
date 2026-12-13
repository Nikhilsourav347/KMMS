-- Run after all migrations in an isolated disposable database; no fixtures survive.
begin;
insert into auth.users(id,email,raw_app_meta_data) values
 ('a0190000-0000-4000-8000-000000000001','operator-qa-admin@example.invalid',
  '{"ukm_staff_provisioning":{"role":"admin","full_name":"QA Admin"}}'),
 ('a0190000-0000-4000-8000-000000000002','operator-qa-manager@example.invalid',
  '{"ukm_staff_provisioning":{"role":"manager","full_name":"QA Manager"}}'),
 ('a0190000-0000-4000-8000-000000000003','9999901901@operators.kmms.invalid',
  '{"ukm_staff_provisioning":{"role":"operator","full_name":"QA Operator One","phone":"9999901901","password_change_required":false}}'),
 ('a0190000-0000-4000-8000-000000000004','9999901902@operators.kmms.invalid',
  '{"ukm_staff_provisioning":{"role":"operator","full_name":"QA Operator Two","phone":"9999901902","password_change_required":false}}');
insert into public.machines(id,name,number,dia) values(32019,'Operator QA Machine','OP-QA-019','26');
insert into public.parties(id,name) values('b0190000-0000-4000-8000-000000000001','Operator QA Party');
insert into public.specifications(id,name) values('b0190000-0000-4000-8000-000000000002','Operator QA Design');
insert into public.jobs(id,job_number,job_date,party_id,yarn)
 values('b0190000-0000-4000-8000-000000000003','OP-QA-019','2000-01-01','b0190000-0000-4000-8000-000000000001','Cotton');
insert into public.job_programs(id,job_id,dia,loop_length,ordered_kg,specification_id,position)
 values('b0190000-0000-4000-8000-000000000004','b0190000-0000-4000-8000-000000000003','26',2.8,70,
  'b0190000-0000-4000-8000-000000000002',1),
 ('b0190000-0000-4000-8000-000000000005','b0190000-0000-4000-8000-000000000003','26',2.8,100,
  'b0190000-0000-4000-8000-000000000002',2);
insert into public.production_entries(program_id,production_date,shift,quantity_kg)
 values('b0190000-0000-4000-8000-000000000004','2000-01-01','morning',10);

set local role authenticated;
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000002',true);
do $$ declare assignment uuid; snapshot jsonb;
begin
  perform public.ukm_save_operator('a0190000-0000-4000-8000-000000000003','QA Operator One Updated','9999901903','Updated details',true,null);
  snapshot := public.ukm_operator_workspace('2000-01-01','morning');
  if not exists(select from jsonb_array_elements(snapshot->'operators') o
    where o->>'phone'='9999901903' and o->>'login'='9999901901' and o->>'name'='QA Operator One Updated') then
    raise exception 'Operator profile update or stable login was not persisted.'; end if;
  assignment := public.ukm_schedule_operator_assignment('a0190000-0000-4000-8000-000000000003',32019::smallint,
    'b0190000-0000-4000-8000-000000000004','2000-01-01','morning',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '4 hours');
  perform set_config('operator.qa_assignment',assignment::text,true);
  begin
    perform public.ukm_schedule_operator_assignment('a0190000-0000-4000-8000-000000000004',32019::smallint,
      'b0190000-0000-4000-8000-000000000004','2000-01-01','morning',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '4 hours');
    raise exception 'Duplicate physical-machine assignment was accepted.';
  exception when raise_exception then
    if sqlerrm not like '%already assigned%' then raise; end if;
  end;
end $$;

select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000004',true);
do $$ begin
  if jsonb_array_length(public.ukm_operator_workspace(null,null)->'assignments')<>0
    or exists(select from public.jobs) or exists(select from public.machines) then
    raise exception 'Operator can read another operator assignment or company records.'; end if;
  begin
    perform public.ukm_save_roll(current_setting('operator.qa_assignment')::uuid,null,10,null);
    raise exception 'Operator can enter another operator rolls.';
  exception when insufficient_privilege then null; end;
  begin
    perform public.ukm_manage_booking(32019::smallint,null,null,current_date,current_date,'',false);
    raise exception 'Operator can modify the company calendar.';
  exception when raise_exception then
    if sqlerrm not like '%Staff access%' then raise; end if;
  end;
  if public.ukm_machine_day(current_date)<>'[]'::jsonb then raise exception 'Machine RPC exposes company status to Operator.'; end if;
end $$;

select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000003',true);
do $$ declare a uuid := current_setting('operator.qa_assignment')::uuid; first_roll uuid; second_roll uuid; submission uuid;
begin
  if jsonb_array_length(public.ukm_operator_workspace(null,null)->'assignments')<>1 then
    raise exception 'Assigned machine is missing from the operator workspace.'; end if;
  first_roll := public.ukm_save_roll(a,null,25.5,null);
  second_roll := public.ukm_save_roll(a,null,26,null);
  if (select array_agg(roll_number order by roll_number) from public.ukm_operator_rolls where assignment_id=a)<>array[1,2]
    or (select sum(weight_kg) from public.ukm_operator_rolls where assignment_id=a)<>51.5 then
    raise exception 'Sequential roll numbers or decimal weight totals are incorrect.'; end if;
  submission := public.ukm_submit_rolls(a);
  perform set_config('operator.qa_submission',submission::text,true);
  if public.ukm_submit_rolls(a) is not null then raise exception 'Duplicate submission was created.'; end if;
  begin
    perform public.ukm_save_roll(a,first_roll,30,(select updated_at from public.ukm_operator_rolls where id=first_roll));
    raise exception 'Submitted roll was editable.';
  exception when raise_exception then
    if sqlerrm not like '%protected%' then raise; end if;
  end;
  begin
    perform public.ukm_review_rolls(submission,true,'');
    raise exception 'Operator can approve production.';
  exception when insufficient_privilege then null; end;
  begin
    perform public.ukm_save_roll(a,null,-1,null);
    raise exception 'Negative weight was accepted.';
  exception when raise_exception then if sqlerrm not like '%positive roll weight%' then raise; end if; end;
end $$;

select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000002',true);
do $$ begin
  if (select quantity_kg from public.production_entries where program_id='b0190000-0000-4000-8000-000000000004')<>10 then
    raise exception 'Unapproved rolls changed official production.'; end if;
  perform public.ukm_review_rolls(current_setting('operator.qa_submission')::uuid,false,'Check the first roll weight.');
end $$;

select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000003',true);
do $$ declare a uuid := current_setting('operator.qa_assignment')::uuid; first_roll public.ukm_operator_rolls; submission uuid;
begin
  select * into strict first_roll from public.ukm_operator_rolls where assignment_id=a and roll_number=1;
  perform public.ukm_save_roll(a,first_roll.id,25.75,first_roll.updated_at);
  submission := public.ukm_submit_rolls(a);
  if (select weight_kg from public.ukm_roll_submissions where id=submission)<>51.75
    or (select weight_kg from public.ukm_submission_rolls where submission_id=current_setting('operator.qa_submission')::uuid
      and roll_number=1)<>25.5 then raise exception 'Correction lost original submitted weights.'; end if;
  perform set_config('operator.qa_corrected',submission::text,true);
end $$;

select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000002',true);
do $$ declare entry public.production_entries; sheet jsonb;
begin
  perform public.ukm_review_rolls(current_setting('operator.qa_corrected')::uuid,true,'');
  perform public.ukm_review_rolls(current_setting('operator.qa_corrected')::uuid,true,'');
  select * into strict entry from public.production_entries where program_id='b0190000-0000-4000-8000-000000000004';
  if entry.quantity_kg<>61.75 or entry.approved_operator_kg<>51.75 then raise exception 'Approval was duplicated or manual production was lost.'; end if;
  sheet := public.ukm_production_sheet('b0190000-0000-4000-8000-000000000003','2000-01-01','morning');
  if (sheet->'programs'->0->>'manual_kg')::numeric<>10 then raise exception 'Sheet does not expose the manual production component.'; end if;
  begin
    perform public.ukm_save_production('b0190000-0000-4000-8000-000000000003','2000-01-01','morning',
      jsonb_build_array(jsonb_build_object('program_id',entry.program_id,'quantity_kg',61.75,'version',entry.updated_at)));
    raise exception 'Stale clients can double-count approved rolls.';
  exception when raise_exception then if sqlerrm not like '%Reload the updated%' then raise; end if; end;
  perform public.ukm_save_production('b0190000-0000-4000-8000-000000000003','2000-01-01','morning',
    jsonb_build_array(jsonb_build_object('program_id',entry.program_id,'quantity_kg',10,'version',entry.updated_at,'manual_component',true)));
  if (select quantity_kg from public.production_entries where id=entry.id)<>61.75 then raise exception 'Manual save counted approved rolls twice.'; end if;
  begin
    perform public.ukm_delete_production(entry.id,entry.updated_at);
    raise exception 'Approved production could be deleted.';
  exception when raise_exception then if sqlerrm not like '%cannot be deleted%' then raise; end if; end;
  if exists(select from public.ukm_program_completions where program_id=entry.program_id and reopened_at is null) then
    raise exception 'Approval automatically completed the program.'; end if;
end $$;

select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000003',true);
select public.ukm_save_roll(current_setting('operator.qa_assignment')::uuid,null,2,null);
select set_config('operator.qa_second',public.ukm_submit_rolls(current_setting('operator.qa_assignment')::uuid)::text,true);
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000002',true);
select public.ukm_review_rolls(current_setting('operator.qa_second')::uuid,true,'');
do $$ begin
  if not exists(select from public.ukm_program_totals where id='b0190000-0000-4000-8000-000000000004'
    and ready and not completed and produced_kg=63.75 and balance_kg=6.25) then
    raise exception 'Approved rolls do not participate in the 90%% completion tolerance.'; end if;
  perform public.ukm_complete_program('b0190000-0000-4000-8000-000000000004',70,63.75,'Accepted final shortage.');
  begin
    perform public.ukm_schedule_operator_assignment('a0190000-0000-4000-8000-000000000004',32019::smallint,
      'b0190000-0000-4000-8000-000000000004','2000-01-02','night',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '4 hours');
    raise exception 'Completed program could be assigned.';
  exception when raise_exception then if sqlerrm not like '%Completed programs%' then raise; end if; end;
end $$;

select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000001',true);
do $$ begin
  if not exists(select from jsonb_array_elements(public.ukm_operator_workspace('2000-01-01','morning')->'assignments') a
    where (a->>'approved_kg')::numeric=53.75) then raise exception 'Admin cannot monitor approved assignment production.'; end if;
  begin
    perform public.ukm_review_rolls(current_setting('operator.qa_second')::uuid,true,'');
    raise exception 'Admin can approve operator production.';
  exception when insufficient_privilege then null; end;
  begin
    perform public.ukm_end_operator_assignment(current_setting('operator.qa_assignment')::uuid);
    raise exception 'Admin can modify operator assignments.';
  exception when insufficient_privilege then null; end;
end $$;
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000002',true);
select public.ukm_end_operator_assignment(current_setting('operator.qa_assignment')::uuid);
select set_config('operator.qa_night',public.ukm_schedule_operator_assignment('a0190000-0000-4000-8000-000000000003',32019::smallint,
 'b0190000-0000-4000-8000-000000000005','2000-01-01','night',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '4 hours')::text,true);
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000003',true);
select public.ukm_save_roll(current_setting('operator.qa_night')::uuid,null,1.125,null);
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000002',true);
do $$ declare old_assignment uuid := current_setting('operator.qa_night')::uuid; replacement uuid;
begin
  replacement := public.ukm_schedule_operator_assignment('a0190000-0000-4000-8000-000000000004',32019::smallint,
    'b0190000-0000-4000-8000-000000000005','2000-01-01','night',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '4 hours',old_assignment);
  if replacement=old_assignment or not exists(select from public.ukm_operator_assignments
      where id=old_assignment and ended_at is not null and operator_id='a0190000-0000-4000-8000-000000000003')
    or not exists(select from public.ukm_operator_rolls where assignment_id=old_assignment and weight_kg=1.125) then
    raise exception 'Correcting an assignment lost original ownership or pending production.'; end if;
  perform set_config('operator.qa_replacement',replacement::text,true);
  insert into storage.objects(bucket_id,name) values('operator-photos','a0190000-0000-4000-8000-000000000003/photo.jpg');
end $$;
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000004',true);
do $$ begin
  if exists(select from storage.objects where bucket_id='operator-photos') then
    raise exception 'Operator can access another operator profile photo.'; end if;
  perform public.ukm_save_roll(current_setting('operator.qa_replacement')::uuid,null,2.25,null);
  if (select min(roll_number) from public.ukm_operator_rolls where assignment_id=current_setting('operator.qa_replacement')::uuid)<>1 then
    raise exception 'Replacement assignment roll numbering did not restart at one.'; end if;
end $$;
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000001',true);
do $$ begin
  if not exists(select from storage.objects where bucket_id='operator-photos') then
    raise exception 'Admin cannot view operator profile photos.'; end if;
  begin
    insert into storage.objects(bucket_id,name) values('operator-photos','a0190000-0000-4000-8000-000000000003/admin-write.jpg');
    raise exception 'Admin can change operator profile photos.';
  exception when insufficient_privilege then null; end;
end $$;
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000002',true);
select public.ukm_save_operator('a0190000-0000-4000-8000-000000000003','QA Operator One Updated','9999901903','Disabled',false,null);
select set_config('request.jwt.claim.sub','a0190000-0000-4000-8000-000000000003',true);
do $$ begin
  if public.ukm_role_for_user() is not null then raise exception 'Deactivated operator retains backend access.'; end if;
end $$;
reset role;
do $$ begin
  if (select count(*) from public.ukm_operator_rolls where assignment_id=current_setting('operator.qa_assignment')::uuid)<>3
    then raise exception 'Deactivation lost historical rolls.'; end if;
end $$;
rollback;
