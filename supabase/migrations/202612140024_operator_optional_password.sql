begin;

-- The legacy password_change_required column now records which credential
-- verifier to use. Initial credentials no longer restrict active Operators.
-- Keep it until a voluntary password change so existing accounts still log in.
create or replace function public.ukm_role_for_user() returns public.ukm_role
language sql stable security definer set search_path='' as $$
  select p.role from public.profiles p where p.id=auth.uid() and p.disabled_at is null
$$;

create or replace function public.ukm_profile() returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object('id',p.id,'full_name',p.full_name,'role',p.role,
    'email',u.email,'phone',p.phone,'mill_id','unique-knitting-mills',
    'details',o.details,'photo_path',o.photo_path,'login',o.login,
    'password_change_required',false)
  from public.profiles p join auth.users u on u.id=p.id
  left join public.ukm_operators o on o.id=p.id
  where p.id=auth.uid() and p.disabled_at is null
$$;

notify pgrst,'reload schema';
commit;
