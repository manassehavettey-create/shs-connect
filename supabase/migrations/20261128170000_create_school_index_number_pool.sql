begin;

alter table public.profiles
  add column if not exists academic_year text;

create table if not exists public.school_index_numbers (
  id uuid primary key default gen_random_uuid(),
  school_slug text not null references public.schools (slug) on delete cascade,
  index_number text not null,
  academic_year text not null,
  class_year text not null check (class_year in ('shs1', 'shs2', 'shs3')),
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'assigned', 'rejected', 'released')),
  assigned_to uuid references public.profiles (user_id) on delete set null,
  assigned_at timestamptz,
  approved_by uuid references public.profiles (user_id),
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists school_index_numbers_school_number_unique_idx
  on public.school_index_numbers (school_slug, lower(index_number));

alter table public.school_index_numbers enable row level security;
revoke all on public.school_index_numbers from public, anon, authenticated;
grant all on public.school_index_numbers to service_role;

create or replace function public.issue_school_index_number(
  p_school_slug text,
  p_class_year text,
  p_academic_year text default '2026/2027'
)
returns text
language plpgsql
volatile
security definer
set search_path = pg_catalog, public
as $$
declare
  v_row public.school_index_numbers%rowtype;
begin
  if p_class_year not in ('shs1', 'shs2', 'shs3') then
    raise exception 'A valid class year is required';
  end if;

  select *
  into v_row
  from public.school_index_numbers
  where school_slug = p_school_slug
    and class_year = p_class_year
    and academic_year = p_academic_year
    and status = 'approved'
  order by random()
  limit 1
  for update skip locked;

  if not found then
    return null;
  end if;

  update public.school_index_numbers
  set status = 'assigned',
      assigned_at = now(),
      updated_at = now()
  where id = v_row.id;

  return v_row.index_number;
end;
$$;

create or replace function public.release_school_index_number(
  p_school_slug text,
  p_index_number text
)
returns void
language sql
volatile
security definer
set search_path = pg_catalog, public
as $$
  update public.school_index_numbers
  set status = 'approved',
      assigned_to = null,
      assigned_at = null,
      updated_at = now()
  where school_slug = p_school_slug
    and lower(index_number) = lower(btrim(p_index_number))
    and status = 'assigned';
$$;

revoke all on function public.issue_school_index_number(text, text, text) from public, anon, authenticated;
revoke all on function public.release_school_index_number(text, text) from public, anon, authenticated;
grant execute on function public.issue_school_index_number(text, text, text) to service_role;
grant execute on function public.release_school_index_number(text, text) to service_role;

commit;
