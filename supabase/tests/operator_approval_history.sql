-- Isolated PostgreSQL regression. All fixtures and adjustments roll back.
begin;
insert into auth.users(id,email,raw_app_meta_data) values
 ('a0200000-0000-4000-8000-000000000001','approval-history-admin@example.invalid',
  '{"ukm_staff_provisioning":{"role":"admin","full_name":"Approval QA Admin"}}'),
 ('a0200000-0000-4000-8000-000000000002','approval-history-manager@example.invalid',
  '{"ukm_staff_provisioning":{"role":"manager","full_name":"Approval QA Manager"}}'),
 ('a0200000-0000-4000-8000-000000000003','9999902001@operators.kmms.invalid',
  '{"ukm_staff_provisioning":{"role":"operator","full_name":"Approval QA Operator","phone":"9999902001","password_change_required":false}}');
insert into public.machines(id,name,number,dia,type) values(32020,'Approval QA Machine','OP-QA-020','26','RIB');
insert into public.parties(id,name) values('b0200000-0000-4000-8000-000000000001','Approval QA Party');
insert into public.specifications(id,name) values('b0200000-0000-4000-8000-000000000002','Approval QA Design');
insert into public.jobs(id,job_number,job_date,party_id,yarn)
 values('b0200000-0000-4000-8000-000000000003','OP-QA-020','2000-01-01','b0200000-0000-4000-8000-000000000001','Cotton');
insert into public.job_programs(id,job_id,dia,loop_length,ordered_kg,specification_id,position) values
 ('b0200000-0000-4000-8000-000000000004','b0200000-0000-4000-8000-000000000003','26',2.8,200,'b0200000-0000-4000-8000-000000000002',1),
 ('b0200000-0000-4000-8000-000000000005','b0200000-0000-4000-8000-000000000003','26',2.8,1000,'b0200000-0000-4000-8000-000000000002',2);
insert into public.production_entries(program_id,production_date,shift,quantity_kg) values
 ('b0200000-0000-4000-8000-000000000004','2000-01-01','morning',100),
 ('b0200000-0000-4000-8000-000000000004','2000-01-02','morning',7),
 ('b0200000-0000-4000-8000-000000000004','2000-01-01','night',8),
 ('b0200000-0000-4000-8000-000000000005','2000-01-01','morning',9);

set local role authenticated;
select set_config('request.jwt.claim.sub','a0200000-0000-4000-8000-000000000002',true);
select set_config('approval.qa_assignment',public.ukm_schedule_operator_assignment('a0200000-0000-4000-8000-000000000003',
  32020::smallint,'b0200000-0000-4000-8000-000000000004','2000-01-01','morning',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '4 hours')::text,true);
select set_config('request.jwt.claim.sub','a0200000-0000-4000-8000-000000000003',true);
select public.ukm_save_roll(current_setting('approval.qa_assignment')::uuid,null,25.5,null);
select public.ukm_save_roll(current_setting('approval.qa_assignment')::uuid,null,26,null);
select set_config('approval.qa_submission',public.ukm_submit_rolls(current_setting('approval.qa_assignment')::uuid)::text,true);
select set_config('request.jwt.claim.sub','a0200000-0000-4000-8000-000000000002',true);
select public.ukm_review_rolls(current_setting('approval.qa_submission')::uuid,true,'');

