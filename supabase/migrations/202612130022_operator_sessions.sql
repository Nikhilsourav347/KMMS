begin;

alter table public.ukm_operator_assignments
  add column scheduled_start timestamptz,
  add column scheduled_end timestamptz,
  add column status text not null default 'legacy' check(status in ('legacy','scheduled','active','ended')),
  add column ended_by uuid references auth.users on delete set null,
  add column end_method text check(end_method in ('manual','expired','reassigned','legacy')),
  add column details jsonb,
  add constraint ukm_assignment_window check ((scheduled_start is null and scheduled_end is null)
    or (scheduled_start is not null and scheduled_end is not null and isfinite(scheduled_start)
      and isfinite(scheduled_end) and scheduled_end>scheduled_start));
update public.ukm_operator_assignments set status='ended' where ended_at is not null;
drop index public.ukm_one_active_machine_assignment;
alter table public.ukm_operator_assignments add constraint ukm_machine_session_overlap
  exclude using gist(machine_id with =,tstzrange(scheduled_start,scheduled_end,'[)') with &&)
  where(ended_at is null and scheduled_start is not null);
create index ukm_due_operator_sessions on public.ukm_operator_assignments(scheduled_end) where ended_at is null;

-- Unknown historical creation times remain NULL. Only future INSERTs receive server time.
alter table public.ukm_operator_rolls add column created_at timestamptz;
alter table public.ukm_operator_rolls alter column created_at set default clock_timestamp();
alter table public.ukm_submission_rolls add column created_at timestamptz;

