-- Session timing and expiry execute in PostgreSQL without any Flutter client.
begin;
insert into auth.users(id,email,raw_app_meta_data) values
 ('a0220000-0000-4000-8000-000000000001','session-admin@example.invalid','{"ukm_staff_provisioning":{"role":"admin","full_name":"Session Admin"}}'),
 ('a0220000-0000-4000-8000-000000000002','session-manager@example.invalid','{"ukm_staff_provisioning":{"role":"manager","full_name":"Session Manager"}}'),
 ('a0220000-0000-4000-8000-000000000003','9999902201@operators.kmms.invalid','{"ukm_staff_provisioning":{"role":"operator","full_name":"Session Operator","phone":"9999902201","password_change_required":false}}'),
 ('a0220000-0000-4000-8000-000000000004','9999902202@operators.kmms.invalid','{"ukm_staff_provisioning":{"role":"operator","full_name":"Other Operator","phone":"9999902202","password_change_required":false}}');
insert into public.machines(id,name,number,dia) values(32022,'Session A','SESSION-22-A','26'),(32023,'Session B','SESSION-22-B','26');
insert into public.daily_machine_status(machine_id,date,running) values(32022,(clock_timestamp() at time zone 'Asia/Kolkata')::date,true);
insert into public.parties(id,name) values('b0220000-0000-4000-8000-000000000001','Session Party');
insert into public.specifications(id,name) values('b0220000-0000-4000-8000-000000000002','Session Design');
insert into public.jobs(id,job_number,job_date,party_id,yarn) values('b0220000-0000-4000-8000-000000000003','SESSION-QA-22',current_date,'b0220000-0000-4000-8000-000000000001','Cotton');
insert into public.job_programs(id,job_id,dia,loop_length,ordered_kg,specification_id,position)
 values('b0220000-0000-4000-8000-000000000004','b0220000-0000-4000-8000-000000000003','26',2.8,100,'b0220000-0000-4000-8000-000000000002',1);
insert into public.production_entries(program_id,production_date,shift,quantity_kg)
 values('b0220000-0000-4000-8000-000000000004',current_date,'morning',10);

set local role authenticated;
select set_config('request.jwt.claim.sub','a0220000-0000-4000-8000-000000000002',true);
do $$ declare future uuid; active uuid; other uuid; night_start timestamptz; night_end timestamptz;
begin
  begin
    perform public.ukm_schedule_operator_assignment('a0220000-0000-4000-8000-000000000003',32022::smallint,
      'b0220000-0000-4000-8000-000000000004',current_date,'morning',clock_timestamp(),null);
    raise exception 'Missing end time accepted';
  exception when raise_exception then if sqlerrm not like '%Select a valid%' then raise; end if; end;
  begin
    perform public.ukm_schedule_operator_assignment('a0220000-0000-4000-8000-000000000003',32022::smallint,
      'b0220000-0000-4000-8000-000000000004',current_date,'morning',clock_timestamp()+interval '1 hour',clock_timestamp());
    raise exception 'Reverse time accepted';
  exception when raise_exception then if sqlerrm not like '%Select a valid%' then raise; end if; end;
  future:=public.ukm_schedule_operator_assignment('a0220000-0000-4000-8000-000000000003',32022::smallint,
    'b0220000-0000-4000-8000-000000000004',current_date,'morning',clock_timestamp()+interval '2 hours',clock_timestamp()+interval '3 hours');
  perform set_config('session.future',future::text,true);
  begin
    perform public.ukm_schedule_operator_assignment('a0220000-0000-4000-8000-000000000004',32022::smallint,
      'b0220000-0000-4000-8000-000000000004',current_date,'night',clock_timestamp()+interval '2 hours',clock_timestamp()+interval '4 hours');
    raise exception 'Cross-shift physical overlap accepted';
  exception when raise_exception then if sqlerrm not like '%already assigned%' then raise; end if; end;
  active:=public.ukm_schedule_operator_assignment('a0220000-0000-4000-8000-000000000003',32022::smallint,
    'b0220000-0000-4000-8000-000000000004',current_date,'morning',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '1 hour');
  other:=public.ukm_schedule_operator_assignment('a0220000-0000-4000-8000-000000000003',32023::smallint,
    'b0220000-0000-4000-8000-000000000004',current_date,'morning',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '1 hour');
  perform set_config('session.active',active::text,true); perform set_config('session.other',other::text,true);
  night_start:=(((clock_timestamp() at time zone 'Asia/Kolkata')::date+1)+time '23:30') at time zone 'Asia/Kolkata';
  night_end:=(((clock_timestamp() at time zone 'Asia/Kolkata')::date+2)+time '02:00') at time zone 'Asia/Kolkata';
  perform public.ukm_schedule_operator_assignment('a0220000-0000-4000-8000-000000000003',32023::smallint,
    'b0220000-0000-4000-8000-000000000004',current_date+1,'night',night_start,night_end);
  if exists(select from jsonb_array_elements(public.ukm_operator_workspace(null,null)->'assignments') a
    where a->>'id'=future::text and (a->>'active')::boolean) then raise exception 'Future assignment is active'; end if;
