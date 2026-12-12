-- PostgreSQL must commit a new enum value before a subsequent migration uses it.
alter type public.ukm_role add value if not exists 'operator';
