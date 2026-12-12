begin;

create table public.ukm_operators (
  id uuid primary key references public.profiles on delete restrict,
  phone text not null unique check (phone ~ '^[0-9]{10,15}$'),
  login text not null unique check (login ~ '^[0-9]{10,15}$'),
  details text not null default '' check (length(details)<=1000),
  photo_path text check (length(photo_path)<=240),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp()
);
create table public.ukm_operator_assignments (
  id uuid primary key default gen_random_uuid(),
  operator_id uuid not null references public.ukm_operators on delete restrict,
  machine_id smallint not null references public.machines on delete restrict,
  program_id uuid not null references public.job_programs on delete restrict,
  production_date date not null,
  shift public.ukm_shift not null,
  ended_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  created_by uuid references auth.users on delete set null
);
create unique index ukm_one_active_machine_assignment
  on public.ukm_operator_assignments(machine_id,production_date,shift) where ended_at is null;
create index ukm_operator_assignment_dates on public.ukm_operator_assignments(operator_id,production_date,shift);
create table public.ukm_roll_submissions (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references public.ukm_operator_assignments on delete restrict,
  state text not null default 'submitted' check (state in ('submitted','approved','correction')),
  weight_kg numeric(12,3) not null check (weight_kg>0),
  message text not null default '' check (length(message)<=1000),
  submitted_at timestamptz not null default clock_timestamp(),
  reviewed_at timestamptz,
  reviewed_by uuid references auth.users on delete set null,
  production_entry_id uuid references public.production_entries on delete restrict
);
create table public.ukm_operator_rolls (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references public.ukm_operator_assignments on delete restrict,
  roll_number integer not null check (roll_number>0),
  weight_kg numeric(12,3) not null check (weight_kg>0),
  submission_id uuid references public.ukm_roll_submissions on delete restrict,
  updated_at timestamptz not null default clock_timestamp(),
  unique(assignment_id,roll_number)
);
create table public.ukm_submission_rolls (
  submission_id uuid not null references public.ukm_roll_submissions on delete restrict,
  roll_id uuid not null references public.ukm_operator_rolls on delete restrict,
  roll_number integer not null,
  weight_kg numeric(12,3) not null check (weight_kg>0),
  primary key(submission_id,roll_id)
);
create table public.ukm_operator_reviews (
  id bigint generated always as identity primary key,
  submission_id uuid not null references public.ukm_roll_submissions on delete restrict,
  action text not null check (action in ('approved','correction')),
  message text not null default '',
  actor uuid references auth.users on delete set null,
  recorded_at timestamptz not null default clock_timestamp()
);
alter table public.production_entries add column approved_operator_kg numeric(12,3) not null default 0
  check (approved_operator_kg>=0 and approved_operator_kg<=quantity_kg);

-- Existing policies were written for two roles. Operators use only their scoped
-- workspace and cannot inherit general company reads or calendar writes.
do $$ declare p record; definition text;
begin
  for p in select schemaname,tablename,policyname from pg_policies
      where schemaname='public' and policyname='staff_read' loop
    execute format('alter policy %I on %I.%I using ((select public.ukm_role_for_user()) in (''admin'',''manager''))',
      p.policyname,p.schemaname,p.tablename);
  end loop;
  for p in select oid from pg_proc where pronamespace='public'::regnamespace
    and prosecdef and proname in ('ukm_machine_day','ukm_manage_booking','ukm_edit_profile') loop
    select pg_get_functiondef(p.oid) into definition;
    definition := replace(definition,'public.ukm_role_for_user() is not null',
      'public.ukm_role_for_user() in (''admin'',''manager'')');
    definition := replace(definition,'public.ukm_role_for_user() is null',
      'coalesce(public.ukm_role_for_user() not in (''admin'',''manager''),true)');
    execute definition;
  end loop;
end $$;