end $$;

select set_config('request.jwt.claim.sub','a0220000-0000-4000-8000-000000000003',true);
do $$ declare a uuid:=current_setting('session.active')::uuid; r public.ukm_operator_rolls; first_time timestamptz; first_version timestamptz;
begin
  begin perform public.ukm_save_roll(current_setting('session.future')::uuid,null,1,null); raise exception 'Future roll accepted';
  exception when raise_exception then if sqlerrm not like '%not active%' then raise; end if; end;
  perform public.ukm_save_roll(a,null,25.5,null);
  select * into strict r from public.ukm_operator_rolls where assignment_id=a;
  first_time:=r.created_at;first_version:=r.updated_at;
  if first_time is null or first_time>clock_timestamp() then raise exception 'Server creation time missing'; end if;
  perform public.ukm_save_roll(a,r.id,26,r.updated_at);
  select * into strict r from public.ukm_operator_rolls where id=r.id;
  if r.created_at<>first_time or r.updated_at<=first_version then raise exception 'Roll edit lost creation/modification times'; end if;
  perform public.ukm_save_roll(a,null,24.75,null);
  perform set_config('session.first',public.ukm_submit_rolls(a)::text,true);
  perform public.ukm_save_roll(a,null,2.125,null);
  if (select array_agg(roll_number order by roll_number) from public.ukm_operator_rolls where assignment_id=a)<>array[1,2,3] then raise exception 'Roll sequence wrong'; end if;
end $$;

-- Simulate the real Cron owner, with no logged-in Operator or Manager and no workspace read.
reset role;
select set_config('request.jwt.claim.sub','',true);
update public.ukm_operator_assignments set scheduled_end=clock_timestamp()-interval '1 second' where id=current_setting('session.active')::uuid;
select public.ukm_expire_operator_sessions();
do $$ declare a public.ukm_operator_assignments; begin
  select * into strict a from public.ukm_operator_assignments where id=current_setting('session.active')::uuid;
  if a.ended_at is null or a.status<>'ended' or a.end_method<>'expired' or a.ended_by is not null then raise exception 'Offline expiry failed'; end if;
  if (select count(*) from public.ukm_roll_submissions where assignment_id=a.id)<>2
    or (select sum(weight_kg) from public.ukm_roll_submissions where assignment_id=a.id)<>52.875 then raise exception 'Unsent rolls were lost or submitted twice'; end if;
  if (select quantity_kg from public.production_entries where program_id=a.program_id)<>10 then raise exception 'Expiry approved production'; end if;
  if not (select running from public.daily_machine_status where machine_id=32022) then raise exception 'Ending changed machine running status'; end if;
  perform public.ukm_expire_operator_sessions();
  if (select count(*) from public.ukm_roll_submissions where assignment_id=a.id)<>2 then raise exception 'Expiry is not idempotent'; end if;
  if not exists(select from cron.job where jobname='ukm-operator-session-expiry' and schedule='* * * * *') then raise exception 'Cron missing'; end if;
end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub','a0220000-0000-4000-8000-000000000003',true);
do $$ begin
  begin perform public.ukm_save_roll(current_setting('session.active')::uuid,null,1,null); raise exception 'Expired roll accepted';
  exception when raise_exception then if sqlerrm not like '%not active%' then raise; end if; end;
  begin perform public.ukm_save_roll(current_setting('session.active')::uuid,
    (select id from public.ukm_operator_rolls where assignment_id=current_setting('session.active')::uuid and roll_number=1),2,
    (select updated_at from public.ukm_operator_rolls where assignment_id=current_setting('session.active')::uuid and roll_number=1));
    raise exception 'Expired roll edit accepted';
  exception when raise_exception then if sqlerrm not like '%not active%' then raise; end if; end;
  begin update public.ukm_operator_rolls set created_at=clock_timestamp();raise exception 'Operator changed protected timestamps';
  exception when insufficient_privilege then null;end;
end $$;

