-- Fixtures run in a transaction and leave no company records behind.
begin;

insert into auth.users(id,email,raw_app_meta_data) values
  ('a0090000-0000-4000-8000-000000000001','test-009-admin@example.invalid',
   '{"ukm_staff_provisioning":{"role":"admin","full_name":"Operations Test Admin"}}'),
  ('a0090000-0000-4000-8000-000000000002','test-009-manager@example.invalid',
   '{"ukm_staff_provisioning":{"role":"manager","full_name":"Operations Test Manager"}}'),
  ('a0090000-0000-4000-8000-000000000003','test-009-admin-two@example.invalid',
   '{"ukm_staff_provisioning":{"role":"admin","full_name":"Operations Test Admin Two"}}');

insert into public.machines(id,name,number,dia) values
  (31009,'UKM Operations Test Machine 009','UKM-QA-009','30A-009');

insert into public.ukm_events(category,action,actor,actor_name,actor_role,subject) values
  ('schedule','created','a0090000-0000-4000-8000-000000000002','Operations Test Manager','manager','{"legacy_009_fixture":true}'),
  ('job','updated','a0090000-0000-4000-8000-000000000002','Operations Test Manager','manager','{"legacy_009_fixture":true}'),
  ('job','deleted','a0090000-0000-4000-8000-000000000002','Operations Test Manager','manager','{"legacy_009_fixture":true}');

set local role authenticated;
do $$
declare
  admin uuid := 'a0090000-0000-4000-8000-000000000001';
  manager uuid := 'a0090000-0000-4000-8000-000000000002';
  other_admin uuid := 'a0090000-0000-4000-8000-000000000003';
  today date := (clock_timestamp() at time zone 'Asia/Kolkata')::date;
  job uuid; empty_job uuid; program uuid; entry uuid; version timestamptz;
  booking public.schedules; manager_booking public.schedules;
  notification_id bigint; result jsonb; disposition text;
  programs jsonb := '[{"dia":"30A-009","loop_length":"2.5","ordered_kg":"20.125","specification":"009 Jersey"}]';
