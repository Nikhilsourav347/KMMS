begin;

alter table public.ukm_roll_submissions
  drop constraint ukm_roll_submissions_state_check,
  add constraint ukm_roll_submissions_state_check check (state in ('submitted','approved','correction','cancelled')),
  add column version timestamptz not null default clock_timestamp(),
  add column original_approved_kg numeric(12,3),
  add column approved_at timestamptz,
  add column approved_by uuid references auth.users on delete set null,
  add column approved_by_name text;
alter table public.ukm_operator_reviews
  drop constraint ukm_operator_reviews_action_check,
  add constraint ukm_operator_reviews_action_check check (action in ('approved','correction','edited','cancelled')),
  add column previous_kg numeric(12,3),
  add column corrected_kg numeric(12,3),
  add column before_rolls jsonb not null default '[]',
  add column after_rolls jsonb not null default '[]',
  add column actor_name text,
  add column request_version timestamptz,
  add column result_version timestamptz;
create unique index ukm_approval_change_version on public.ukm_operator_reviews(submission_id,request_version)
  where request_version is not null;

update public.ukm_roll_submissions s set original_approved_kg=s.weight_kg,approved_at=s.reviewed_at,
  approved_by=s.reviewed_by,approved_by_name=p.full_name
from public.profiles p where s.state='approved' and p.id=s.reviewed_by;
update public.ukm_roll_submissions set original_approved_kg=weight_kg,approved_at=reviewed_at
where state='approved' and original_approved_kg is null;
update public.ukm_operator_reviews r set previous_kg=0,
  corrected_kg=case when r.action='approved' then s.weight_kg else 0 end,
  after_rolls=coalesce((select jsonb_agg(jsonb_build_object('id',i.roll_id,'roll_number',i.roll_number,'weight_kg',i.weight_kg)
    order by i.roll_number) from public.ukm_submission_rolls i where i.submission_id=s.id),'[]'),
  actor_name=p.full_name
from public.ukm_roll_submissions s left join public.profiles p on p.id=s.reviewed_by where s.id=r.submission_id;

create function public.ukm_approval_rolls(p_submission uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',roll_id,'roll_number',roll_number,'weight_kg',weight_kg)
    order by roll_number),'[]') from public.ukm_submission_rolls where submission_id=p_submission
$$;
revoke all on function public.ukm_approval_rolls(uuid) from public,anon,authenticated;

create or replace function public.ukm_review_rolls(p_submission uuid,p_approve boolean,p_message text) returns void
language plpgsql security definer set search_path='' as $$
declare submission public.ukm_roll_submissions; assignment public.ukm_operator_assignments;
  job public.jobs; entry_id uuid; note text := trim(coalesce(p_message,'')); actor_name text; changed_at timestamptz;
begin
  perform public.ukm_require_manager();
  select a.* into assignment from public.ukm_operator_assignments a
    join public.ukm_roll_submissions s on s.assignment_id=a.id where s.id=p_submission;
  if not found then raise exception 'This submission is unavailable.'; end if;
  select j.* into job from public.jobs j join public.job_programs p on p.job_id=j.id
    where p.id=assignment.program_id for update of j;
  perform 1 from public.job_programs where id=assignment.program_id for update;
  select * into submission from public.ukm_roll_submissions where id=p_submission for update;
  if submission.state='approved' and p_approve is true then return; end if;
  if submission.state<>'submitted' then raise exception 'This submission was already reviewed.'; end if;
  if p_approve is null or length(note)>1000 or (not p_approve and length(note)=0) then
    raise exception 'Enter a concise correction message of up to 1000 characters.'; end if;
  if p_approve then
    if job.archived_at is not null or exists(select from public.ukm_program_completions
        where program_id=assignment.program_id and reopened_at is null) then
      raise exception 'Reopen this job program before approving further production.'; end if;
    insert into public.production_entries(program_id,production_date,shift,quantity_kg,approved_operator_kg)
      values(assignment.program_id,assignment.production_date,assignment.shift,submission.weight_kg,submission.weight_kg)
      on conflict(program_id,production_date,shift) do update
      set quantity_kg=public.production_entries.quantity_kg+excluded.quantity_kg,
        approved_operator_kg=public.production_entries.approved_operator_kg+excluded.approved_operator_kg,
        updated_at=greatest(clock_timestamp(),public.production_entries.updated_at+interval '1 microsecond'),updated_by=auth.uid()
      returning id into entry_id;
  end if;
  select full_name into actor_name from public.profiles where id=auth.uid();
  changed_at := greatest(clock_timestamp(),submission.version+interval '1 microsecond');
  update public.ukm_roll_submissions set state=case when p_approve then 'approved' else 'correction' end,
    message=note,reviewed_at=changed_at,reviewed_by=auth.uid(),production_entry_id=entry_id,version=changed_at,
    original_approved_kg=case when p_approve then weight_kg end,
    approved_at=case when p_approve then changed_at end,approved_by=case when p_approve then auth.uid() end,
    approved_by_name=case when p_approve then actor_name end where id=p_submission;
  insert into public.ukm_operator_reviews(submission_id,action,message,actor,actor_name,
    previous_kg,corrected_kg,after_rolls,recorded_at)
    values(p_submission,case when p_approve then 'approved' else 'correction' end,note,auth.uid(),actor_name,
      0,case when p_approve then submission.weight_kg else 0 end,public.ukm_approval_rolls(p_submission),changed_at);