select set_config('request.jwt.claim.sub','a0220000-0000-4000-8000-000000000002',true);
select set_config('session.guarded',public.ukm_schedule_operator_assignment(
  'a0220000-0000-4000-8000-000000000003',32022::smallint,'b0220000-0000-4000-8000-000000000004',
  current_date,'morning',clock_timestamp()-interval '1 minute',clock_timestamp()+interval '1 hour')::text,true);
select set_config('request.jwt.claim.sub','a0220000-0000-4000-8000-000000000003',true);
select public.ukm_save_roll(current_setting('session.guarded')::uuid,null,3.5,null);
do $$ begin
  begin perform public.ukm_save_roll(current_setting('session.guarded')::uuid,null,999999999.999,null);
    raise exception 'Pending total overflow accepted';
  exception when raise_exception then if sqlerrm not like '%supported limit%' then raise;end if;end;
end $$;
reset role;
update public.ukm_operator_assignments set scheduled_end=clock_timestamp()-interval '1 second' where id=current_setting('session.guarded')::uuid;
set local role authenticated;
select set_config('request.jwt.claim.sub','a0220000-0000-4000-8000-000000000003',true);
do $$ declare result uuid; a uuid:=current_setting('session.guarded')::uuid; begin
  result:=public.ukm_save_roll(a,null,9,null);
  if result is not null or (select count(*) from public.ukm_operator_rolls where assignment_id=a)<>1
    or (select ended_at from public.ukm_operator_assignments where id=a) is null
    or (select weight_kg from public.ukm_roll_submissions where assignment_id=a)<>3.5 then
    raise exception 'Roll mutation did not atomically expire the overdue session';end if;
end $$;
select set_config('request.jwt.claim.sub','a0220000-0000-4000-8000-000000000002',true);
select public.ukm_end_operator_assignment(current_setting('session.active')::uuid);
select public.ukm_end_operator_assignment(current_setting('session.other')::uuid);
do $$ declare second public.ukm_roll_submissions; first public.ukm_roll_submissions; begin
  if exists(select from public.ukm_roll_submissions where assignment_id=current_setting('session.other')::uuid) then raise exception 'Empty session created an approval'; end if;
  select * into strict first from public.ukm_roll_submissions where id=current_setting('session.first')::uuid;
  select * into strict second from public.ukm_roll_submissions where assignment_id=current_setting('session.active')::uuid and id<>first.id;
  perform public.ukm_approve_session_rolls(first.id,first.version,10);
  begin perform public.ukm_approve_session_rolls(second.id,second.version,10); raise exception 'Stale official totals accepted';
  exception when raise_exception then if sqlerrm not like '%Official production changed%' then raise;end if;end;
  perform public.ukm_approve_session_rolls(second.id,second.version,60.75);
  perform public.ukm_approve_session_rolls(second.id,second.version,60.75);
  if (select quantity_kg from public.production_entries where program_id='b0220000-0000-4000-8000-000000000004')<>62.875 then raise exception 'Approval double counted or lost manual production'; end if;
  if exists(select from jsonb_array_elements((select s->'rolls' from jsonb_array_elements(public.ukm_operator_workspace(null,null)->'submissions') s where s->>'id'=first.id::text)) r
    where r->>'created_at' is null) then raise exception 'Approval snapshot lost roll timestamps'; end if;
end $$;

select public.ukm_save_operator('a0220000-0000-4000-8000-000000000003','Session Operator','9999902201','Historical details',false,null);
select set_config('request.jwt.claim.sub','a0220000-0000-4000-8000-000000000001',true);
do $$ declare data jsonb:=public.ukm_operator_workspace(null,null); begin
  if not exists(select from jsonb_array_elements(data->'assignments') a where a->>'end_method'='expired' and a->>'mobile'='9999902201') then raise exception 'Admin history/mobile missing'; end if;
  if not exists(select from jsonb_array_elements(data->'operators') o where o->>'id'='a0220000-0000-4000-8000-000000000003' and not (o->>'enabled')::boolean)
    or exists(select from jsonb_array_elements(data->'assignments') a where (a->>'active')::boolean) then raise exception 'Disabled operator history or active filtering incorrect';end if;
  begin perform public.ukm_end_operator_assignment(current_setting('session.future')::uuid);raise exception 'Admin ended a session';
  exception when insufficient_privilege then null;end;
  if has_function_privilege('authenticated','public.ukm_finish_operator_session(uuid,text)','EXECUTE')
    or has_function_privilege('authenticated','public.ukm_expire_operator_sessions()','EXECUTE') then raise exception 'Internal expiry function exposed';end if;
end $$;
rollback;