create function public.ukm_operator_can_read(p_operator uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select public.ukm_role_for_user() in ('admin','manager')
    or (public.ukm_role_for_user()='operator' and p_operator=auth.uid())
$$;
revoke all on function public.ukm_operator_can_read(uuid) from public,anon,authenticated;
grant execute on function public.ukm_operator_can_read(uuid) to authenticated;
do $$ declare t text;
begin
  foreach t in array array['ukm_operators','ukm_operator_assignments','ukm_roll_submissions',
      'ukm_operator_rolls','ukm_submission_rolls','ukm_operator_reviews'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on public.%I from public,anon,authenticated',t);
    execute format('grant select on public.%I to authenticated',t);
  end loop;
end $$;
create policy operator_read on public.ukm_operators for select to authenticated
  using (public.ukm_operator_can_read(id));
grant select on public.ukm_operators to service_role;
create policy assignment_read on public.ukm_operator_assignments for select to authenticated
  using (public.ukm_operator_can_read(operator_id));
create policy roll_read on public.ukm_operator_rolls for select to authenticated using (
  exists(select from public.ukm_operator_assignments a where a.id=assignment_id));
create policy submission_read on public.ukm_roll_submissions for select to authenticated using (
  exists(select from public.ukm_operator_assignments a where a.id=assignment_id));
create policy submission_roll_read on public.ukm_submission_rolls for select to authenticated using (
  exists(select from public.ukm_roll_submissions s where s.id=submission_id));
create policy review_read on public.ukm_operator_reviews for select to authenticated using (
  exists(select from public.ukm_roll_submissions s where s.id=submission_id));

create or replace function public.ukm_provision_staff_profile() returns trigger
language plpgsql security definer set search_path='' as $$
declare staff jsonb := new.raw_app_meta_data->'ukm_staff_provisioning'; normalized_phone text;
begin
  if staff is not null then
    insert into public.profiles(id,full_name,phone,role)
      values(new.id,staff->>'full_name',coalesce(staff->>'phone',''),(staff->>'role')::public.ukm_role);
    if staff->>'role'='operator' then
      normalized_phone := regexp_replace(coalesce(staff->>'phone',''),'[^0-9]','','g');
      insert into public.ukm_operators(id,phone,login,details)
        values(new.id,normalized_phone,normalized_phone,coalesce(staff->>'details',''));
    end if;
  end if;
  return new;
end $$;

create function public.ukm_save_operator(p_operator uuid,p_name text,p_phone text,p_details text,
  p_enabled boolean,p_photo text) returns void language plpgsql security definer set search_path='' as $$
declare normalized_phone text := regexp_replace(coalesce(p_phone,''),'[^0-9]','','g');
begin
  perform public.ukm_require_manager();
  if p_name is null or length(trim(p_name)) not between 1 and 120 or normalized_phone !~ '^[0-9]{10,15}$'
    or p_enabled is null or length(coalesce(p_details,''))>1000 then
    raise exception 'Enter an operator name, valid mobile number and details of up to 1000 characters.';
  end if;
  if p_photo is not null and (p_photo not like p_operator::text||'/%' or p_photo like '%..%' or length(p_photo)>240) then
    raise exception 'Invalid operator profile photo.';
  end if;
  perform 1 from public.ukm_operators where id=p_operator for update;
  if not found then raise exception 'This operator is unavailable.'; end if;
  update public.ukm_operators set phone=normalized_phone,details=coalesce(p_details,''),photo_path=p_photo,
    updated_at=clock_timestamp() where id=p_operator;
  update public.profiles set full_name=trim(p_name),phone=normalized_phone,
    disabled_at=case when p_enabled then null else coalesce(disabled_at,clock_timestamp()) end
    where id=p_operator and role='operator';
exception when unique_violation then raise exception 'An operator already uses this mobile number.';
end $$;

create function public.ukm_assign_operator(p_operator uuid,p_machine smallint,p_program uuid,p_date date,
  p_shift public.ukm_shift,p_assignment uuid default null) returns uuid
language plpgsql security definer set search_path='' as $$
declare assignment public.ukm_operator_assignments; new_id uuid; job public.jobs; program public.job_programs;
  machine_dia text;
begin
  perform public.ukm_require_manager();
  if p_date is null or p_shift is null then raise exception 'Select a production date and shift.'; end if;
  select j.* into job from public.jobs j join public.job_programs p on p.job_id=j.id
    where p.id=p_program for update of j;
  if not found or job.archived_at is not null then raise exception 'Select an active job program.'; end if;
  select * into strict program from public.job_programs where id=p_program for update;
  if exists(select from public.ukm_program_completions where program_id=p_program and reopened_at is null) then
    raise exception 'Completed programs cannot be assigned for production.';
  end if;
  select dia into machine_dia from public.machines where id=p_machine and removed_at is null for update;
  if not found or machine_dia is distinct from program.dia then raise exception 'The machine and program must have the same DIA.'; end if;
  perform 1 from public.ukm_operators o join public.profiles p on p.id=o.id
    where o.id=p_operator and p.disabled_at is null and p.role='operator' for update of o;
  if not found then raise exception 'Select an active operator.'; end if;
  if p_assignment is not null then
    select * into assignment from public.ukm_operator_assignments where id=p_assignment for update;
    if not found or assignment.ended_at is not null then raise exception 'This assignment has ended.'; end if;
    if (assignment.operator_id,assignment.machine_id,assignment.program_id,assignment.production_date,assignment.shift)
      is not distinct from (p_operator,p_machine,p_program,p_date,p_shift) then return p_assignment; end if;
    -- Correction creates a new identity; prior rolls/submissions retain their original ownership and job.
    update public.ukm_operator_assignments set ended_at=clock_timestamp() where id=p_assignment;
  end if;
  insert into public.ukm_operator_assignments(operator_id,machine_id,program_id,production_date,shift,created_by)
    values(p_operator,p_machine,p_program,p_date,p_shift,auth.uid()) returning id into new_id;
  return new_id;
exception when unique_violation then raise exception 'This physical machine is already assigned for the selected date and shift.';
end $$;

create function public.ukm_end_operator_assignment(p_assignment uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
  perform public.ukm_require_manager();
  update public.ukm_operator_assignments set ended_at=coalesce(ended_at,clock_timestamp()) where id=p_assignment;
  if not found then raise exception 'This assignment is unavailable.'; end if;
end $$;

create function public.ukm_save_roll(p_assignment uuid,p_roll uuid,p_weight numeric,p_version timestamptz)
returns uuid language plpgsql security definer set search_path='' as $$
declare assignment public.ukm_operator_assignments; existing public.ukm_operator_rolls; next_number integer; new_id uuid;
begin
  if public.ukm_role_for_user() is distinct from 'operator'::public.ukm_role then
    raise exception 'Operator access is required.' using errcode='42501'; end if;
  select * into assignment from public.ukm_operator_assignments where id=p_assignment and operator_id=auth.uid() for update;
  if not found then raise exception 'This assignment is unavailable.' using errcode='42501'; end if;
  if assignment.production_date>(clock_timestamp() at time zone 'Asia/Kolkata')::date then
    raise exception 'Roll production cannot be recorded for a future date.'; end if;
  if p_weight is null or p_weight<=0 or p_weight>=1000000000 or p_weight<>round(p_weight,3) then
    raise exception 'Enter a positive roll weight below 1 billion kg with up to three decimal places.'; end if;
  if p_roll is null then
    if assignment.ended_at is not null then raise exception 'This assignment has ended.'; end if;
    if exists(select from public.ukm_program_completions where program_id=assignment.program_id and reopened_at is null) then
      raise exception 'This program has been completed.'; end if;
    select coalesce(max(roll_number),0)+1 into next_number from public.ukm_operator_rolls where assignment_id=p_assignment;
    insert into public.ukm_operator_rolls(assignment_id,roll_number,weight_kg)
      values(p_assignment,next_number,p_weight) returning id into new_id;
    return new_id;
  end if;
  select * into existing from public.ukm_operator_rolls where id=p_roll and assignment_id=p_assignment for update;
  if not found or existing.updated_at is distinct from p_version then raise exception 'This roll changed. Reload before editing.'; end if;
  if existing.submission_id is not null and not exists(select from public.ukm_roll_submissions
      where id=existing.submission_id and state='correction') then
    raise exception 'This roll is protected from editing.'; end if;
  update public.ukm_operator_rolls set weight_kg=p_weight,
    updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond') where id=p_roll;
  return p_roll;
end $$;

create function public.ukm_submit_rolls(p_assignment uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare assignment public.ukm_operator_assignments; total numeric; submission uuid; eligible uuid[];
begin
  if public.ukm_role_for_user() is distinct from 'operator'::public.ukm_role then
    raise exception 'Operator access is required.' using errcode='42501'; end if;
  select * into assignment from public.ukm_operator_assignments where id=p_assignment and operator_id=auth.uid() for update;
  if not found then raise exception 'This assignment is unavailable.' using errcode='42501'; end if;
  select array_agg(r.id),sum(r.weight_kg) into eligible,total from public.ukm_operator_rolls r
    left join public.ukm_roll_submissions s on s.id=r.submission_id
    where r.assignment_id=p_assignment and (r.submission_id is null or s.state='correction');
  if eligible is null then return null; end if;
  insert into public.ukm_roll_submissions(assignment_id,weight_kg) values(p_assignment,total) returning id into submission;
  insert into public.ukm_submission_rolls(submission_id,roll_id,roll_number,weight_kg)
    select submission,id,roll_number,weight_kg from public.ukm_operator_rolls where id=any(eligible);
  update public.ukm_operator_rolls set submission_id=submission,
    updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond') where id=any(eligible);
  return submission;
end $$;

create function public.ukm_review_rolls(p_submission uuid,p_approve boolean,p_message text) returns void
language plpgsql security definer set search_path='' as $$
declare submission public.ukm_roll_submissions; assignment public.ukm_operator_assignments;
  job public.jobs; entry_id uuid; note text := trim(coalesce(p_message,''));
begin
  perform public.ukm_require_manager();
  select a.* into assignment from public.ukm_operator_assignments a
    join public.ukm_roll_submissions s on s.assignment_id=a.id where s.id=p_submission;
  if not found then raise exception 'This submission is unavailable.'; end if;
  -- Match the job editor/manual production/completion lock order before locking a submission.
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
  update public.ukm_roll_submissions set state=case when p_approve then 'approved' else 'correction' end,
    message=note,reviewed_at=clock_timestamp(),reviewed_by=auth.uid(),production_entry_id=entry_id where id=p_submission;
  insert into public.ukm_operator_reviews(submission_id,action,message,actor)
    values(p_submission,case when p_approve then 'approved' else 'correction' end,note,auth.uid());
end $$;

create function public.ukm_assignment_snapshot(p_assignment uuid) returns jsonb
language sql stable security definer set search_path='' as $$
  select to_jsonb(a)||jsonb_build_object('date',a.production_date,'operator_name',o.full_name,
    'machine_name',m.name,'dia',m.dia,'job_id',j.id,'job_number',j.job_number,'party',party.name,
    'specification',s.name,'loop_length',p.loop_length,'ordered_kg',p.ordered_kg,'yarn',j.yarn,'remarks',p.remarks,
    'completed',exists(select from public.ukm_program_completions where program_id=p.id and reopened_at is null),
    'produced_kg',(select coalesce(sum(quantity_kg),0) from public.production_entries where program_id=p.id),
    'approved_kg',(select coalesce(sum(weight_kg),0) from public.ukm_roll_submissions where assignment_id=a.id and state='approved'))
  from public.ukm_operator_assignments a join public.profiles o on o.id=a.operator_id
  join public.machines m on m.id=a.machine_id join public.job_programs p on p.id=a.program_id
  join public.jobs j on j.id=p.job_id join public.parties party on party.id=j.party_id
  join public.specifications s on s.id=p.specification_id where a.id=p_assignment
$$;
revoke all on function public.ukm_assignment_snapshot(uuid) from public,anon,authenticated;

create function public.ukm_operator_workspace(p_date date default null,p_shift public.ukm_shift default null)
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
    'rolls',(select coalesce(jsonb_agg(to_jsonb(r)||jsonb_build_object('state',coalesce(s.state,'open'),
      'editable',r.submission_id is null or s.state='correction') order by r.roll_number),'[]')
      from public.ukm_operator_rolls r join scoped a on a.id=r.assignment_id
      left join public.ukm_roll_submissions s on s.id=r.submission_id),
    'submissions',(select coalesce(jsonb_agg(public.ukm_assignment_snapshot(a.id)||to_jsonb(s)||jsonb_build_object(
      'rolls',(select coalesce(jsonb_agg(to_jsonb(i)||jsonb_build_object('id',i.roll_id) order by i.roll_number),'[]')
      from public.ukm_submission_rolls i where i.submission_id=s.id)) order by s.submitted_at),'[]')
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

-- Manual editing changes only the manual component. Approved roll production
-- remains attached to the same official entry and appears in all existing reports.
create or replace function public.ukm_production_sheet(p_job uuid,p_date date,p_shift public.ukm_shift)
returns jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('job',(select to_jsonb(j) from public.ukm_jobs j where j.id=p_job),
    'programs',coalesce((select jsonb_agg(to_jsonb(p)||jsonb_build_object(
      'shift_kg',e.quantity_kg,'manual_kg',e.quantity_kg-coalesce(e.approved_operator_kg,0),
      'approved_operator_kg',coalesce(e.approved_operator_kg,0),'shift_version',e.updated_at,
      'previous_kg',p.produced_kg-coalesce(e.quantity_kg,0)) order by p.dia,p.position)
    from public.ukm_program_totals p left join public.production_entries e
      on e.program_id=p.id and e.production_date=p_date and e.shift=p_shift where p.job_id=p_job),'[]'))
$$;
create or replace function public.ukm_save_production(p_job uuid,p_date date,p_shift public.ukm_shift,p_lines jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare line jsonb; program uuid; quantity numeric; current_entry public.production_entries;
  expected timestamptz; archived timestamptz; seen uuid[] := '{}';
begin
  perform public.ukm_require_manager();
  if p_date is null or p_shift is null or jsonb_typeof(p_lines) is distinct from 'array' or jsonb_array_length(p_lines)=0 then
    raise exception 'Select a date and shift and enter at least one quantity.'; end if;
  if p_date>(clock_timestamp() at time zone 'Asia/Kolkata')::date then raise exception 'Production dates cannot be in the future.'; end if;
  select archived_at into archived from public.jobs where id=p_job for update;
  if not found then raise exception 'The selected job no longer exists.'; end if;
  if archived is not null then raise exception 'This job is archived.'; end if;
  for line in select value from jsonb_array_elements(p_lines) loop
    program := (line->>'program_id')::uuid; quantity := (line->>'quantity_kg')::numeric; expected := (line->>'version')::timestamptz;
    if quantity is null or quantity<0 or quantity>=1000000000 or quantity<>round(quantity,3) then
      raise exception 'Enter a non-negative manual quantity below 1 billion kg with up to three decimal places.'; end if;
    if program=any(seen) then raise exception 'A program occurs more than once.'; end if;
    seen := array_append(seen,program);
    perform 1 from public.job_programs where id=program and job_id=p_job for update;
    if not found then raise exception 'A program does not belong to this job.'; end if;
    if exists(select from public.ukm_program_completions where program_id=program and reopened_at is null) then
      raise exception 'This program is completed. Ask an Admin to reopen it before changing production.'; end if;
    select * into current_entry from public.production_entries where program_id=program and production_date=p_date and shift=p_shift for update;
    if current_entry.updated_at is distinct from expected then raise exception 'Production changed in another session. Reload before saving.'; end if;
    if current_entry.approved_operator_kg>0 and coalesce((line->>'manual_component')::boolean,false) is not true then
      raise exception 'Reload the updated Production Entry before editing a shift with approved operator rolls.'; end if;
    if current_entry.id is null then
      insert into public.production_entries(program_id,production_date,shift,quantity_kg) values(program,p_date,p_shift,quantity);
    else
      update public.production_entries set quantity_kg=quantity+approved_operator_kg,
        updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond'),updated_by=auth.uid()
        where id=current_entry.id and quantity_kg is distinct from quantity+approved_operator_kg;
    end if;
  end loop;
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
  delete from public.production_entries where id=p_id;
end $$;

-- Private profile photos are visible only to company monitors and the owner.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
  values('operator-photos','operator-photos',false,2097152,array['image/jpeg','image/png']) on conflict(id) do nothing;
create policy operator_photo_read on storage.objects for select to authenticated using (
  bucket_id='operator-photos' and exists(select from public.ukm_operators o
    where (storage.foldername(name))[1]=o.id::text and public.ukm_operator_can_read(o.id)));
create policy operator_photo_insert on storage.objects for insert to authenticated with check (
  bucket_id='operator-photos' and public.ukm_role_for_user()='manager' and exists(select from public.ukm_operators o
    where (storage.foldername(name))[1]=o.id::text));
create policy operator_photo_update on storage.objects for update to authenticated using (
  bucket_id='operator-photos' and public.ukm_role_for_user()='manager') with check (
  bucket_id='operator-photos' and public.ukm_role_for_user()='manager' and exists(select from public.ukm_operators o
    where (storage.foldername(name))[1]=o.id::text));

do $$ declare f record; t text;
begin
  for f in select oid::regprocedure as signature from pg_proc where pronamespace='public'::regnamespace
    and proname in ('ukm_save_operator','ukm_assign_operator','ukm_end_operator_assignment',
      'ukm_save_roll','ukm_submit_rolls','ukm_review_rolls','ukm_operator_workspace') loop
    execute format('revoke all on function %s from public,anon,authenticated',f.signature);
    execute format('grant execute on function %s to authenticated',f.signature);
  end loop;
  foreach t in array array['ukm_operators','ukm_operator_assignments','ukm_operator_rolls','ukm_roll_submissions','ukm_operator_reviews'] loop
    execute format('create trigger record_audit after insert or update on public.%I for each row execute function public.ukm_audit()',t);
    execute format('alter publication supabase_realtime add table public.%I',t);
  end loop;
end $$;
notify pgrst,'reload schema';
commit;