end $$;

create function public.ukm_edit_roll_approval(p_submission uuid,p_version timestamptz,p_rolls jsonb,p_reason text)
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
  select jsonb_agg(jsonb_build_object('id',i.roll_id,'roll_number',i.roll_number,'weight_kg',(x.value->>'weight_kg')::numeric)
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

create function public.ukm_cancel_roll_approval(p_submission uuid,p_version timestamptz,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare submission public.ukm_roll_submissions; assignment public.ukm_operator_assignments; job public.jobs;
  note text := trim(coalesce(p_reason,'')); actor_name text; changed_at timestamptz; before_rolls jsonb;
begin
  perform public.ukm_require_manager();
  if length(note) not between 1 and 1000 then raise exception 'Enter a cancellation reason of up to 1000 characters.'; end if;
  select a.* into assignment from public.ukm_operator_assignments a
    join public.ukm_roll_submissions s on s.assignment_id=a.id where s.id=p_submission;
  if not found then raise exception 'This approval is unavailable.'; end if;
  select j.* into job from public.jobs j join public.job_programs p on p.job_id=j.id
    where p.id=assignment.program_id for update of j;
  perform 1 from public.job_programs where id=assignment.program_id for update;
  select * into submission from public.ukm_roll_submissions where id=p_submission for update;
  if submission.state='cancelled' then return; end if;
  if submission.version is distinct from p_version then raise exception 'This approval changed. Reload before cancelling it.'; end if;
  if submission.state<>'approved' then raise exception 'Only currently approved production can be cancelled.'; end if;
  if job.archived_at is not null or exists(select from public.ukm_program_completions
      where program_id=assignment.program_id and reopened_at is null) then
    raise exception 'Ask an Admin to reopen this finalized program before cancelling approved production.'; end if;
  update public.production_entries set quantity_kg=quantity_kg-submission.weight_kg,
    approved_operator_kg=approved_operator_kg-submission.weight_kg,
    updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond'),updated_by=auth.uid()
    where id=submission.production_entry_id and program_id=assignment.program_id
      and production_date=assignment.production_date and shift=assignment.shift
      and approved_operator_kg>=submission.weight_kg and quantity_kg>=submission.weight_kg;
  if not found then raise exception 'The linked official production changed. Reload before cancelling this approval.'; end if;
  changed_at := greatest(clock_timestamp(),submission.version+interval '1 microsecond');
  select full_name into actor_name from public.profiles where id=auth.uid();
  before_rolls := public.ukm_approval_rolls(p_submission);
  update public.ukm_roll_submissions set state='cancelled',message=note,reviewed_at=changed_at,
    reviewed_by=auth.uid(),version=changed_at where id=p_submission;
  update public.ukm_operator_rolls set updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond')
    where submission_id=p_submission;
  insert into public.ukm_operator_reviews(submission_id,action,message,actor,actor_name,previous_kg,corrected_kg,
    before_rolls,after_rolls,request_version,result_version,recorded_at)
    values(p_submission,'cancelled',note,auth.uid(),actor_name,submission.weight_kg,0,
      before_rolls,before_rolls,p_version,changed_at,changed_at);
end $$;

-- Returned live rolls can be resubmitted while the cancelled approval and its
-- frozen individual weights remain available to history and audit readers.
do $$ declare definition text;
begin
  select pg_get_functiondef('public.ukm_save_roll(uuid,uuid,numeric,timestamptz)'::regprocedure) into definition;
  definition := replace(definition,'state=''correction''','state in (''correction'',''cancelled'')');
  execute definition;
  select pg_get_functiondef('public.ukm_submit_rolls(uuid)'::regprocedure) into definition;
  definition := replace(definition,'s.state=''correction''','s.state in (''correction'',''cancelled'')');
  execute definition;
  select pg_get_functiondef('public.ukm_assignment_snapshot(uuid)'::regprocedure) into definition;
  definition := replace(definition,'''machine_name'',m.name,''dia'',m.dia,',
    '''machine_name'',m.name,''machine_type'',m.type,''dia'',m.dia,');
  execute definition;
end $$;

create or replace function public.ukm_delete_production(p_id uuid,p_version timestamptz) returns void
language plpgsql security definer set search_path='' as $$
declare job public.jobs; entry public.production_entries;
begin
  perform public.ukm_require_manager();
  select j.* into job from public.production_entries e join public.job_programs p on p.id=e.program_id
    join public.jobs j on j.id=p.job_id where e.id=p_id for update of j;
  if not found then raise exception 'This production entry is unavailable.'; end if;
  if job.archived_at is not null then raise exception 'This job is archived.'; end if;
  select * into entry from public.production_entries where id=p_id for update;
  if not found or entry.updated_at is distinct from p_version then raise exception 'Production changed in another session. Reload before deleting.'; end if;
  if entry.approved_operator_kg>0 then
    raise exception 'Approved operator production cannot be deleted. Edit only the manual quantity in Production Entry.'; end if;
  if exists(select from public.ukm_roll_submissions where production_entry_id=p_id) then
    raise exception 'This entry preserves approval history. Set its manual quantity to zero in Production Entry instead of deleting it.'; end if;
  delete from public.production_entries where id=p_id;
end $$;

create function public.ukm_approval_snapshot(p_submission uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select public.ukm_assignment_snapshot(s.assignment_id)||to_jsonb(s)||jsonb_build_object(
    'approved_by_name',coalesce(s.approved_by_name,approved.full_name),'reviewed_by_name',reviewer.full_name,
    'effective_approved_kg',case when s.state='approved' then s.weight_kg else 0 end,
    'total_rolls',(select count(*) from public.ukm_submission_rolls where submission_id=s.id),
    'rolls',public.ukm_approval_rolls(s.id),
    'reviews',(select coalesce(jsonb_agg(to_jsonb(r) order by r.recorded_at,r.id),'[]')
      from public.ukm_operator_reviews r where r.submission_id=s.id))
  from public.ukm_roll_submissions s left join public.profiles approved on approved.id=s.approved_by
    left join public.profiles reviewer on reviewer.id=s.reviewed_by where s.id=p_submission
$$;
revoke all on function public.ukm_approval_snapshot(uuid) from public,anon,authenticated;

create or replace function public.ukm_operator_workspace(p_date date default null,p_shift public.ukm_shift default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor_role public.ukm_role := public.ukm_role_for_user(); result jsonb;
begin
  if actor_role is null then raise exception 'Active staff access is required.' using errcode='42501'; end if;
  with scoped as (
    select a.* from public.ukm_operator_assignments a where (actor_role in ('admin','manager') or a.operator_id=auth.uid())
      and (p_date is null or a.production_date=p_date) and (p_shift is null or a.shift=p_shift)
  ) select jsonb_build_object(
    'operators',(select coalesce(jsonb_agg(to_jsonb(o)||jsonb_build_object('full_name',p.full_name,'name',p.full_name,
      'enabled',p.disabled_at is null) order by p.full_name),'[]') from public.ukm_operators o
      join public.profiles p on p.id=o.id where actor_role in ('admin','manager') or o.id=auth.uid()),
    'assignments',(select coalesce(jsonb_agg(public.ukm_assignment_snapshot(id) order by production_date,machine_id),'[]') from scoped),
    'rolls',(select coalesce(jsonb_agg(to_jsonb(r)||jsonb_build_object(
      'state',case when s.state='cancelled' then 'correction' else coalesce(s.state,'open') end,
      'editable',r.submission_id is null or s.state in ('correction','cancelled')) order by r.roll_number),'[]')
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

revoke all on function public.ukm_edit_roll_approval(uuid,timestamptz,jsonb,text),
  public.ukm_cancel_roll_approval(uuid,timestamptz,text) from public,anon,authenticated;
grant execute on function public.ukm_edit_roll_approval(uuid,timestamptz,jsonb,text),
  public.ukm_cancel_roll_approval(uuid,timestamptz,text) to authenticated;
notify pgrst,'reload schema';
commit;