do $$ declare submission public.ukm_roll_submissions; snapshot jsonb; version timestamptz; lines jsonb;
begin
  select * into strict submission from public.ukm_roll_submissions where id=current_setting('approval.qa_submission')::uuid;
  snapshot := public.ukm_operator_workspace(null,null)->'submissions'->0;
  if snapshot->>'approved_by_name'<>'Approval QA Manager' or snapshot->>'approved_at' is null
    or (snapshot->>'original_approved_kg')::numeric<>51.5 or (snapshot->>'total_rolls')::int<>2
    or snapshot->>'machine_type'<>'RIB' or jsonb_array_length(snapshot->'reviews')<>1 then
    raise exception 'Approval success/history metadata is incomplete.'; end if;
  perform set_config('approval.qa_original_version',submission.version::text,true);
  select jsonb_agg(jsonb_build_object('id',roll_id,'weight_kg',case when roll_number=1 then 20 else 24.75 end))
    into lines from public.ukm_submission_rolls where submission_id=submission.id;
  perform set_config('approval.qa_first_edit',lines::text,true);
  perform public.ukm_edit_roll_approval(submission.id,submission.version,lines,'Scale correction.');
  perform public.ukm_edit_roll_approval(submission.id,submission.version,lines,'Scale correction.');
  if not exists(select from public.production_entries where id=submission.production_entry_id and quantity_kg=144.75 and approved_operator_kg=44.75) then
    raise exception 'Editing approval did not apply only its -6.75 kg adjustment exactly once.'; end if;
  if not exists(select from public.ukm_roll_submissions where id=submission.id and original_approved_kg=51.5 and weight_kg=44.75)
    or not exists(select from public.ukm_operator_reviews where submission_id=submission.id and action='edited'
      and previous_kg=51.5 and corrected_kg=44.75 and message='Scale correction.'
      and jsonb_array_length(before_rolls)=2 and jsonb_array_length(after_rolls)=2 and actor_name='Approval QA Manager') then
    raise exception 'Approval edit failed to preserve original quantity or immutable audit snapshots.'; end if;
  begin
    perform public.ukm_cancel_roll_approval(submission.id,submission.version,'Stale cancellation.');
    raise exception 'A stale cancellation modified a corrected approval.';
  exception when raise_exception then if sqlerrm not like '%approval changed%' then raise; end if; end;
  select s.version into version from public.ukm_roll_submissions s where s.id=submission.id;
  begin
    perform public.ukm_edit_roll_approval(submission.id,version,lines,'');
    raise exception 'Approval correction without a reason was accepted.';
  exception when raise_exception then if sqlerrm not like '%correction reason%' then raise; end if; end;
  begin
    perform public.ukm_edit_roll_approval(submission.id,version,jsonb_build_array(lines->0),'Missing roll.');
    raise exception 'Missing approved roll was accepted.';
  exception when raise_exception then if sqlerrm not like '%every roll%' then raise; end if; end;
  begin
    perform public.ukm_edit_roll_approval(submission.id,version,jsonb_build_array(
      jsonb_build_object('id',lines->0->>'id','weight_kg',-1),lines->1),'Negative weight.');
    raise exception 'Negative approval roll was accepted.';
  exception when raise_exception then if sqlerrm not like '%positive weights%' then raise; end if; end;
  select jsonb_agg(jsonb_build_object('id',roll_id,'weight_kg',case when roll_number=1 then 40 else 60 end))
    into lines from public.ukm_submission_rolls where submission_id=submission.id;
  perform public.ukm_edit_roll_approval(submission.id,version,lines,'Corrected final weights.');
  perform public.ukm_edit_roll_approval(submission.id,submission.version,current_setting('approval.qa_first_edit')::jsonb,'Scale correction.');
  if not exists(select from public.production_entries where id=submission.production_entry_id and quantity_kg=200 and approved_operator_kg=100) then
    raise exception 'Positive edit or an older exact retry corrupted the latest official quantity.'; end if;
  perform public.ukm_complete_program('b0200000-0000-4000-8000-000000000004',200,215,'Recorded excess.');
  select s.version into version from public.ukm_roll_submissions s where s.id=submission.id;
  begin
    perform public.ukm_cancel_roll_approval(submission.id,version,'Completed cancellation.');
    raise exception 'Finalized approval was cancelled without reopening.';
  exception when raise_exception then if sqlerrm not like '%reopen this finalized%' then raise; end if; end;
  begin
    perform public.ukm_edit_roll_approval(submission.id,version,current_setting('approval.qa_first_edit')::jsonb,'Completed edit.');
    raise exception 'Finalized approval was edited without reopening.';
  exception when raise_exception then if sqlerrm not like '%reopen this finalized%' then raise; end if; end;
end $$;

select set_config('request.jwt.claim.sub','a0200000-0000-4000-8000-000000000001',true);
do $$ declare submission public.ukm_roll_submissions; completion timestamptz;
begin
  select * into strict submission from public.ukm_roll_submissions where id=current_setting('approval.qa_submission')::uuid;
  begin
    perform public.ukm_cancel_roll_approval(submission.id,submission.version,'Admin cancellation.');
    raise exception 'Admin can cancel approval.';
  exception when insufficient_privilege then null; end;
  begin
    perform public.ukm_edit_roll_approval(submission.id,submission.version,current_setting('approval.qa_first_edit')::jsonb,'Admin edit.');
    raise exception 'Admin can edit approval.';
  exception when insufficient_privilege then null; end;
  select completed_at into strict completion from public.ukm_program_completions
    where program_id='b0200000-0000-4000-8000-000000000004' and reopened_at is null;
  perform public.ukm_reopen_program('b0200000-0000-4000-8000-000000000004',completion,'Review corrected rolls.');
end $$;

select set_config('request.jwt.claim.sub','a0200000-0000-4000-8000-000000000003',true);
do $$ declare submission public.ukm_roll_submissions;
begin
  select * into strict submission from public.ukm_roll_submissions where id=current_setting('approval.qa_submission')::uuid;
  begin
    perform public.ukm_cancel_roll_approval(submission.id,submission.version,'Operator cancellation.');
    raise exception 'Operator can cancel approval.';
  exception when insufficient_privilege then null; end;
end $$;

