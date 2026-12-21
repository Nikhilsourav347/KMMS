-- Run after migrations in a disposable database. Fixtures are rolled back.
begin;

do $$
begin
  if (select count(*) from cron.job
    where jobname in ('ukm-machine-reset-evening','ukm-machine-reset-morning'))<>2
  or not exists(select from cron.job where jobname='ukm-machine-reset-evening'
    and schedule='30 14 * * *' and active and command like '%time ''20:00''%')
  or not exists(select from cron.job where jobname='ukm-machine-reset-morning'
    and schedule='30 2 * * *' and active and command like '%time ''08:00''%') then
    raise exception 'Expected one active machine reset job for each 8:00 IST cutoff.';
  end if;
end $$;

insert into auth.users(id,email,raw_app_meta_data) values
  ('a0130000-0000-4000-8000-000000000001','reset-admin@example.invalid',
   '{"ukm_staff_provisioning":{"role":"admin","full_name":"Reset Test Admin"}}'),
  ('a0130000-0000-4000-8000-000000000002','reset-manager@example.invalid',
   '{"ukm_staff_provisioning":{"role":"manager","full_name":"Reset Test Manager"}}');

insert into public.machines(id,name,number,dia,removed_at) values
  (31013,'Reset A','UKM-QA-013-A','24',null),
  (31014,'Reset B','UKM-QA-013-B','26',null),
  (31015,'Reset C','UKM-QA-013-C','28',null),
  (31016,'Reset D','UKM-QA-013-D','30','2000-01-01 00:00+00'),
  (31017,'Reset E','UKM-QA-013-E','32',null);

insert into public.daily_machine_status(machine_id,date,running,updated_at,revision) values
  (31013,'2000-01-01',true,'2000-01-01 14:29+00',6),
  (31013,'1999-12-31',true,'1999-12-31 14:29+00',8),
  (31014,'2000-01-01',false,'2000-01-01 14:29+00',9),
  (31016,'2000-01-01',true,'2000-01-01 14:29+00',7),
  (31017,'2000-01-01',true,'2000-01-01 14:31+00',2);

insert into public.machine_status_history(machine_id,shift_date,shift,status,dia,updated_at)
values (31015,'2000-01-01','night','running','28','2000-01-01 14:30+00');

select public.ukm_reset_daily_machine_status('2000-01-01 14:30+00');

do $$
begin
  if not exists(select from public.daily_machine_status where machine_id=31013 and date='2000-01-01'
    and not running and revision=7 and updated_by is null)
  or not exists(select from public.daily_machine_status where machine_id=31014 and date='2000-01-01'
    and not running and revision=9 and updated_at='2000-01-01 14:29+00')
  or not exists(select from public.daily_machine_status where machine_id=31015 and date='2000-01-01'
    and not running and revision=1)
  or not exists(select from public.daily_machine_status where machine_id=31016 and date='2000-01-01'
    and running and revision=7)
  or not exists(select from public.daily_machine_status where machine_id=31017 and date='2000-01-01'
    and running and revision=2) then
    raise exception 'Evening reset did not preserve stopped, retired or post-cutoff updates.';
  end if;
  if not exists(select from public.machine_status_history where machine_id=31015 and status='running')
  or not exists(select from public.audit_logs where table_name='daily_machine_status'
    and before_row @> '{"machine_id":31013,"running":true}'
    and after_row @> '{"machine_id":31013,"running":false}' and actor is null) then
    raise exception 'Reset did not preserve machine status history and audit data.';
  end if;
end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub','a0130000-0000-4000-8000-000000000002',true);
select public.ukm_write_running(31013::smallint,'2000-01-01',true);
select public.ukm_write_running(31013::smallint,'2000-01-02',true);
select public.ukm_write_running(31014::smallint,'2000-01-02',true);
select public.ukm_write_running(31014::smallint,'2000-01-02',false);
select public.ukm_write_running(31017::smallint,'2000-01-01',false);
reset role;
select set_config('request.jwt.claim.sub','',true);

