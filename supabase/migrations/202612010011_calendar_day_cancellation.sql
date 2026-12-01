begin;

-- Holds a machine only while a transaction splits one of its bookings.
create table public.ukm_calendar_day_split (
  machine_id smallint primary key
);
alter table public.ukm_calendar_day_split enable row level security;
revoke all on public.ukm_calendar_day_split from public,anon,authenticated;

create or replace function public.ukm_schedule_event() returns trigger
language plpgsql security definer set search_path='' as $$
declare booking public.schedules; before_dates jsonb; after_dates jsonb; kind text;
begin
  booking := case when tg_op='DELETE' then old else new end;
  -- The booking writer emits the one cancellation after preserving the other dates.
  if exists(select from public.ukm_calendar_day_split s where s.machine_id=booking.machine_id)
  then return null; end if;
  if tg_op='UPDATE' and
    (old.machine_id,old.dia,old.start_date,old.end_date,old.remarks,old.job_id,old.party_id)
    is not distinct from
    (new.machine_id,new.dia,new.start_date,new.end_date,new.remarks,new.job_id,new.party_id)
  then return null; end if;
  if tg_op<>'INSERT' then before_dates := jsonb_build_array(old.start_date,old.end_date); end if;
  if tg_op<>'DELETE' then after_dates := jsonb_build_array(new.start_date,new.end_date); end if;
  kind := case when tg_op='INSERT' then 'created' when tg_op='DELETE' then 'cancelled'
    when before_dates is distinct from after_dates or old.machine_id is distinct from new.machine_id
    then 'rescheduled' else 'updated' end;
  perform public.ukm_emit_event('schedule',kind,jsonb_build_object(
    'id',booking.id,'dia',booking.dia,'remarks',booking.remarks,
    'machine',(select name from public.machines where id=booking.machine_id),
    'previous',before_dates,'current',after_dates));
  return null;
end $$;

create or replace function public.ukm_manage_booking(p_machine smallint,p_id uuid,p_version timestamptz,
    p_start date,p_end date,p_remarks text,p_cancel boolean) returns void
language plpgsql security definer set search_path='' as $$
declare booking public.schedules; diameter text; note text := coalesce(trim(p_remarks),'');
  today date := (clock_timestamp() at time zone 'Asia/Kolkata')::date;
begin
  if public.ukm_role_for_user() is null then raise exception 'Staff access is required.'; end if;
  select dia into diameter from public.machines where id=p_machine and removed_at is null for update;
  if not found then raise exception 'Machine is unavailable.'; end if;
  if p_id is not null then
    select * into booking from public.schedules where id=p_id and machine_id=p_machine for update;
    if not found or booking.updated_at is distinct from p_version then
      raise exception 'This booking changed in another session. Reload and try again.';
    end if;
    if booking.end_date<today then raise exception 'This booking has already ended.'; end if;
  end if;
  if p_cancel is true then
    if p_id is null then raise exception 'Select a booking to cancel.'; end if;
    if p_start=p_end and (p_start<today or p_start not between booking.start_date and booking.end_date) then
      raise exception 'The selected date is no longer available for cancellation.';
    end if;
    if p_start=p_end and booking.start_date<booking.end_date then
      insert into public.ukm_calendar_day_split(machine_id) values(p_machine);
      if p_start=booking.start_date then
        update public.schedules set start_date=p_start+1,
          updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond'),
          updated_by=auth.uid() where id=p_id;
      else
        update public.schedules set end_date=p_start-1,
          updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond'),
          updated_by=auth.uid() where id=p_id;
        if p_start<booking.end_date then
          insert into public.schedules(dia,start_date,end_date,machine_id,job_id,party_id,
              remarks,created_at,created_by)
            values(booking.dia,p_start+1,booking.end_date,p_machine,booking.job_id,
              booking.party_id,booking.remarks,booking.created_at,booking.created_by);
        end if;
      end if;
      delete from public.ukm_calendar_day_split where machine_id=p_machine;
      perform public.ukm_emit_event('schedule','cancelled',jsonb_build_object(
        'id',p_id,'dia',booking.dia,'remarks',booking.remarks,
        'machine',(select name from public.machines where id=p_machine),
        'previous',jsonb_build_array(p_start,p_start),'current',null));
      return;
    end if;
    delete from public.schedules where id=p_id;
    return;
  end if;
  if p_start is null or p_end is null or p_end<p_start or p_end-p_start>365
    or (p_start<today and p_start is distinct from booking.start_date) or p_end<today
    or length(note)>360 then raise exception 'Choose valid booking dates and remarks.'; end if;
  if p_id is null then
    if diameter is null then raise exception 'Assign a DIA to this machine before booking it.'; end if;
    insert into public.schedules(machine_id,dia,start_date,end_date,remarks)
      values(p_machine,diameter,p_start,p_end,note);
  else
    update public.schedules set start_date=p_start,end_date=p_end,remarks=note,
      updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond'),updated_by=auth.uid()
    where id=p_id and (start_date,end_date,remarks) is distinct from (p_start,p_end,note);
  end if;
exception when exclusion_violation then
  raise exception 'This machine already has a booking during the selected dates.';
end $$;

notify pgrst, 'reload schema';
commit;