select set_config('request.jwt.claim.sub','a0200000-0000-4000-8000-000000000002',true);
do $$ declare submission public.ukm_roll_submissions; snapshot jsonb;
begin
  select * into strict submission from public.ukm_roll_submissions where id=current_setting('approval.qa_submission')::uuid;
  perform public.ukm_cancel_roll_approval(submission.id,submission.version,'Rolls require a second weighing.');
  perform public.ukm_cancel_roll_approval(submission.id,submission.version,'Rolls require a second weighing.');
  if not exists(select from public.production_entries where id=submission.production_entry_id and quantity_kg=100 and approved_operator_kg=0) then
    raise exception 'Cancellation did not reverse the approval once and preserve 100 kg manual production.'; end if;
  if (select count(*) from public.ukm_operator_reviews where submission_id=submission.id)<>4
    or not exists(select from public.ukm_operator_reviews where submission_id=submission.id and action='cancelled' and previous_kg=100 and corrected_kg=0) then
    raise exception 'Cancellation lost original approval/edit history or repeated its audit adjustment.'; end if;
  snapshot := public.ukm_operator_workspace(null,null)->'submissions'->0;
  if snapshot->>'state'<>'cancelled' or (snapshot->>'effective_approved_kg')::numeric<>0
    or (snapshot->>'original_approved_kg')::numeric<>51.5 or jsonb_array_length(snapshot->'reviews')<>4 then
    raise exception 'All-dates history lost cancelled approval metadata.'; end if;
  begin
    perform public.ukm_delete_production(submission.production_entry_id,
      (select updated_at from public.production_entries where id=submission.production_entry_id));
    raise exception 'Manual production entry linked to cancelled history was deleted.';
  exception when raise_exception then if sqlerrm not like '%preserves approval history%' then raise; end if; end;
  if (select quantity_kg from public.production_entries where program_id='b0200000-0000-4000-8000-000000000004' and production_date='2000-01-02' and shift='morning')<>7
    or (select quantity_kg from public.production_entries where program_id='b0200000-0000-4000-8000-000000000004' and production_date='2000-01-01' and shift='night')<>8
    or (select quantity_kg from public.production_entries where program_id='b0200000-0000-4000-8000-000000000005')<>9 then
    raise exception 'Approval adjustment changed another date, shift or same-DIA individual program.'; end if;
end $$;

select set_config('request.jwt.claim.sub','a0200000-0000-4000-8000-000000000003',true);
do $$ declare roll public.ukm_operator_rolls; submission uuid; data jsonb;
begin
  data := public.ukm_operator_workspace('2000-01-01','morning');
  if not exists(select from jsonb_array_elements(data->'rolls') r where r->>'state'='correction' and (r->>'editable')::boolean) then
    raise exception 'Cancelled rolls were not returned for correction.'; end if;
  select * into strict roll from public.ukm_operator_rolls where assignment_id=current_setting('approval.qa_assignment')::uuid and roll_number=1;
  perform public.ukm_save_roll(roll.assignment_id,roll.id,39.125,roll.updated_at);
  submission := public.ukm_submit_rolls(roll.assignment_id);
  perform set_config('approval.qa_resubmission',submission::text,true);
  if (select weight_kg from public.ukm_roll_submissions where id=submission)<>99.125
    or (select weight_kg from public.ukm_submission_rolls where submission_id=current_setting('approval.qa_submission')::uuid and roll_number=1)<>40 then
    raise exception 'Correcting cancelled rolls changed frozen approval history.'; end if;
end $$;
select set_config('request.jwt.claim.sub','a0200000-0000-4000-8000-000000000002',true);
select public.ukm_review_rolls(current_setting('approval.qa_resubmission')::uuid,true,'');
do $$ declare snapshot jsonb; report jsonb;
begin
  if not exists(select from public.production_entries where program_id='b0200000-0000-4000-8000-000000000004'
    and production_date='2000-01-01' and shift='morning' and quantity_kg=199.125 and approved_operator_kg=99.125) then
    raise exception 'Resubmission double-counted the cancelled approval.'; end if;
  snapshot := public.ukm_operator_workspace(null,null);
  if jsonb_array_length(snapshot->'submissions')<>2 or snapshot->'submissions'->0->>'id'<>current_setting('approval.qa_resubmission') then
    raise exception 'Latest approvals are not first or cancelled history is missing.'; end if;
  if (snapshot->'assignments'->0->>'approved_kg')::numeric<>99.125 then
    raise exception 'Assignment totals count cancelled approval.'; end if;
  report := public.ukm_production_report('2000-01-01','2000-01-01','morning',null,
    'b0200000-0000-4000-8000-000000000003',null);
  if (select sum((entry->>'quantity_kg')::numeric) from jsonb_array_elements(report->'entries') entry)<>208.125 then
    raise exception 'Official reports do not reflect corrected, cancelled and resubmitted production.'; end if;
end $$;
rollback;