-- Place the Manager writes between the two slots (the RPC uses the real clock).
update public.daily_machine_status set updated_at='2000-01-01 16:00+00'
where machine_id=31013 and date='2000-01-01';
update public.daily_machine_status set updated_at='2000-01-02 02:25+00'
where machine_id in (31013,31014) and date='2000-01-02';

select public.ukm_reset_daily_machine_status('2000-01-01 14:30+00');
select public.ukm_reset_daily_machine_status('2000-01-02 02:30+00');
select public.ukm_reset_daily_machine_status('2000-01-02 02:30+00');
select public.ukm_reset_daily_machine_status('2000-01-02 14:30+00');

do $$
begin
  if not exists(select from public.daily_machine_status where machine_id=31013 and date='2000-01-01'
    and not running and revision=9)
  or not exists(select from public.daily_machine_status where machine_id=31013 and date='2000-01-02'
    and not running and revision=2)
  or not exists(select from public.daily_machine_status where machine_id=31014 and date='2000-01-02'
    and not running and revision=2 and updated_at='2000-01-02 02:25+00')
  or not exists(select from public.daily_machine_status where machine_id=31013 and date='1999-12-31'
    and running and revision=8) then
    raise exception 'Morning reset did not stop overnight statuses or preserve unrelated rows.';
  end if;
  if (select count(*) from public.ukm_events where reset_at between '2000-01-01 14:30+00' and '2000-01-02 14:30+00')<>3
  or not exists(select from public.ukm_events where reset_at='2000-01-01 14:30+00'
    and subject='{"time_label":"8:00 PM","count":2,"machines":["Reset A","Reset C"]}')
  or not exists(select from public.ukm_events where reset_at='2000-01-02 02:30+00'
    and subject='{"time_label":"8:00 AM","count":1,"machines":["Reset A"]}')
  or not exists(select from public.ukm_events where reset_at='2000-01-02 14:30+00'
    and subject='{"time_label":"8:00 PM","count":0,"machines":[]}') then
    raise exception 'Consolidated notices have incorrect counts, times, names or duplicates.';
  end if;
  if (select count(*) from pg_publication_tables where pubname='supabase_realtime' and schemaname='public'
    and tablename in ('daily_machine_status','ukm_events'))<>2 then
    raise exception 'Machine statuses or reset notices are missing from Realtime.';
  end if;
end $$;

-- The fixture profiles were created today. Backdate them to test inbox eligibility.
update public.profiles set created_at='1999-12-31 00:00+00'
where id in ('a0130000-0000-4000-8000-000000000001','a0130000-0000-4000-8000-000000000002');

set local role authenticated;
do $$
declare
  admin text := 'a0130000-0000-4000-8000-000000000001';
  manager text := 'a0130000-0000-4000-8000-000000000002';
  notice_id bigint;
begin
  perform set_config('request.jwt.claim.sub',manager,true);
  perform public.ukm_write_running(31013::smallint,'2000-01-02',true);
  if not exists(select from public.daily_machine_status where machine_id=31013 and date='2000-01-02'
    and running and revision=3) then
    raise exception 'Manual ON failed after the morning reset.';
  end if;
  select id into strict notice_id from public.ukm_events where reset_at='2000-01-02 02:30+00';
  perform public.ukm_mark_read(notice_id,null);
  if not exists(select from jsonb_array_elements(public.ukm_inbox()->'events') e
    where (e->>'id')::bigint=notice_id and e->'is_read'='true') then
    raise exception 'Manager could not receive and mark the reset notice read.';
  end if;
  perform set_config('request.jwt.claim.sub',admin,true);
  if not exists(select from jsonb_array_elements(public.ukm_inbox()->'events') e
    where (e->>'id')::bigint=notice_id and e->'is_read'='false') then
    raise exception 'Admin did not receive an independently unread reset notice.';
  end if;
  begin
    perform public.ukm_reset_daily_machine_status('2000-01-02 02:30+00');
    raise exception 'Staff can invoke the reset RPC.';
  exception when insufficient_privilege then null;
  end;
end $$;

rollback;