begin
  perform set_config('request.jwt.claim.sub',admin::text,true);
  perform public.ukm_manage_booking(31009::smallint,null,null,today+1,today+2,'Two days',false);
  select * into strict booking from public.schedules where machine_id=31009;
  if jsonb_array_length(public.ukm_bookings(today+2,today+3))<1 then
    raise exception 'Calendar did not include an overlapping booking.';
  end if;

  perform set_config('request.jwt.claim.sub',manager::text,true);
  if not exists(select from public.ukm_events where category='schedule' and action='created'
    and actor=admin and subject->>'id'=booking.id::text) then
    raise exception 'Manager did not receive Admin booking event.';
  end if;
  if exists(select from public.ukm_events where subject ? 'legacy_009_fixture') then
    raise exception 'Manager can read a legacy Manager notification.';
  end if;
  begin
    perform public.ukm_manage_booking(31009::smallint,null,null,today+2,today+3,'Conflict',false);
    raise exception 'Overlapping booking succeeded.';
  exception when raise_exception then
    if sqlerrm<>'This machine already has a booking during the selected dates.' then raise; end if;
  end;
  perform public.ukm_manage_booking(31009::smallint,booking.id,booking.updated_at,today+2,today+4,'Moved',false);
  begin
    perform public.ukm_manage_booking(31009::smallint,booking.id,booking.updated_at,today+1,today+1,'Stale',false);
    raise exception 'A stale booking edit succeeded.';
  exception when raise_exception then
    if sqlerrm<>'This booking changed in another session. Reload and try again.' then raise; end if;
  end;
  select * into strict booking from public.schedules where machine_id=31009;
  perform public.ukm_manage_booking(31009::smallint,null,null,today+10,today+10,'',false);
  select * into strict manager_booking from public.schedules
    where machine_id=31009 and start_date=today+10;
  perform public.ukm_manage_booking(31009::smallint,manager_booking.id,
    manager_booking.updated_at,today+10,today+10,'',true);
  perform public.ukm_manage_booking(31009::smallint,booking.id,booking.updated_at,today+2,today+4,'Moved',false);

  job := public.ukm_save_job(null,null,today,'UKM-QA-009-A','Operations QA Party','Cotton',programs);
  empty_job := public.ukm_save_job(null,null,today,'UKM-QA-009-B','Operations QA Party','Cotton',programs);
  set constraints ukm_job_event immediate;
  set constraints ukm_job_event deferred;
  if exists(select from public.ukm_events where category='job') then
    raise exception 'Manager can access job notifications.';
  end if;

  select id into strict program from public.job_programs where job_id=job;
  select updated_at into strict version from public.jobs where id=job;
  perform public.ukm_save_job(job,version,today,'UKM-QA-009-A','Operations QA Party',
    'Edited cotton',jsonb_build_array((programs->0) || jsonb_build_object('id',program)));
  perform public.ukm_save_production(job,today-1,'morning',
    jsonb_build_array(jsonb_build_object('program_id',program,'quantity_kg',2.125)));
  perform public.ukm_save_production(job,today,'night',
    jsonb_build_array(jsonb_build_object('program_id',program,'quantity_kg',3.125)));
  select id,updated_at into strict entry,version
    from public.production_entries where program_id=program and shift='night';
  perform public.ukm_save_production(job,today,'night',
    jsonb_build_array(jsonb_build_object('program_id',program,'quantity_kg',4.125,'version',version)));
  begin
    perform public.ukm_delete_production(entry,version);
    raise exception 'A stale production delete succeeded.';
  exception when raise_exception then
    if sqlerrm<>'Production changed in another session. Reload before deleting.' then raise; end if;
  end;
  select updated_at into strict version from public.production_entries where id=entry;

  perform set_config('request.jwt.claim.sub',admin::text,true);
  begin
    perform public.ukm_delete_production(entry,version);
    raise exception 'Admin deleted a production record.';
  exception when insufficient_privilege then null;
  end;
  if exists(select from public.ukm_events where category='schedule' or subject ? 'legacy_009_fixture') then
    raise exception 'Admin can access excluded schedule, edit, or deletion notifications.';
  end if;
  select id into strict notification_id from public.ukm_events where category='job' and action='created'
    and subject->>'id'=job::text and jsonb_array_length(subject->'programs')=1;
  result := public.ukm_inbox();
  if not exists(select from jsonb_array_elements(result->'events') e
      where (e->>'id')::bigint=notification_id and e->>'is_read'='false')
    or exists(select from jsonb_array_elements(result->'events') e where e->>'actor'=admin::text) then
    raise exception 'Inbox missed the job notification or included the actor’s own action.';
  end if;
  perform public.ukm_mark_read(notification_id,null);
  perform public.ukm_mark_read(notification_id,null);
  if (select count(*) from public.ukm_event_reads where event_id=notification_id and user_id=admin)<>1 then
    raise exception 'Mark read is not idempotent.';
  end if;
  perform set_config('request.jwt.claim.sub',other_admin::text,true);
  if exists(select from public.ukm_event_reads r where r.event_id=notification_id) then
    raise exception 'Another Admin inherited or could read account A’s read state.';
  end if;

  perform set_config('request.jwt.claim.sub',manager::text,true);
  perform public.ukm_delete_production(entry,version);
  result := public.ukm_report(today-1,today,null,job,null,null);
  if jsonb_array_length(result->'entries')<>1
    or ((result->'programs'->0)->>'balance_kg')::numeric is distinct from 18.000 then
    raise exception 'Report failed to recalculate after deleting a production entry.';
  end if;
  result := public.ukm_report_selection(today,today,array[job,empty_job],null);
  if jsonb_array_length(result->'programs')<>2 or jsonb_array_length(result->'entries')<>0
    or (select (p->>'balance_kg')::numeric from jsonb_array_elements(result->'programs') p
        where p->>'job_id'=job::text) is distinct from 18.000
  then raise exception 'Multi-job report did not include earlier history and the unproduced job.'; end if;
  result := public.ukm_report_selection(today-1,today,null,array['30A-009','31A-009']);
  if not exists(select from jsonb_array_elements(result->'entries') p where p->>'job_id'=job::text)
  then raise exception 'Multi-DIA report missed the selected alphanumeric DIA.'; end if;
  select updated_at into strict version from public.jobs where id=job;
  disposition := public.ukm_remove_job(job,version);
  if disposition <> 'archived'
    or not exists(select from public.production_entries where program_id=program) then
    raise exception 'Removing a used job lost production history.';
  end if;
  select updated_at into strict version from public.jobs where id=empty_job;
  disposition := public.ukm_remove_job(empty_job,version);
  if disposition <> 'deleted'
    or exists(select from public.job_programs where job_id=empty_job) then
    raise exception 'Removing an unused job did not remove its programs.';
  end if;
  begin
    perform public.ukm_save_production(job,today,'morning',
      jsonb_build_array(jsonb_build_object('program_id',program,'quantity_kg',1)));
    raise exception 'An archived job accepted production.';
  exception when raise_exception then
    if sqlerrm<>'This job is archived.' then raise; end if;
  end;
  set constraints ukm_job_event immediate;

  perform set_config('request.jwt.claim.sub',admin::text,true);
  perform public.ukm_manage_booking(31009::smallint,booking.id,booking.updated_at,today+3,today+5,'Moved by Admin',false);
  select * into strict booking from public.schedules where id=booking.id;
  perform public.ukm_manage_booking(31009::smallint,booking.id,booking.updated_at,today+3,today+5,'Remarks only',false);
  select * into strict booking from public.schedules where id=booking.id;
  perform public.ukm_manage_booking(31009::smallint,booking.id,booking.updated_at,today+3,today+5,'Remarks only',true);
  if exists(select from public.ukm_events where category='job' and action='deleted')
    or not exists(select from jsonb_array_elements(public.ukm_recent_activity()) a
        where a->>'table'='production_entries' and a->>'action'='delete')
  then raise exception 'Staff actions were not recorded in events and audit activity.'; end if;

  perform public.ukm_mark_read(null,(select max(id) from public.ukm_events));
  if (public.ukm_inbox()->>'unread')::int<>0 then raise exception 'Mark all did not clear unread notifications.'; end if;
  perform set_config('request.jwt.claim.sub',manager::text,true);
  if public.ukm_recent_activity()<>'[]' or (select array_agg(action order by id)
    from public.ukm_events where category='schedule' and actor=admin and subject->>'id'=booking.id::text)
    is distinct from array['created','rescheduled','cancelled']
  then raise exception 'Manager activity permissions or cancellation notification failed.'; end if;

  perform set_config('request.jwt.claim.sub',admin::text,true);
  perform public.ukm_manage_booking(31009::smallint,null,null,today+7,today+10,'Keep existing notes',false);
  select * into strict booking from public.schedules where machine_id=31009 and start_date=today+7;
  perform public.ukm_manage_booking(31009::smallint,booking.id,booking.updated_at,today+8,today+8,'',true);
  if exists(select from public.schedules where machine_id=31009 and today+8 between start_date and end_date)
    or not exists(select from public.schedules where id=booking.id
      and start_date=today+7 and end_date=today+7 and remarks='Keep existing notes')
    or not exists(select from public.schedules where machine_id=31009
      and start_date=today+9 and end_date=today+10 and remarks='Keep existing notes'
      and created_by=booking.created_by and created_at=booking.created_at)
  then raise exception 'Cancelling a calendar cell changed another booked date or its details.'; end if;
  perform set_config('request.jwt.claim.sub',manager::text,true);
  if (select array_agg(action order by id) from public.ukm_events
      where category='schedule' and subject->>'id'=booking.id::text)
      is distinct from array['created','cancelled']
    or not exists(select from public.ukm_events where category='schedule'
      and subject->>'id'=booking.id::text and action='cancelled'
      and subject->'previous'=jsonb_build_array(today+8,today+8))
    or exists(select from public.ukm_events where category='schedule' and action='created'
      and subject->'current'=jsonb_build_array(today+9,today+10) and actor=admin)
  then raise exception 'A calendar cancellation did not send exactly one notification for the selected date.'; end if;

  select * into strict manager_booking from public.schedules where machine_id=31009 and start_date=today+9;
  perform public.ukm_manage_booking(31009::smallint,manager_booking.id,
    manager_booking.updated_at,today+9,today+9,'',true);
  if not exists(select from public.schedules where id=manager_booking.id and start_date=today+10
    and end_date=today+10 and remarks='Keep existing notes')
  then raise exception 'Manager cancellation did not preserve the next booked date.'; end if;
end $$;
reset role;
do $$
begin
  if exists(select from public.ukm_calendar_day_split)
  then raise exception 'The calendar cancellation left an active split marker.'; end if;
  if exists(select from public.ukm_events
    where actor in ('a0090000-0000-4000-8000-000000000001','a0090000-0000-4000-8000-000000000002')
      and not (subject ? 'legacy_009_fixture')
      and not (
        (category='job' and actor_role='manager' and action='created')
        or (category='schedule' and actor_role='admin' and action in ('created','rescheduled','cancelled'))
      )
  ) then raise exception 'An excluded action generated a stored notification.'; end if;
  if (select count(*) from public.ukm_events where subject ? 'legacy_009_fixture')<>3
  then raise exception 'Legacy notification records were changed.'; end if;
end $$;
select 'Staff operations and authorization checks passed' as result;
rollback;
