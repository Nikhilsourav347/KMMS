begin;

-- Admins receive new Manager jobs. The existing inbox and emitter share this
-- rule, so older deletion notices stay stored without appearing in the inbox.
create or replace function public.ukm_receives_notice(
  p_recipient public.ukm_role,p_category text,p_action text,p_actor_role public.ukm_role
) returns boolean
language sql immutable set search_path='' as $$
  select coalesce(
    (p_recipient='admin' and p_actor_role='manager'
      and p_category='job' and p_action='created')
    or (p_recipient='manager' and p_actor_role='admin'
      and p_category='schedule' and p_action in ('created','rescheduled','cancelled')),
    false
  )
$$;

commit;