create function public.ukm_submit_assignment_pending(p_assignment uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare eligible uuid[]; total numeric; submission uuid;
begin
  perform 1 from public.ukm_operator_assignments where id=p_assignment for update;
  if not found then raise exception 'This assignment is unavailable.'; end if;
  select array_agg(r.id),sum(r.weight_kg) into eligible,total from public.ukm_operator_rolls r
    left join public.ukm_roll_submissions s on s.id=r.submission_id
    where r.assignment_id=p_assignment and (r.submission_id is null or s.state in ('correction','cancelled'));
  if eligible is null then return null; end if;
  insert into public.ukm_roll_submissions(assignment_id,weight_kg) values(p_assignment,total) returning id into submission;
  insert into public.ukm_submission_rolls(submission_id,roll_id,roll_number,weight_kg,created_at)
    select submission,id,roll_number,weight_kg,created_at from public.ukm_operator_rolls where id=any(eligible);
  update public.ukm_operator_rolls set submission_id=submission,
    updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond') where id=any(eligible);
  return submission;
end $$;
revoke all on function public.ukm_submit_assignment_pending(uuid) from public,anon,authenticated;

create function public.ukm_finish_operator_session(p_assignment uuid,p_method text) returns void
language plpgsql security definer set search_path='' as $$
declare a public.ukm_operator_assignments; effective_end timestamptz;
begin
  select * into a from public.ukm_operator_assignments where id=p_assignment for update;
  if not found then raise exception 'This assignment is unavailable.'; end if;
  if a.ended_at is not null then return; end if;
  if p_method not in ('manual','expired','reassigned','legacy') then raise exception 'Invalid ending method.'; end if;
  if p_method='expired' and (a.scheduled_end is null or a.scheduled_end>clock_timestamp()) then return; end if;
  effective_end := case when a.scheduled_end<=clock_timestamp() then a.scheduled_end else clock_timestamp() end;
  perform public.ukm_submit_assignment_pending(a.id);
  update public.ukm_operator_assignments set ended_at=effective_end,status='ended',
    end_method=case when a.scheduled_end<=clock_timestamp() then 'expired' else p_method end,
    ended_by=case when p_method in ('manual','reassigned') and a.scheduled_end>clock_timestamp() then auth.uid() end where id=a.id;
end $$;
revoke all on function public.ukm_finish_operator_session(uuid,text) from public,anon,authenticated;

create function public.ukm_expire_operator_sessions() returns integer
language plpgsql security definer set search_path='' as $$
declare a record; count_ended integer:=0;
begin
  for a in select id from public.ukm_operator_assignments where ended_at is null
    and scheduled_end<=clock_timestamp() order by scheduled_end,id for update skip locked limit 500 loop
    perform public.ukm_finish_operator_session(a.id,'expired'); count_ended:=count_ended+1;
  end loop;
  update public.ukm_operator_assignments set status='active' where ended_at is null
    and status='scheduled' and scheduled_start<=clock_timestamp() and scheduled_end>clock_timestamp();
  return count_ended;
end $$;
revoke all on function public.ukm_expire_operator_sessions() from public,anon,authenticated;

-- Legacy schedules were never recorded. Preserve their records and submit their pending rolls;
-- a Manager starts a new explicitly timed session instead of inventing an old schedule.
do $$ declare a record; begin
  for a in select id from public.ukm_operator_assignments where ended_at is null and scheduled_end is null loop
    perform public.ukm_finish_operator_session(a.id,'legacy');
  end loop;
end $$;

create or replace function public.ukm_end_operator_assignment(p_assignment uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
  perform public.ukm_require_manager();
  perform public.ukm_finish_operator_session(p_assignment,'manual');
end $$;

create or replace function public.ukm_assign_operator(p_operator uuid,p_machine smallint,p_program uuid,p_date date,
  p_shift public.ukm_shift,p_assignment uuid default null) returns uuid
language plpgsql security definer set search_path='' as $$
begin
  perform public.ukm_require_manager();
  raise exception 'Start and end times are required. Reload the updated application.';
end $$;

create function public.ukm_schedule_operator_assignment(p_operator uuid,p_machine smallint,p_program uuid,p_date date,
  p_shift public.ukm_shift,p_start timestamptz,p_end timestamptz,p_assignment uuid default null) returns uuid
language plpgsql security definer set search_path='' as $$
declare a public.ukm_operator_assignments; new_id uuid; job public.jobs; program public.job_programs; machine public.machines;
begin
  perform public.ukm_require_manager();
  if p_date is null or p_shift is null or p_start is null or p_end is null or not isfinite(p_start)
    or not isfinite(p_end) or p_end<=p_start or p_end<=clock_timestamp() then
    raise exception 'Select a valid start time and a later end time that has not passed.'; end if;
  select j.* into job from public.jobs j join public.job_programs p on p.job_id=j.id
    where p.id=p_program for update of j;
  if not found or job.archived_at is not null then raise exception 'Select an active job program.'; end if;
  select * into strict program from public.job_programs where id=p_program for update;
  if exists(select from public.ukm_program_completions where program_id=p_program and reopened_at is null) then
    raise exception 'Completed programs cannot be assigned for production.'; end if;
  select * into machine from public.machines where id=p_machine and removed_at is null for update;
  if not found or machine.dia is distinct from program.dia then raise exception 'The machine and program must have the same DIA.'; end if;
  perform 1 from public.ukm_operators o join public.profiles p on p.id=o.id
    where o.id=p_operator and p.disabled_at is null and p.role='operator' for update of o;
  if not found then raise exception 'Select an active operator.'; end if;
  if p_assignment is not null then
    select * into a from public.ukm_operator_assignments where id=p_assignment for update;
    if not found or a.ended_at is not null then raise exception 'This assignment has ended.'; end if;
    if (a.operator_id,a.machine_id,a.program_id,a.production_date,a.shift,a.scheduled_start,a.scheduled_end)
      is not distinct from (p_operator,p_machine,p_program,p_date,p_shift,p_start,p_end) then return p_assignment; end if;
    perform public.ukm_finish_operator_session(p_assignment,'reassigned');
  end if;
  perform public.ukm_expire_operator_sessions();
  insert into public.ukm_operator_assignments(operator_id,machine_id,program_id,production_date,shift,
    scheduled_start,scheduled_end,status,created_by,details)
    values(p_operator,p_machine,p_program,p_date,p_shift,p_start,p_end,
      case when p_start>clock_timestamp() then 'scheduled' else 'active' end,auth.uid(),
      jsonb_build_object('machine_name',machine.name,'dia',program.dia,'job_id',job.id,'job_number',job.job_number,
        'party',(select name from public.parties where id=job.party_id),'yarn',job.yarn,
        'specification',(select name from public.specifications where id=program.specification_id),
        'loop_length',program.loop_length,'ordered_kg',program.ordered_kg,'remarks',program.remarks)) returning id into new_id;
  return new_id;
exception when exclusion_violation then raise exception 'This physical machine is already assigned during the selected time interval.';
end $$;
revoke all on function public.ukm_schedule_operator_assignment(uuid,smallint,uuid,date,public.ukm_shift,timestamptz,timestamptz,uuid)
  from public,anon,authenticated;
grant execute on function public.ukm_schedule_operator_assignment(uuid,smallint,uuid,date,public.ukm_shift,timestamptz,timestamptz,uuid)
  to authenticated;

create or replace function public.ukm_submit_rolls(p_assignment uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare a public.ukm_operator_assignments;
begin
  if public.ukm_role_for_user() is distinct from 'operator'::public.ukm_role then
    raise exception 'Operator access is required.' using errcode='42501'; end if;
  select * into a from public.ukm_operator_assignments where id=p_assignment and operator_id=auth.uid() for update;
  if not found then raise exception 'This assignment is unavailable.' using errcode='42501'; end if;
  if a.scheduled_end<=clock_timestamp() and a.ended_at is null then
    perform public.ukm_finish_operator_session(a.id,'expired'); return null; end if;
  if a.ended_at is not null or a.scheduled_start is null or a.scheduled_start>clock_timestamp() then
    raise exception 'This assignment is not active.'; end if;
  return public.ukm_submit_assignment_pending(a.id);
end $$;

create or replace function public.ukm_approval_rolls(p_submission uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',i.roll_id,'roll_number',i.roll_number,'weight_kg',i.weight_kg,
    'created_at',coalesce(i.created_at,r.created_at)) order by i.roll_number),'[]')
    from public.ukm_submission_rolls i join public.ukm_operator_rolls r on r.id=i.roll_id where i.submission_id=p_submission
$$;

create function public.ukm_approve_session_rolls(p_submission uuid,p_version timestamptz,p_expected_production numeric) returns void
language plpgsql security definer set search_path='' as $$
declare s public.ukm_roll_submissions; a public.ukm_operator_assignments; produced numeric;
begin
  perform public.ukm_require_manager();
  select a1.* into a from public.ukm_operator_assignments a1 join public.ukm_roll_submissions s1 on s1.assignment_id=a1.id where s1.id=p_submission;
  if not found then raise exception 'This submission is unavailable.'; end if;
  perform 1 from public.jobs j join public.job_programs p on p.job_id=j.id where p.id=a.program_id for update of j;
  perform 1 from public.job_programs where id=a.program_id for update;
  select * into strict s from public.ukm_roll_submissions where id=p_submission for update;
  if s.state='approved' then return; end if;
  select coalesce(sum(quantity_kg),0) into produced from public.production_entries where program_id=a.program_id;
  if s.version is distinct from p_version or produced is distinct from p_expected_production then
    raise exception 'Official production changed. Review the latest quantities and approve again.'; end if;
  perform public.ukm_review_rolls(p_submission,true,'');
end $$;
revoke all on function public.ukm_approve_session_rolls(uuid,timestamptz,numeric) from public,anon,authenticated;
grant execute on function public.ukm_approve_session_rolls(uuid,timestamptz,numeric) to authenticated;

-- Function replacements for saved-roll guards and workspace snapshots are appended below.

create or replace function public.ukm_save_roll(p_assignment uuid,p_roll uuid,p_weight numeric,p_version timestamptz)
returns uuid language plpgsql security definer set search_path='' as $$
declare assignment public.ukm_operator_assignments; existing public.ukm_operator_rolls; next_number integer; new_id uuid; saved_at timestamptz;
begin
  if public.ukm_role_for_user() is distinct from 'operator'::public.ukm_role then
    raise exception 'Operator access is required.' using errcode='42501'; end if;
  select * into assignment from public.ukm_operator_assignments where id=p_assignment and operator_id=auth.uid() for update;
  if not found then raise exception 'This assignment is unavailable.' using errcode='42501'; end if;
  if assignment.ended_at is null and assignment.scheduled_end<=clock_timestamp() then
    perform public.ukm_finish_operator_session(assignment.id,'expired'); return null; end if;
  if assignment.ended_at is not null or assignment.scheduled_start is null
    or assignment.scheduled_start>clock_timestamp() then raise exception 'This assignment is not active.'; end if;
  if exists(select from public.ukm_program_completions where program_id=assignment.program_id and reopened_at is null) then
    raise exception 'This program has been completed.'; end if;
  if assignment.production_date>(clock_timestamp() at time zone 'Asia/Kolkata')::date then
    raise exception 'Roll production cannot be recorded for a future date.'; end if;
  if p_weight is null or p_weight<=0 or p_weight>=1000000000 or p_weight<>round(p_weight,3) then
    raise exception 'Enter a positive roll weight below 1 billion kg with up to three decimal places.'; end if;
  if p_weight+(select coalesce(sum(r.weight_kg),0) from public.ukm_operator_rolls r
    left join public.ukm_roll_submissions s on s.id=r.submission_id
    where r.assignment_id=p_assignment and r.id is distinct from p_roll
      and (r.submission_id is null or s.state in ('correction','cancelled')))>=1000000000 then
    raise exception 'Submit the existing pending rolls before increasing their combined weight beyond the supported limit.'; end if;
  if p_roll is null then
    if assignment.ended_at is not null then raise exception 'This assignment has ended.'; end if;
    if exists(select from public.ukm_program_completions where program_id=assignment.program_id and reopened_at is null) then
      raise exception 'This program has been completed.'; end if;
    select coalesce(max(roll_number),0)+1 into next_number from public.ukm_operator_rolls where assignment_id=p_assignment;
    saved_at:=clock_timestamp();
    if assignment.scheduled_end<=saved_at then perform public.ukm_finish_operator_session(assignment.id,'expired'); return null; end if;
    insert into public.ukm_operator_rolls(assignment_id,roll_number,weight_kg,created_at,updated_at)
      values(p_assignment,next_number,p_weight,saved_at,saved_at) returning id into new_id;
    return new_id;
  end if;
  select * into existing from public.ukm_operator_rolls where id=p_roll and assignment_id=p_assignment for update;
  if not found or existing.updated_at is distinct from p_version then raise exception 'This roll changed. Reload before editing.'; end if;
  if existing.submission_id is not null and not exists(select from public.ukm_roll_submissions
      where id=existing.submission_id and state in ('correction','cancelled')) then
    raise exception 'This roll is protected from editing.'; end if;
  if assignment.scheduled_end<=clock_timestamp() then perform public.ukm_finish_operator_session(assignment.id,'expired'); return null; end if;
  update public.ukm_operator_rolls set weight_kg=p_weight,
    updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond') where id=p_roll;
  return p_roll;
end $$;

create or replace function public.ukm_assignment_snapshot(p_assignment uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select to_jsonb(a)||jsonb_build_object('date',a.production_date,'operator_name',o.full_name,
    'machine_name',m.name,'dia',m.dia,'job_id',j.id,'job_number',j.job_number,'party',party.name,
    'specification',s.name,'loop_length',p.loop_length,'ordered_kg',p.ordered_kg,'yarn',j.yarn,'remarks',p.remarks,
    'completed',exists(select from public.ukm_program_completions where program_id=p.id and reopened_at is null),
    'produced_kg',(select coalesce(sum(quantity_kg),0) from public.production_entries where program_id=p.id),
    'approved_kg',(select coalesce(sum(weight_kg),0) from public.ukm_roll_submissions where assignment_id=a.id and state='approved'))
    ||coalesce(a.details,'{}')||jsonb_build_object(
      'current_ordered_kg',p.ordered_kg,
      'mobile',(select phone from public.ukm_operators where id=a.operator_id),
      'active',a.ended_at is null and a.scheduled_start<=clock_timestamp() and a.scheduled_end>clock_timestamp() and o.disabled_at is null,
      'machine_running',coalesce((select running from public.daily_machine_status where machine_id=a.machine_id
        and date=(clock_timestamp() at time zone 'Asia/Kolkata')::date),false),
      'total_rolls',(select count(*) from public.ukm_operator_rolls where assignment_id=a.id),
      'submitted_kg',(select coalesce(sum(weight_kg),0) from public.ukm_roll_submissions
        where assignment_id=a.id and state in ('submitted','approved')))
  from public.ukm_operator_assignments a join public.profiles o on o.id=a.operator_id
  join public.machines m on m.id=a.machine_id join public.job_programs p on p.id=a.program_id
  join public.jobs j on j.id=p.job_id join public.parties party on party.id=j.party_id
  join public.specifications s on s.id=p.specification_id where a.id=p_assignment
$$;

create or replace function public.ukm_operator_workspace(p_date date default null,p_shift public.ukm_shift default null)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare actor_role public.ukm_role := public.ukm_role_for_user(); result jsonb;
begin
  if actor_role is null then raise exception 'Active staff access is required.' using errcode='42501'; end if;
  perform public.ukm_expire_operator_sessions();
  with scoped as (
    select a.* from public.ukm_operator_assignments a where (actor_role in ('admin','manager') or a.operator_id=auth.uid())
      and (p_date is null or a.production_date=p_date) and (p_shift is null or a.shift=p_shift)
  ) select jsonb_build_object(
    'server_now',clock_timestamp(),
    'reservations',case when actor_role='manager' then (select coalesce(jsonb_agg(jsonb_build_object(
      'id',id,'machine_id',machine_id,'scheduled_start',scheduled_start,'scheduled_end',scheduled_end)),'[]')
      from public.ukm_operator_assignments where ended_at is null) else '[]'::jsonb end,
    'operators',(select coalesce(jsonb_agg(to_jsonb(o)||jsonb_build_object('full_name',p.full_name,'name',p.full_name,
      'enabled',p.disabled_at is null) order by p.full_name),'[]') from public.ukm_operators o
      join public.profiles p on p.id=o.id where actor_role in ('admin','manager') or o.id=auth.uid()),
    'assignments',(select coalesce(jsonb_agg(public.ukm_assignment_snapshot(id) order by production_date,machine_id),'[]') from scoped),
    'rolls',(select coalesce(jsonb_agg(to_jsonb(r)||jsonb_build_object(
      'state',case when s.state='cancelled' then 'correction' else coalesce(s.state,'open') end,
      'editable',(r.submission_id is null or s.state in ('correction','cancelled'))
        and a.ended_at is null and a.scheduled_start<=clock_timestamp() and a.scheduled_end>clock_timestamp()) order by r.roll_number),'[]')
      from public.ukm_operator_rolls r join scoped a on a.id=r.assignment_id
      left join public.ukm_roll_submissions s on s.id=r.submission_id),
    'submissions',(select coalesce(jsonb_agg(public.ukm_approval_snapshot(s.id)
      order by coalesce(s.reviewed_at,s.submitted_at) desc,s.id),'[]')
      from public.ukm_roll_submissions s join scoped a on a.id=s.assignment_id),
    'machines',case when actor_role='manager' then (select coalesce(jsonb_agg(to_jsonb(m)),'[]')
      from public.machines m where m.removed_at is null) else '[]'::jsonb end,
    'programs',case when actor_role='manager' then (select coalesce(jsonb_agg(to_jsonb(p)||jsonb_build_object(
      'job_number',j.job_number,'party',a.name,'yarn',j.yarn,'specification',s.name,'completed',false)),'[]')
      from public.job_programs p join public.jobs j on j.id=p.job_id join public.parties a on a.id=j.party_id
      join public.specifications s on s.id=p.specification_id where j.archived_at is null and not exists(
      select from public.ukm_program_completions c where c.program_id=p.id and c.reopened_at is null)) else '[]'::jsonb end
    ) into result;
  return result;
end $$;

create or replace function public.ukm_edit_roll_approval(p_submission uuid,p_version timestamptz,p_rolls jsonb,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare submission public.ukm_roll_submissions; assignment public.ukm_operator_assignments; job public.jobs;
  line jsonb; requested_roll uuid; weight numeric; total numeric := 0; identifiers uuid[] := '{}';
  before_rolls jsonb; after_rolls jsonb; note text := trim(coalesce(p_reason,'')); actor_name text;
  change numeric; changed_at timestamptz; prior_review public.ukm_operator_reviews;
begin
  perform public.ukm_require_manager();
  if length(note) not between 1 and 1000 then raise exception 'Enter a correction reason of up to 1000 characters.'; end if;
  if jsonb_typeof(p_rolls) is distinct from 'array' or jsonb_array_length(p_rolls)=0 then
    raise exception 'Include every approved roll and a valid corrected weight.'; end if;
  select a.* into assignment from public.ukm_operator_assignments a
    join public.ukm_roll_submissions s on s.assignment_id=a.id where s.id=p_submission;
  if not found then raise exception 'This approval is unavailable.'; end if;
  select j.* into job from public.jobs j join public.job_programs p on p.job_id=j.id
    where p.id=assignment.program_id for update of j;
  perform 1 from public.job_programs where id=assignment.program_id for update;
  select * into submission from public.ukm_roll_submissions where id=p_submission for update;
  for line in select value from jsonb_array_elements(p_rolls) loop
    requested_roll := (line->>'id')::uuid; weight := (line->>'weight_kg')::numeric;
    if requested_roll is null or weight is null or weight<=0 or weight>=1000000000 or weight<>round(weight,3)
      or requested_roll=any(identifiers) then raise exception 'Enter unique rolls and positive weights with up to three decimal places.'; end if;
    if not exists(select from public.ukm_submission_rolls where submission_id=p_submission and roll_id=requested_roll) then
      raise exception 'A roll does not belong to this approval.'; end if;
    identifiers := array_append(identifiers,requested_roll); total := total+weight;
  end loop;
  if cardinality(identifiers)<>(select count(*) from public.ukm_submission_rolls where submission_id=p_submission) then
    raise exception 'Include every roll in this approval.'; end if;
  if total>=1000000000 then raise exception 'The corrected approval total must be below 1 billion kg.'; end if;
  select jsonb_agg(jsonb_build_object('id',i.roll_id,'roll_number',i.roll_number,'weight_kg',(x.value->>'weight_kg')::numeric,'created_at',coalesce(i.created_at,(select created_at from public.ukm_operator_rolls where id=i.roll_id)))
    order by i.roll_number) into after_rolls from jsonb_array_elements(p_rolls) x
    join public.ukm_submission_rolls i on i.submission_id=p_submission and i.roll_id=(x.value->>'id')::uuid;
  if submission.version is distinct from p_version then
    select * into prior_review from public.ukm_operator_reviews where submission_id=p_submission and request_version=p_version;
    if found and prior_review.action='edited' and prior_review.message=note and prior_review.after_rolls=after_rolls then return; end if;
    raise exception 'This approval changed. Reload before correcting it.';
  end if;
  if submission.state<>'approved' then raise exception 'Only currently approved production can be edited.'; end if;
  if job.archived_at is not null or exists(select from public.ukm_program_completions
      where program_id=assignment.program_id and reopened_at is null) then
    raise exception 'Ask an Admin to reopen this finalized program before correcting approved production.'; end if;
  before_rolls := public.ukm_approval_rolls(p_submission);
  if before_rolls=after_rolls then return; end if;
  if exists(select from public.ukm_operator_rolls where id=any(identifiers) and submission_id is distinct from p_submission) then
    raise exception 'The source rolls changed. Reload this approval.'; end if;
  change := total-submission.weight_kg;
  update public.production_entries set quantity_kg=quantity_kg+change,approved_operator_kg=approved_operator_kg+change,
    updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond'),updated_by=auth.uid()
    where id=submission.production_entry_id and program_id=assignment.program_id
      and production_date=assignment.production_date and shift=assignment.shift
      and approved_operator_kg>=submission.weight_kg and quantity_kg>=submission.weight_kg;
  if not found then raise exception 'The linked official production changed. Reload before correcting this approval.'; end if;
  update public.ukm_submission_rolls i set weight_kg=(x.value->>'weight_kg')::numeric
    from jsonb_array_elements(p_rolls) x where i.submission_id=p_submission and i.roll_id=(x.value->>'id')::uuid;
  update public.ukm_operator_rolls r set weight_kg=(x.value->>'weight_kg')::numeric,
    updated_at=greatest(clock_timestamp(),r.updated_at+interval '1 microsecond')
    from jsonb_array_elements(p_rolls) x where r.id=(x.value->>'id')::uuid and r.submission_id=p_submission;
  changed_at := greatest(clock_timestamp(),submission.version+interval '1 microsecond');
  select full_name into actor_name from public.profiles where id=auth.uid();
  update public.ukm_roll_submissions set weight_kg=total,message=note,reviewed_at=changed_at,
    reviewed_by=auth.uid(),version=changed_at where id=p_submission;
  insert into public.ukm_operator_reviews(submission_id,action,message,actor,actor_name,previous_kg,corrected_kg,
    before_rolls,after_rolls,request_version,result_version,recorded_at)
    values(p_submission,'edited',note,auth.uid(),actor_name,submission.weight_kg,total,
      before_rolls,after_rolls,p_version,changed_at,changed_at);
end $$;

select cron.schedule('ukm-operator-session-expiry','* * * * *','select public.ukm_expire_operator_sessions();');
notify pgrst,'reload schema';
commit;
