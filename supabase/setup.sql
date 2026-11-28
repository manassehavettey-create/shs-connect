create extension if not exists pgcrypto with schema extensions;

create table if not exists public.schools (
  slug text primary key check (slug ~ '^[a-z0-9-]+$'),
  name text not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

alter table public.schools
  add column if not exists slug text,
  add column if not exists is_active boolean not null default true,
  add column if not exists code text,
  add column if not exists region text;

alter table public.schools
  alter column slug type text,
  alter column name type text,
  alter column code type text;

create unique index if not exists schools_slug_unique_idx
  on public.schools (slug);

do $$
declare
  v_id_type text;
  v_id_default text;
  v_id_identity text;
  v_max_id bigint;
begin
  select data_type, column_default, is_identity
  into v_id_type, v_id_default, v_id_identity
  from information_schema.columns
  where table_schema = 'public'
    and table_name = 'schools'
    and column_name = 'id';

  if found and v_id_default is null and v_id_identity = 'NO' then
    if v_id_type not in ('smallint', 'integer', 'bigint') then
      raise exception 'public.schools.id needs an integer type or an existing default';
    end if;

    create sequence if not exists public.shs_schools_id_seq;
    execute 'select coalesce(max(id), 0)::bigint from public.schools' into v_max_id;
    perform setval('public.shs_schools_id_seq', greatest(v_max_id, 1), v_max_id > 0);
    alter sequence public.shs_schools_id_seq owned by public.schools.id;
    alter table public.schools
      alter column id set default nextval('public.shs_schools_id_seq'::regclass);
  end if;
end;
$$;

insert into public.schools (slug, name, is_active, created_at, code, region)
values ('akraka', 'Akraka Academy', true, now(), 'akraka', 'Ghana')
on conflict (slug) do update
set name = excluded.name,
    is_active = true,
    code = excluded.code,
    region = excluded.region;

insert into public.schools (slug, name, is_active, created_at, code, region)
values ('accra-academy', 'Accra Academy', true, now(), 'accra-academy', 'Greater Accra')
on conflict (slug) do update
set name = excluded.name,
    is_active = true,
    code = excluded.code,
    region = excluded.region;

do $$
declare
  v_profile_columns integer;
  v_class_columns integer;
  v_class_id_type text;
  v_profile_incompatible boolean := false;
  v_archive_learning boolean := false;
  v_table text;
  v_legacy_table text;
  v_constraint_name text;
  v_index_name text;
  v_tables text[] := array[]::text[];
begin
  if to_regclass('public.profiles') is not null then
    select count(*)
    into v_profile_columns
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'profiles'
      and column_name in (
        'user_id',
        'school_slug',
        'role',
        'display_name',
        'student_id',
        'class_year',
        'email',
        'created_at'
      );

    v_profile_incompatible := v_profile_columns < 8;
  elsif to_regclass('public.profiles_legacy') is not null then
    v_archive_learning := true;
  end if;

  if to_regclass('public.classes') is not null then
    select data_type
    into v_class_id_type
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'classes'
      and column_name = 'id';

    select count(*)
    into v_class_columns
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'classes'
      and column_name in (
        'id',
        'school_slug',
        'class_year',
        'name',
        'section',
        'created_by',
        'created_at'
      );

    if v_class_id_type is distinct from 'uuid' or v_class_columns < 7 then
      v_archive_learning := true;
    end if;
  elsif to_regclass('public.classes_legacy') is not null then
    v_archive_learning := true;
  end if;

  if v_profile_incompatible then
    v_archive_learning := true;
    v_tables := array_append(v_tables, 'profiles');
  end if;

  if v_archive_learning then
    v_tables := v_tables || array[
      'classes',
      'class_members',
      'learning_materials',
      'announcements',
      'assignments',
      'assignment_submissions',
      'quizzes',
      'quiz_questions',
      'quiz_choices',
      'quiz_answer_keys',
      'quiz_attempts',
      'grade_entries',
      'attendance_requests',
      'class_questions',
      'class_answers'
    ];
  end if;

  foreach v_table in array v_tables loop
    if to_regclass(format('public.%I', v_table)) is not null then
      v_legacy_table := v_table || '_legacy';
      if to_regclass(format('public.%I', v_legacy_table)) is not null then
        raise exception 'Both public.% and public.% exist; preserve and inspect them before continuing',
          v_table, v_legacy_table;
      end if;

      execute format('alter table public.%I rename to %I', v_table, v_legacy_table);

      for v_constraint_name in
        select conname
        from pg_constraint
        where conrelid = to_regclass(format('public.%I', v_legacy_table))
      loop
        execute format(
          'alter table public.%I rename constraint %I to %I',
          v_legacy_table,
          v_constraint_name,
          left(v_legacy_table || '_' || v_constraint_name, 63)
        );
      end loop;

      for v_index_name in
        select index_class.relname
        from pg_index as index_info
        join pg_class as index_class on index_class.oid = index_info.indexrelid
        where index_info.indrelid = to_regclass(format('public.%I', v_legacy_table))
          and not exists (
            select 1
            from pg_constraint
            where conindid = index_info.indexrelid
          )
      loop
        execute format(
          'alter index public.%I rename to %I',
          v_index_name,
          left(v_legacy_table || '_' || v_index_name, 63)
        );
      end loop;

      execute format('alter table public.%I enable row level security', v_legacy_table);
      execute format('revoke all on table public.%I from anon, authenticated', v_legacy_table);
    end if;
  end loop;
end;
$$;

create table if not exists public.profiles (
  user_id uuid primary key references auth.users (id) on delete cascade,
  school_slug text not null references public.schools (slug),
  role text not null check (role in ('student', 'teacher', 'school_admin')),
  display_name text not null,
  student_id text,
  index_number text,
  class_year text,
  academic_year text,
  email text,
  parent_phone text,
  created_at timestamptz not null default now(),
  constraint profiles_student_fields check (
    (
      role = 'student'
      and student_id is not null
      and index_number is not null
      and class_year in ('shs1', 'shs2', 'shs3')
      and email is not null
      and parent_phone is not null
    )
    or (
      role = 'teacher'
      and student_id is null
      and index_number is null
      and class_year is null
      and email is not null
      and parent_phone is null
    )
    or (
      role = 'school_admin'
      and student_id is null
      and index_number is null
      and class_year is null
      and email is not null
      and parent_phone is null
    )
  )
);

alter table public.profiles
  add column if not exists index_number text,
  add column if not exists parent_phone text,
  add column if not exists academic_year text;

alter table public.profiles
  drop constraint if exists profiles_student_fields;

alter table public.profiles
  add constraint profiles_student_fields check (
    (
      role = 'student'
      and student_id is not null
      and index_number is not null
      and class_year in ('shs1', 'shs2', 'shs3')
      and email is not null
      and parent_phone is not null
    )
    or (
      role = 'teacher'
      and student_id is null
      and index_number is null
      and class_year is null
      and email is not null
      and parent_phone is null
    )
    or (
      role = 'school_admin'
      and student_id is null
      and index_number is null
      and class_year is null
      and email is not null
      and parent_phone is null
    )
  ) not valid;

create unique index if not exists profiles_index_number_unique_idx
  on public.profiles (index_number)
  where index_number is not null;

create unique index if not exists profiles_school_student_id_unique_idx
  on public.profiles (school_slug, lower(student_id))
  where role = 'student' and student_id is not null;

create sequence if not exists public.shs_student_index_number_seq;

revoke all on sequence public.shs_student_index_number_seq from public, anon, authenticated;
grant usage, select on sequence public.shs_student_index_number_seq to service_role;

create or replace function public.issue_student_index_number()
returns text
language sql
volatile
security definer
set search_path = pg_catalog, public
as $$
  select 'SHS-' || lpad(nextval('public.shs_student_index_number_seq'::regclass)::text, 8, '0');
$$;

revoke all on function public.issue_student_index_number() from public, anon, authenticated;
grant execute on function public.issue_student_index_number() to service_role;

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

create table if not exists public.registration_codes (
  id uuid primary key default gen_random_uuid(),
  code_hash text not null unique check (length(code_hash) = 64),
  school_slug text not null references public.schools (slug),
  role text not null check (role in ('student', 'teacher', 'school_admin')),
  identity_normalized text not null,
  class_year text,
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default now(),
  constraint registration_code_role_fields check (
    (role = 'student' and class_year in ('shs1', 'shs2', 'shs3'))
    or (role in ('teacher', 'school_admin') and class_year is null)
  )
);

alter table public.profiles
  drop constraint if exists profiles_role_check;

alter table public.profiles
  add constraint profiles_role_check
  check (role in ('student', 'teacher', 'school_admin'));

alter table public.registration_codes
  drop constraint if exists registration_codes_role_check;

alter table public.registration_codes
  add constraint registration_codes_role_check
  check (role in ('student', 'teacher', 'school_admin'));

alter table public.registration_codes
  drop constraint if exists registration_code_role_fields;

alter table public.registration_codes
  add constraint registration_code_role_fields check (
    (role = 'student' and class_year in ('shs1', 'shs2', 'shs3'))
    or (role in ('teacher', 'school_admin') and class_year is null)
  );

create table if not exists public.school_admins (
  user_id uuid not null references auth.users (id) on delete cascade,
  school_slug text not null references public.schools (slug) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, school_slug)
);

create table if not exists public.student_rosters (
  id uuid primary key default gen_random_uuid(),
  school_slug text not null references public.schools (slug) on delete cascade,
  student_number text not null,
  full_name text not null,
  class_year text not null check (class_year in ('shs1', 'shs2', 'shs3')),
  registration_code_hash text,
  status text not null default 'verified' check (status in ('pending', 'verified', 'rejected')),
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.school_admin_requests (
  id uuid primary key default gen_random_uuid(),
  school_slug text not null references public.schools (slug) on delete cascade,
  full_name text not null,
  email text not null,
  phone text,
  role_requested text not null default 'school_admin' check (role_requested = 'school_admin'),
  message text,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  reviewed_by uuid references auth.users (id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create unique index if not exists student_rosters_school_number_unique_idx
  on public.student_rosters (school_slug, lower(student_number));

alter table public.student_rosters
  add column if not exists registration_code_hash text;

create unique index if not exists student_rosters_code_hash_unique_idx
  on public.student_rosters (registration_code_hash)
  where registration_code_hash is not null;

alter table public.schools enable row level security;
alter table public.profiles enable row level security;
alter table public.registration_codes enable row level security;
alter table public.school_admins enable row level security;
alter table public.student_rosters enable row level security;
alter table public.school_index_numbers enable row level security;
alter table public.school_admin_requests enable row level security;

revoke all on public.schools from anon, authenticated;
grant select on public.schools to anon, authenticated;
grant all on public.schools to service_role;

drop policy if exists "Active schools are visible" on public.schools;
create policy "Active schools are visible"
  on public.schools for select
  to anon, authenticated
  using (is_active);

revoke all on public.profiles from anon, authenticated;
grant select on public.profiles to authenticated;
grant all on public.profiles to service_role;

drop policy if exists "Users can read their own profile" on public.profiles;
create policy "Users can read their own profile"
  on public.profiles for select
  to authenticated
  using (user_id = (select auth.uid()));

revoke all on public.registration_codes from anon, authenticated;
grant all on public.registration_codes to service_role;
revoke all on public.school_admins from public, anon, authenticated;
grant all on public.school_admins to service_role;
revoke all on public.student_rosters from public, anon, authenticated;
grant all on public.student_rosters to service_role;
revoke all on public.school_index_numbers from public, anon, authenticated;
grant all on public.school_index_numbers to service_role;
revoke all on public.school_admin_requests from public, anon, authenticated;
grant all on public.school_admin_requests to service_role;

create or replace function public.issue_registration_code(
  p_school_slug text,
  p_role text,
  p_identity text,
  p_class_year text default null
)
returns text
language plpgsql
security definer
set search_path = pg_catalog, public, extensions, pg_temp
as $$
declare
  v_code text := upper(encode(extensions.gen_random_bytes(24), 'hex'));
begin
  if p_role not in ('student', 'teacher', 'school_admin') then
    raise exception 'Invalid account role';
  end if;

  if not exists (
    select 1
    from public.schools
    where slug = p_school_slug and is_active
  ) then
    raise exception 'Unknown or inactive school';
  end if;

  if p_identity is null or length(btrim(p_identity)) = 0 then
    raise exception 'An account identifier is required';
  end if;

  if p_role = 'student' and p_class_year not in ('shs1', 'shs2', 'shs3') then
    raise exception 'A valid class year is required for students';
  end if;

  if p_role in ('teacher', 'school_admin') and p_class_year is not null then
    raise exception 'Staff accounts cannot be assigned a student class year';
  end if;

  update public.registration_codes
  set used_at = now()
  where school_slug = p_school_slug
    and role = p_role
    and identity_normalized = lower(btrim(p_identity))
    and used_at is null
    and expires_at > now();

  insert into public.registration_codes (
    code_hash,
    school_slug,
    role,
    identity_normalized,
    class_year,
    expires_at
  )
  values (
    encode(extensions.digest(v_code, 'sha256'), 'hex'),
    p_school_slug,
    p_role,
    lower(btrim(p_identity)),
    p_class_year,
    now() + interval '365 days'
  );

  return v_code;
end;
$$;

create or replace function public.issue_fixed_registration_code(
  p_school_slug text,
  p_role text,
  p_identity text,
  p_class_year text,
  p_code text
)
returns text
language plpgsql
security definer
set search_path = pg_catalog, public, extensions, pg_temp
as $$
declare
  v_code text := upper(btrim(p_code));
  v_code_hash text;
begin
  if p_role != 'student' then
    raise exception 'Fixed form codes are only supported for students';
  end if;
  if v_code !~ '^[A-Za-z0-9_-]{6,48}$' then
    raise exception 'The fixed form code is invalid';
  end if;
  if not exists (
    select 1
    from public.schools
    where slug = p_school_slug and is_active
  ) then
    raise exception 'Unknown or inactive school';
  end if;
  if p_identity is null or length(btrim(p_identity)) = 0
     or p_class_year not in ('shs1', 'shs2', 'shs3') then
    raise exception 'Student number and class year are required';
  end if;

  v_code_hash := encode(extensions.digest(v_code, 'sha256'), 'hex');

  update public.registration_codes
  set used_at = now()
  where code_hash = v_code_hash
     or (
       school_slug = p_school_slug
       and role = p_role
       and identity_normalized = lower(btrim(p_identity))
       and used_at is null
       and expires_at > now()
     );

  insert into public.registration_codes (
    code_hash,
    school_slug,
    role,
    identity_normalized,
    class_year,
    expires_at
  )
  values (
    v_code_hash,
    p_school_slug,
    p_role,
    lower(btrim(p_identity)),
    p_class_year,
    now() + interval '14 days'
  )
  on conflict (code_hash) do update
  set school_slug = excluded.school_slug,
      role = excluded.role,
      identity_normalized = excluded.identity_normalized,
      class_year = excluded.class_year,
      expires_at = excluded.expires_at,
      used_at = null;

  return v_code;
end;
$$;

create or replace function public.consume_registration_code(
  p_code_hash text,
  p_school_slug text,
  p_role text,
  p_identity text,
  p_class_year text
)
returns table (issued_class_year text)
language sql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
  update public.registration_codes as code
  set used_at = now()
  where code.code_hash = p_code_hash
    and code.school_slug = p_school_slug
    and code.role = p_role
    and code.identity_normalized = lower(btrim(p_identity))
    and code.class_year is not distinct from p_class_year
    and code.used_at is null
    and code.expires_at > now()
    and exists (
      select 1
      from public.schools as school
      where school.slug = code.school_slug and school.is_active
    )
    and exists (
      select 1
      from public.student_rosters as roster
      where roster.school_slug = code.school_slug
        and lower(roster.student_number) = code.identity_normalized
        and roster.class_year is not distinct from code.class_year
        and roster.status = 'verified'
        and roster.registration_code_hash = code.code_hash
    )
  returning code.class_year;
$$;

create or replace function public.release_registration_code(p_code_hash text)
returns void
language sql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
  update public.registration_codes
  set used_at = null
  where code_hash = p_code_hash
    and used_at > now() - interval '10 minutes';
$$;

revoke all on function public.issue_registration_code(text, text, text, text) from public, anon, authenticated;
revoke all on function public.issue_fixed_registration_code(text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.consume_registration_code(text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.release_registration_code(text) from public, anon, authenticated;
grant execute on function public.issue_registration_code(text, text, text, text) to service_role;
grant execute on function public.issue_fixed_registration_code(text, text, text, text, text) to service_role;
grant execute on function public.consume_registration_code(text, text, text, text, text) to service_role;
grant execute on function public.release_registration_code(text) to service_role;

create unique index if not exists profiles_user_school_unique_idx
  on public.profiles (user_id, school_slug);

create table if not exists public.classes (
  id uuid primary key default gen_random_uuid(),
  school_slug text not null references public.schools (slug) on delete cascade,
  class_year text not null check (class_year in ('shs1', 'shs2', 'shs3')),
  name text not null,
  section text not null default 'A',
  created_by uuid not null references public.profiles (user_id),
  created_at timestamptz not null default now(),
  constraint classes_id_school_unique unique (id, school_slug),
  constraint classes_name_unique unique (school_slug, class_year, name, section)
);

create table if not exists public.class_members (
  class_id uuid not null,
  school_slug text not null,
  student_user_id uuid not null,
  added_by uuid references public.profiles (user_id),
  created_at timestamptz not null default now(),
  primary key (class_id, student_user_id),
  foreign key (class_id, school_slug)
    references public.classes (id, school_slug) on delete cascade,
  foreign key (student_user_id, school_slug)
    references public.profiles (user_id, school_slug) on delete cascade
);

create table if not exists public.learning_materials (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null,
  school_slug text not null,
  created_by uuid not null references public.profiles (user_id),
  title text not null,
  subject text not null,
  description text,
  material_type text not null check (material_type in ('slides', 'document', 'video', 'link')),
  file_path text,
  external_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (class_id, school_slug)
    references public.classes (id, school_slug) on delete cascade,
  check (file_path is not null or external_url is not null)
);

create table if not exists public.announcements (
  id uuid primary key default gen_random_uuid(),
  school_slug text not null references public.schools (slug) on delete cascade,
  class_id uuid,
  created_by uuid not null references public.profiles (user_id),
  title text not null,
  body text not null,
  created_at timestamptz not null default now(),
  foreign key (class_id, school_slug)
    references public.classes (id, school_slug) on delete cascade
);

create table if not exists public.assignments (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null,
  school_slug text not null,
  created_by uuid not null references public.profiles (user_id),
  title text not null,
  subject text not null,
  instructions text not null,
  attachment_path text,
  due_at timestamptz,
  is_published boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (class_id, school_slug)
    references public.classes (id, school_slug) on delete cascade,
  unique (id, class_id, school_slug)
);

create table if not exists public.assignment_submissions (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null,
  class_id uuid not null,
  school_slug text not null,
  student_user_id uuid not null,
  answer_text text,
  attachment_path text,
  submitted_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (assignment_id, class_id, school_slug)
    references public.assignments (id, class_id, school_slug) on delete cascade,
  foreign key (student_user_id, school_slug)
    references public.profiles (user_id, school_slug) on delete cascade,
  unique (assignment_id, student_user_id)
);

create table if not exists public.quizzes (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null,
  school_slug text not null,
  created_by uuid not null references public.profiles (user_id),
  title text not null,
  subject text not null,
  instructions text,
  available_at timestamptz,
  due_at timestamptz,
  duration_minutes integer check (duration_minutes is null or duration_minutes > 0),
  is_published boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (class_id, school_slug)
    references public.classes (id, school_slug) on delete cascade,
  unique (id, class_id, school_slug)
);

create table if not exists public.quiz_questions (
  id uuid primary key default gen_random_uuid(),
  quiz_id uuid not null,
  class_id uuid not null,
  school_slug text not null,
  prompt text not null,
  question_type text not null check (question_type in ('multiple_choice', 'short_answer')),
  points numeric(7, 2) not null default 1 check (points > 0),
  position integer not null check (position > 0),
  created_at timestamptz not null default now(),
  foreign key (quiz_id, class_id, school_slug)
    references public.quizzes (id, class_id, school_slug) on delete cascade,
  unique (id, class_id, school_slug)
);

create table if not exists public.quiz_choices (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.quiz_questions (id) on delete cascade,
  choice_text text not null,
  position integer not null check (position > 0),
  created_at timestamptz not null default now(),
  unique (id, question_id),
  unique (question_id, position)
);

create table if not exists public.quiz_answer_keys (
  question_id uuid primary key references public.quiz_questions (id) on delete cascade,
  correct_choice_id uuid,
  accepted_answer text,
  created_at timestamptz not null default now(),
  foreign key (correct_choice_id, question_id)
    references public.quiz_choices (id, question_id) on delete cascade,
  check ((correct_choice_id is not null) <> (accepted_answer is not null))
);

create table if not exists public.quiz_attempts (
  id uuid primary key default gen_random_uuid(),
  quiz_id uuid not null,
  class_id uuid not null,
  school_slug text not null,
  student_user_id uuid not null,
  attempt_no integer not null default 1 check (attempt_no > 0),
  answers jsonb not null default '{}'::jsonb check (jsonb_typeof(answers) = 'object'),
  started_at timestamptz not null default now(),
  submitted_at timestamptz,
  foreign key (quiz_id, class_id, school_slug)
    references public.quizzes (id, class_id, school_slug) on delete cascade,
  foreign key (student_user_id, school_slug)
    references public.profiles (user_id, school_slug) on delete cascade,
  unique (id, class_id, school_slug),
  unique (quiz_id, student_user_id, attempt_no)
);

create table if not exists public.grade_entries (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null,
  school_slug text not null,
  student_user_id uuid not null,
  graded_by uuid not null references public.profiles (user_id),
  assessment_type text not null check (
    assessment_type in ('assignment', 'quiz', 'test', 'exam', 'project', 'other')
  ),
  assessment_title text not null,
  assignment_id uuid,
  quiz_attempt_id uuid,
  score numeric(7, 2) not null check (score >= 0),
  max_score numeric(7, 2) not null check (max_score > 0 and score <= max_score),
  term text,
  feedback text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (class_id, school_slug)
    references public.classes (id, school_slug) on delete cascade,
  foreign key (student_user_id, school_slug)
    references public.profiles (user_id, school_slug) on delete cascade,
  foreign key (assignment_id, class_id, school_slug)
    references public.assignments (id, class_id, school_slug) on delete restrict,
  foreign key (quiz_attempt_id, class_id, school_slug)
    references public.quiz_attempts (id, class_id, school_slug) on delete restrict,
  check (assignment_id is null or assessment_type = 'assignment'),
  check (quiz_attempt_id is null or assessment_type = 'quiz'),
  check (assignment_id is null or quiz_attempt_id is null)
);

create table if not exists public.attendance_requests (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null,
  school_slug text not null,
  student_user_id uuid not null,
  attendance_date date not null,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected')),
  note text,
  submitted_at timestamptz not null default now(),
  reviewed_by uuid references public.profiles (user_id),
  reviewed_at timestamptz,
  foreign key (class_id, school_slug)
    references public.classes (id, school_slug) on delete cascade,
  foreign key (student_user_id, school_slug)
    references public.profiles (user_id, school_slug) on delete cascade,
  unique (class_id, student_user_id, attendance_date)
);

create table if not exists public.class_questions (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null,
  school_slug text not null,
  asked_by uuid not null references public.profiles (user_id),
  title text not null,
  body text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (class_id, school_slug)
    references public.classes (id, school_slug) on delete cascade,
  unique (id, class_id, school_slug)
);

create table if not exists public.class_answers (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.class_questions (id) on delete cascade,
  class_id uuid not null,
  school_slug text not null,
  answered_by uuid not null references public.profiles (user_id),
  body text not null,
  created_at timestamptz not null default now(),
  foreign key (question_id, class_id, school_slug)
    references public.class_questions (id, class_id, school_slug) on delete cascade
);

create index if not exists class_members_student_idx
  on public.class_members (student_user_id, school_slug);
create index if not exists learning_materials_class_created_idx
  on public.learning_materials (class_id, created_at desc);
create index if not exists announcements_school_created_idx
  on public.announcements (school_slug, created_at desc);
create index if not exists assignments_class_due_idx
  on public.assignments (class_id, due_at);
create index if not exists assignment_submissions_student_idx
  on public.assignment_submissions (student_user_id, submitted_at desc);
create index if not exists quiz_questions_quiz_position_idx
  on public.quiz_questions (quiz_id, position);
create index if not exists quiz_attempts_student_idx
  on public.quiz_attempts (student_user_id, started_at desc);
create index if not exists grade_entries_student_idx
  on public.grade_entries (student_user_id, created_at desc);
create index if not exists class_questions_class_created_idx
  on public.class_questions (class_id, created_at desc);
create index if not exists class_answers_question_created_idx
  on public.class_answers (question_id, created_at);

create or replace function public.is_school_member(p_school_slug text)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $$
  select exists (
    select 1
    from public.profiles
    where user_id = (select auth.uid())
      and school_slug = p_school_slug
  );
$$;

create or replace function public.is_school_teacher(p_school_slug text)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $$
  select exists (
    select 1
    from public.profiles
    where user_id = (select auth.uid())
      and school_slug = p_school_slug
      and role = 'teacher'
  );
$$;

create or replace function public.is_class_teacher(p_class_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $$
  select exists (
    select 1
    from public.classes c
    join public.profiles p on p.user_id = c.created_by
    where c.id = p_class_id
      and c.created_by = (select auth.uid())
      and p.role = 'teacher'
      and p.school_slug = c.school_slug
  );
$$;

create or replace function public.is_class_student(p_class_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $$
  select exists (
    select 1
    from public.class_members m
    join public.profiles p on p.user_id = m.student_user_id
    where m.class_id = p_class_id
      and m.student_user_id = (select auth.uid())
      and p.role = 'student'
      and p.school_slug = m.school_slug
  );
$$;

create or replace function public.can_access_class(p_class_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, pg_temp
as $$
  select public.is_class_teacher(p_class_id)
      or public.is_class_student(p_class_id);
$$;

create or replace function public.validate_class_member()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
declare
  v_role text;
  v_student_school text;
  v_student_year text;
  v_class_year text;
begin
  select p.role, p.school_slug, p.class_year, c.class_year
  into v_role, v_student_school, v_student_year, v_class_year
  from public.profiles p
  join public.classes c on c.id = new.class_id
  where p.user_id = new.student_user_id;

  if not found then
    raise exception 'The student or class does not exist';
  end if;

  if v_role <> 'student'
    or v_student_school <> new.school_slug
    or v_student_year <> v_class_year then
    raise exception 'Students can only be added to a matching class in their school';
  end if;

  return new;
end;
$$;

drop trigger if exists validate_class_member_before_write on public.class_members;
create trigger validate_class_member_before_write
  before insert or update on public.class_members
  for each row execute function public.validate_class_member();

create or replace function public.validate_grade_student()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
begin
  if not exists (
    select 1
    from public.class_members m
    where m.class_id = new.class_id
      and m.school_slug = new.school_slug
      and m.student_user_id = new.student_user_id
  ) then
    raise exception 'Grades can only be entered for a student in this class';
  end if;

  return new;
end;
$$;

drop trigger if exists validate_grade_student_before_write on public.grade_entries;
create trigger validate_grade_student_before_write
  before insert or update on public.grade_entries
  for each row execute function public.validate_grade_student();

create or replace function public.validate_attendance_request()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, public
as $$
begin
  if not exists (
    select 1
    from public.class_members m
    where m.class_id = new.class_id
      and m.school_slug = new.school_slug
      and m.student_user_id = new.student_user_id
  ) then
    raise exception 'Student is not enrolled in this class';
  end if;
  if new.attendance_date > (now() at time zone 'Africa/Accra')::date then
    raise exception 'Attendance cannot be submitted for a future date';
  end if;
  return new;
end;
$$;

drop trigger if exists validate_attendance_request_before_write on public.attendance_requests;
create trigger validate_attendance_request_before_write
  before insert or update on public.attendance_requests
  for each row execute function public.validate_attendance_request();

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = pg_catalog, public, pg_temp
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists set_learning_materials_updated_at on public.learning_materials;
create trigger set_learning_materials_updated_at
  before update on public.learning_materials
  for each row execute function public.set_updated_at();
drop trigger if exists set_assignments_updated_at on public.assignments;
create trigger set_assignments_updated_at
  before update on public.assignments
  for each row execute function public.set_updated_at();
drop trigger if exists set_assignment_submissions_updated_at on public.assignment_submissions;
create trigger set_assignment_submissions_updated_at
  before update on public.assignment_submissions
  for each row execute function public.set_updated_at();
drop trigger if exists set_quizzes_updated_at on public.quizzes;
create trigger set_quizzes_updated_at
  before update on public.quizzes
  for each row execute function public.set_updated_at();
drop trigger if exists set_grade_entries_updated_at on public.grade_entries;
create trigger set_grade_entries_updated_at
  before update on public.grade_entries
  for each row execute function public.set_updated_at();
drop trigger if exists set_class_questions_updated_at on public.class_questions;
create trigger set_class_questions_updated_at
  before update on public.class_questions
  for each row execute function public.set_updated_at();

revoke all on function public.is_school_member(text) from public, anon;
revoke all on function public.is_school_teacher(text) from public, anon;
revoke all on function public.is_class_teacher(uuid) from public, anon;
revoke all on function public.is_class_student(uuid) from public, anon;
revoke all on function public.can_access_class(uuid) from public, anon;
revoke all on function public.validate_class_member() from public, anon, authenticated;
revoke all on function public.validate_grade_student() from public, anon, authenticated;
revoke all on function public.set_updated_at() from public, anon, authenticated;
grant execute on function public.is_school_member(text) to authenticated;
grant execute on function public.is_school_teacher(text) to authenticated;
grant execute on function public.is_class_teacher(uuid) to authenticated;
grant execute on function public.is_class_student(uuid) to authenticated;
grant execute on function public.can_access_class(uuid) to authenticated;

alter table public.classes enable row level security;
alter table public.class_members enable row level security;
alter table public.learning_materials enable row level security;
alter table public.announcements enable row level security;
alter table public.assignments enable row level security;
alter table public.assignment_submissions enable row level security;
alter table public.quizzes enable row level security;
alter table public.quiz_questions enable row level security;
alter table public.quiz_choices enable row level security;
alter table public.quiz_answer_keys enable row level security;
alter table public.quiz_attempts enable row level security;
alter table public.grade_entries enable row level security;
alter table public.attendance_requests enable row level security;
alter table public.class_questions enable row level security;
alter table public.class_answers enable row level security;

revoke all on public.classes, public.class_members, public.learning_materials,
  public.announcements, public.assignments, public.assignment_submissions,
  public.quizzes, public.quiz_questions, public.quiz_choices,
  public.quiz_answer_keys, public.quiz_attempts, public.grade_entries,
  public.attendance_requests, public.class_questions, public.class_answers from anon, authenticated;
grant select, insert, update, delete on public.classes, public.class_members,
  public.learning_materials, public.announcements, public.assignments,
  public.assignment_submissions, public.quizzes, public.quiz_questions,
  public.quiz_choices, public.quiz_answer_keys, public.quiz_attempts,
  public.grade_entries,   public.attendance_requests, public.class_questions, public.class_answers to authenticated;
grant all on public.classes, public.class_members, public.learning_materials,
  public.announcements, public.assignments, public.assignment_submissions,
  public.quizzes, public.quiz_questions, public.quiz_choices,
  public.quiz_answer_keys, public.quiz_attempts, public.grade_entries,
  public.attendance_requests, public.class_questions, public.class_answers to service_role;

drop policy if exists "Class members can read their classes" on public.classes;
create policy "Class members can read their classes"
  on public.classes for select to authenticated
  using (public.can_access_class(id));
drop policy if exists "Teachers can create their classes" on public.classes;
create policy "Teachers can create their classes"
  on public.classes for insert to authenticated
  with check (created_by = (select auth.uid()) and public.is_school_teacher(school_slug));
drop policy if exists "Teachers can update their classes" on public.classes;
create policy "Teachers can update their classes"
  on public.classes for update to authenticated
  using (public.is_class_teacher(id))
  with check (created_by = (select auth.uid()) and public.is_school_teacher(school_slug));
drop policy if exists "Teachers can delete their classes" on public.classes;
create policy "Teachers can delete their classes"
  on public.classes for delete to authenticated
  using (public.is_class_teacher(id));

drop policy if exists "Students and class teachers can read membership" on public.class_members;
create policy "Students and class teachers can read membership"
  on public.class_members for select to authenticated
  using (student_user_id = (select auth.uid()) or public.is_class_teacher(class_id));
drop policy if exists "Class teachers can add members" on public.class_members;
create policy "Class teachers can add members"
  on public.class_members for insert to authenticated
  with check (public.is_class_teacher(class_id) and added_by = (select auth.uid()));
drop policy if exists "Class teachers can remove members" on public.class_members;
create policy "Class teachers can remove members"
  on public.class_members for delete to authenticated
  using (public.is_class_teacher(class_id));

drop policy if exists "Class members can read learning materials" on public.learning_materials;
create policy "Class members can read learning materials"
  on public.learning_materials for select to authenticated
  using (public.can_access_class(class_id));
drop policy if exists "Class teachers can add learning materials" on public.learning_materials;
create policy "Class teachers can add learning materials"
  on public.learning_materials for insert to authenticated
  with check (public.is_class_teacher(class_id) and created_by = (select auth.uid()));
drop policy if exists "Class teachers can update learning materials" on public.learning_materials;
create policy "Class teachers can update learning materials"
  on public.learning_materials for update to authenticated
  using (public.is_class_teacher(class_id))
  with check (public.is_class_teacher(class_id) and created_by = (select auth.uid()));
drop policy if exists "Class teachers can delete learning materials" on public.learning_materials;
create policy "Class teachers can delete learning materials"
  on public.learning_materials for delete to authenticated
  using (public.is_class_teacher(class_id));

drop policy if exists "School members can read their announcements" on public.announcements;
create policy "School members can read their announcements"
  on public.announcements for select to authenticated
  using (
    public.is_school_member(school_slug)
    and (class_id is null or public.can_access_class(class_id))
  );
drop policy if exists "School teachers can post announcements" on public.announcements;
create policy "School teachers can post announcements"
  on public.announcements for insert to authenticated
  with check (
    created_by = (select auth.uid())
    and public.is_school_teacher(school_slug)
    and (class_id is null or public.is_class_teacher(class_id))
  );
drop policy if exists "Announcement authors can update their posts" on public.announcements;
create policy "Announcement authors can update their posts"
  on public.announcements for update to authenticated
  using (
    created_by = (select auth.uid())
    and public.is_school_teacher(school_slug)
    and (class_id is null or public.is_class_teacher(class_id))
  )
  with check (
    created_by = (select auth.uid())
    and public.is_school_teacher(school_slug)
    and (class_id is null or public.is_class_teacher(class_id))
  );
drop policy if exists "Announcement authors can delete their posts" on public.announcements;
create policy "Announcement authors can delete their posts"
  on public.announcements for delete to authenticated
  using (
    created_by = (select auth.uid())
    and public.is_school_teacher(school_slug)
    and (class_id is null or public.is_class_teacher(class_id))
  );

drop policy if exists "Class members can read published assignments" on public.assignments;
create policy "Class members can read published assignments"
  on public.assignments for select to authenticated
  using (public.is_class_teacher(class_id) or (is_published and public.is_class_student(class_id)));
drop policy if exists "Class teachers can create assignments" on public.assignments;
create policy "Class teachers can create assignments"
  on public.assignments for insert to authenticated
  with check (public.is_class_teacher(class_id) and created_by = (select auth.uid()));
drop policy if exists "Class teachers can update assignments" on public.assignments;
create policy "Class teachers can update assignments"
  on public.assignments for update to authenticated
  using (public.is_class_teacher(class_id))
  with check (public.is_class_teacher(class_id) and created_by = (select auth.uid()));
drop policy if exists "Class teachers can delete assignments" on public.assignments;
create policy "Class teachers can delete assignments"
  on public.assignments for delete to authenticated
  using (public.is_class_teacher(class_id));

drop policy if exists "Students and class teachers can read submissions" on public.assignment_submissions;
create policy "Students and class teachers can read submissions"
  on public.assignment_submissions for select to authenticated
  using (
    student_user_id = (select auth.uid())
    or public.is_class_teacher(class_id)
  );
drop policy if exists "Students can submit their own work" on public.assignment_submissions;
create policy "Students can submit their own work"
  on public.assignment_submissions for insert to authenticated
  with check (
    student_user_id = (select auth.uid())
    and public.is_class_student(class_id)
    and exists (
      select 1 from public.assignments a
      where a.id = assignment_submissions.assignment_id
        and a.class_id = assignment_submissions.class_id
        and a.is_published
    )
  );
drop policy if exists "Students can update their own submissions" on public.assignment_submissions;
create policy "Students can update their own submissions"
  on public.assignment_submissions for update to authenticated
  using (student_user_id = (select auth.uid()) and public.is_class_student(class_id))
  with check (student_user_id = (select auth.uid()) and public.is_class_student(class_id));

drop policy if exists "Class members can read quizzes" on public.quizzes;
create policy "Class members can read quizzes"
  on public.quizzes for select to authenticated
  using (
    public.is_class_teacher(class_id)
    or (
      is_published
      and public.is_class_student(class_id)
      and (available_at is null or available_at <= now())
    )
  );
drop policy if exists "Class teachers can create quizzes" on public.quizzes;
create policy "Class teachers can create quizzes"
  on public.quizzes for insert to authenticated
  with check (public.is_class_teacher(class_id) and created_by = (select auth.uid()));
drop policy if exists "Class teachers can update quizzes" on public.quizzes;
create policy "Class teachers can update quizzes"
  on public.quizzes for update to authenticated
  using (public.is_class_teacher(class_id))
  with check (public.is_class_teacher(class_id) and created_by = (select auth.uid()));
drop policy if exists "Class teachers can delete quizzes" on public.quizzes;
create policy "Class teachers can delete quizzes"
  on public.quizzes for delete to authenticated
  using (public.is_class_teacher(class_id));

drop policy if exists "Class members can read quiz questions" on public.quiz_questions;
create policy "Class members can read quiz questions"
  on public.quiz_questions for select to authenticated
  using (
    public.is_class_teacher(class_id)
    or (
      public.is_class_student(class_id)
      and exists (
        select 1 from public.quizzes q
        where q.id = quiz_id and q.is_published
          and (q.available_at is null or q.available_at <= now())
      )
    )
  );
drop policy if exists "Class teachers can manage quiz questions" on public.quiz_questions;
create policy "Class teachers can manage quiz questions"
  on public.quiz_questions for all to authenticated
  using (public.is_class_teacher(class_id))
  with check (public.is_class_teacher(class_id));

drop policy if exists "Class members can read quiz choices" on public.quiz_choices;
create policy "Class members can read quiz choices"
  on public.quiz_choices for select to authenticated
  using (
    exists (
      select 1
      from public.quiz_questions question
      join public.quizzes quiz on quiz.id = question.quiz_id
      where question.id = question_id
        and (
          public.is_class_teacher(question.class_id)
          or (
            public.is_class_student(question.class_id)
            and quiz.is_published
            and (quiz.available_at is null or quiz.available_at <= now())
          )
        )
    )
  );
drop policy if exists "Class teachers can manage quiz choices" on public.quiz_choices;
create policy "Class teachers can manage quiz choices"
  on public.quiz_choices for all to authenticated
  using (
    exists (
      select 1 from public.quiz_questions question
      where question.id = question_id and public.is_class_teacher(question.class_id)
    )
  )
  with check (
    exists (
      select 1 from public.quiz_questions question
      where question.id = question_id and public.is_class_teacher(question.class_id)
    )
  );

drop policy if exists "Only class teachers can read quiz answer keys" on public.quiz_answer_keys;
create policy "Only class teachers can read quiz answer keys"
  on public.quiz_answer_keys for select to authenticated
  using (
    exists (
      select 1 from public.quiz_questions question
      where question.id = question_id and public.is_class_teacher(question.class_id)
    )
  );
drop policy if exists "Class teachers can manage quiz answer keys" on public.quiz_answer_keys;
create policy "Class teachers can manage quiz answer keys"
  on public.quiz_answer_keys for all to authenticated
  using (
    exists (
      select 1 from public.quiz_questions question
      where question.id = question_id and public.is_class_teacher(question.class_id)
    )
  )
  with check (
    exists (
      select 1 from public.quiz_questions question
      where question.id = question_id and public.is_class_teacher(question.class_id)
    )
  );

drop policy if exists "Students and class teachers can read quiz attempts" on public.quiz_attempts;
create policy "Students and class teachers can read quiz attempts"
  on public.quiz_attempts for select to authenticated
  using (student_user_id = (select auth.uid()) or public.is_class_teacher(class_id));
drop policy if exists "Students can start quiz attempts" on public.quiz_attempts;
create policy "Students can start quiz attempts"
  on public.quiz_attempts for insert to authenticated
  with check (
    student_user_id = (select auth.uid())
    and submitted_at is null
    and public.is_class_student(class_id)
    and exists (
      select 1 from public.quizzes q
      where q.id = quiz_id and q.is_published
        and (q.available_at is null or q.available_at <= now())
    )
  );
drop policy if exists "Students can finish their quiz attempts" on public.quiz_attempts;
create policy "Students can finish their quiz attempts"
  on public.quiz_attempts for update to authenticated
  using (
    student_user_id = (select auth.uid())
    and submitted_at is null
    and public.is_class_student(class_id)
  )
  with check (
    student_user_id = (select auth.uid())
    and public.is_class_student(class_id)
  );

drop policy if exists "Students and class teachers can read grades" on public.grade_entries;
create policy "Students and class teachers can read grades"
  on public.grade_entries for select to authenticated
  using (student_user_id = (select auth.uid()) or public.is_class_teacher(class_id));
drop policy if exists "Class teachers can add grades" on public.grade_entries;
create policy "Class teachers can add grades"
  on public.grade_entries for insert to authenticated
  with check (public.is_class_teacher(class_id) and graded_by = (select auth.uid()));
drop policy if exists "Class teachers can update grades" on public.grade_entries;
create policy "Class teachers can update grades"
  on public.grade_entries for update to authenticated
  using (public.is_class_teacher(class_id))
  with check (public.is_class_teacher(class_id) and graded_by = (select auth.uid()));
drop policy if exists "Class teachers can delete grades" on public.grade_entries;
create policy "Class teachers can delete grades"
  on public.grade_entries for delete to authenticated
  using (public.is_class_teacher(class_id));

drop policy if exists "Students can read their attendance" on public.attendance_requests;
create policy "Students can read their attendance"
  on public.attendance_requests for select to authenticated
  using (
    student_user_id = (select auth.uid())
    or public.is_class_teacher(class_id)
  );

drop policy if exists "Students can submit attendance" on public.attendance_requests;
create policy "Students can submit attendance"
  on public.attendance_requests for insert to authenticated
  with check (
    student_user_id = (select auth.uid())
    and status = 'pending'
    and public.is_class_student(class_id)
  );

drop policy if exists "Students can cancel pending attendance" on public.attendance_requests;
create policy "Students can cancel pending attendance"
  on public.attendance_requests for update to authenticated
  using (
    student_user_id = (select auth.uid())
    and status = 'pending'
  )
  with check (
    student_user_id = (select auth.uid())
    and status = 'pending'
  );

drop policy if exists "Class teachers can review attendance" on public.attendance_requests;
create policy "Class teachers can review attendance"
  on public.attendance_requests for update to authenticated
  using (public.is_class_teacher(class_id))
  with check (
    public.is_class_teacher(class_id)
    and status in ('approved', 'rejected')
    and reviewed_by = (select auth.uid())
  );

drop policy if exists "Class members can read questions" on public.class_questions;
create policy "Class members can read questions"
  on public.class_questions for select to authenticated
  using (public.can_access_class(class_id));
drop policy if exists "Class members can ask questions" on public.class_questions;
create policy "Class members can ask questions"
  on public.class_questions for insert to authenticated
  with check (public.can_access_class(class_id) and asked_by = (select auth.uid()));
drop policy if exists "Authors can update their questions" on public.class_questions;
create policy "Authors can update their questions"
  on public.class_questions for update to authenticated
  using (asked_by = (select auth.uid()) and public.can_access_class(class_id))
  with check (asked_by = (select auth.uid()) and public.can_access_class(class_id));
drop policy if exists "Authors and class teachers can delete questions" on public.class_questions;
create policy "Authors and class teachers can delete questions"
  on public.class_questions for delete to authenticated
  using (asked_by = (select auth.uid()) or public.is_class_teacher(class_id));

drop policy if exists "Class members can read answers" on public.class_answers;
create policy "Class members can read answers"
  on public.class_answers for select to authenticated
  using (public.can_access_class(class_id));
drop policy if exists "Class members can answer questions" on public.class_answers;
create policy "Class members can answer questions"
  on public.class_answers for insert to authenticated
  with check (public.can_access_class(class_id) and answered_by = (select auth.uid()));
drop policy if exists "Authors can update their answers" on public.class_answers;
create policy "Authors can update their answers"
  on public.class_answers for update to authenticated
  using (answered_by = (select auth.uid()) and public.can_access_class(class_id))
  with check (answered_by = (select auth.uid()) and public.can_access_class(class_id));
drop policy if exists "Authors and class teachers can delete answers" on public.class_answers;
create policy "Authors and class teachers can delete answers"
  on public.class_answers for delete to authenticated
  using (answered_by = (select auth.uid()) or public.is_class_teacher(class_id));

insert into storage.buckets (id, name, public)
values ('class-files', 'class-files', false)
on conflict (id) do update set public = false;

insert into storage.buckets (id, name, public)
values ('assignment-submissions', 'assignment-submissions', false)
on conflict (id) do update set public = false;

drop policy if exists "Class members can read class files" on storage.objects;
create policy "Class members can read class files"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'class-files'
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.can_access_class(c.id)
    )
  );
drop policy if exists "Class teachers can upload class files" on storage.objects;
create policy "Class teachers can upload class files"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'class-files'
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.is_class_teacher(c.id)
    )
  );
drop policy if exists "Class teachers can update class files" on storage.objects;
create policy "Class teachers can update class files"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'class-files'
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.is_class_teacher(c.id)
    )
  )
  with check (
    bucket_id = 'class-files'
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.is_class_teacher(c.id)
    )
  );
drop policy if exists "Class teachers can delete class files" on storage.objects;
create policy "Class teachers can delete class files"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'class-files'
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.is_class_teacher(c.id)
    )
  );

drop policy if exists "Students and class teachers can read submission files" on storage.objects;
create policy "Students and class teachers can read submission files"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'assignment-submissions'
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and (
          public.is_class_teacher(c.id)
          or (
            public.is_class_student(c.id)
            and (storage.foldername(name))[3] = (select auth.uid())::text
          )
        )
    )
  );
drop policy if exists "Students can upload their own submission files" on storage.objects;
create policy "Students can upload their own submission files"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'assignment-submissions'
    and (storage.foldername(name))[3] = (select auth.uid())::text
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.is_class_student(c.id)
    )
  );
drop policy if exists "Students can update their own submission files" on storage.objects;
create policy "Students can update their own submission files"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'assignment-submissions'
    and (storage.foldername(name))[3] = (select auth.uid())::text
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.is_class_student(c.id)
    )
  )
  with check (
    bucket_id = 'assignment-submissions'
    and (storage.foldername(name))[3] = (select auth.uid())::text
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.is_class_student(c.id)
    )
  );
drop policy if exists "Students can delete their own submission files" on storage.objects;
create policy "Students can delete their own submission files"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'assignment-submissions'
    and (storage.foldername(name))[3] = (select auth.uid())::text
    and exists (
      select 1 from public.classes c
      where c.id::text = (storage.foldername(name))[2]
        and c.school_slug = (storage.foldername(name))[1]
        and public.is_class_student(c.id)
    )
  );


-- CSSPS SCHOOL DIRECTORY SEED (692 official placement listings; retrieved 2026-11-27).
insert into public.schools (slug, name, is_active, created_at, code, region)
values
  ('abakrampa-senior-high-tech', 'Abakrampa Senior High/Tech', true, now(), 'abakrampa-senior-high-tech', 'Central'),
  ('abeadze-state-college', 'Abeadze State College', true, now(), 'abeadze-state-college', 'Central'),
  ('abeaseman-comm-day-senior-high', 'Abeaseman Comm. Day Senior High', true, now(), 'abeaseman-comm-day-senior-high', 'Bono East'),
  ('abiriw-presby-technical-institute', 'Abiriw Presby Technical Institute', true, now(), 'abiriw-presby-technical-institute', 'Eastern'),
  ('abor-senior-high', 'Abor Senior High', true, now(), 'abor-senior-high', 'Volta'),
  ('abosamso-technical-institute', 'Abosamso Technical Institute', true, now(), 'abosamso-technical-institute', 'Ashanti'),
  ('abrafi-senior-high', 'Abrafi Senior High', true, now(), 'abrafi-senior-high', 'Bono East'),
  ('abura-technical-institute', 'Abura Technical Institute', true, now(), 'abura-technical-institute', 'Western'),
  ('aburaman-senior-high', 'Aburaman Senior High', true, now(), 'aburaman-senior-high', 'Central'),
  ('accra-wesley-girls-high', 'Accra Wesley Girls High', true, now(), 'accra-wesley-girls-high', 'Greater Accra'),
  ('achiase-technical-institute', 'Achiase Technical Institute', true, now(), 'achiase-technical-institute', 'Ashanti'),
  ('achinakrom-senior-high', 'Achinakrom Senior High', true, now(), 'achinakrom-senior-high', 'Ashanti'),
  ('action-senior-high-tech-school', 'Action Senior High/Tech School', true, now(), 'action-senior-high-tech-school', 'Greater Accra'),
  ('ada-senior-high-tech', 'Ada Senior High/Tech.', true, now(), 'ada-senior-high-tech', 'Greater Accra'),
  ('adabokrom-comm-shs', 'Adabokrom Comm. SHS', true, now(), 'adabokrom-comm-shs', 'Western North'),
  ('adaklu-senior-high', 'Adaklu Senior High', true, now(), 'adaklu-senior-high', 'Volta'),
  ('adanwomase-senior-high', 'Adanwomase Senior High', true, now(), 'adanwomase-senior-high', 'Ashanti'),
  ('adehyeman-senior-high-school', 'Adehyeman Senior High School', true, now(), 'adehyeman-senior-high-school', 'Bono'),
  ('adeiso-presby-senior-high', 'Adeiso Presby Senior High', true, now(), 'adeiso-presby-senior-high', 'Eastern'),
  ('adidome-farm-institute', 'Adidome Farm Institute', true, now(), 'adidome-farm-institute', 'Volta'),
  ('adidome-senior-high', 'Adidome Senior High', true, now(), 'adidome-senior-high', 'Volta'),
  ('adjen-kotoku-senior-high', 'Adjen Kotoku Senior High', true, now(), 'adjen-kotoku-senior-high', 'Greater Accra'),
  ('adjena-senior-high-tech', 'Adjena Senior High/Tech.', true, now(), 'adjena-senior-high-tech', 'Eastern'),
  ('adjoafua-comm-senior-high', 'Adjoafua Comm. Senior High', true, now(), 'adjoafua-comm-senior-high', 'Western North'),
  ('adobewora-comm-senior-high', 'Adobewora Comm. Senior High', true, now(), 'adobewora-comm-senior-high', 'Ashanti'),
  ('adrobaa-technical-institute', 'Adrobaa Technical Institute', true, now(), 'adrobaa-technical-institute', 'Bono'),
  ('adu-gyamfi-senior-high', 'Adu Gyamfi Senior High', true, now(), 'adu-gyamfi-senior-high', 'Ashanti'),
  ('adugyama-comm-senior-high', 'Adugyama Comm. Senior High', true, now(), 'adugyama-comm-senior-high', 'Ashanti'),
  ('adventist-girls-senior-high-ntonso', 'Adventist Girls Senior High, Ntonso', true, now(), 'adventist-girls-senior-high-ntonso', 'Ashanti'),
  ('afadjato-senior-high-tech', 'Afadjato Senior High/Tech.', true, now(), 'afadjato-senior-high-tech', 'Volta'),
  ('afife-senior-high-tech', 'Afife Senior High Tech.', true, now(), 'afife-senior-high-tech', 'Volta'),
  ('afigya-senior-high-tech', 'Afigya Senior High/Tech', true, now(), 'afigya-senior-high-tech', 'Ashanti'),
  ('afigyaman-senior-high-school', 'Afigyaman Senior High School', true, now(), 'afigyaman-senior-high-school', 'Ashanti'),
  ('aflao-community-shts', 'Aflao Community SHTS', true, now(), 'aflao-community-shts', 'Volta'),
  ('afoako-technical-institute', 'Afoako Technical Institute', true, now(), 'afoako-technical-institute', 'Ashanti'),
  ('agogo-state-college', 'Agogo State College', true, now(), 'agogo-state-college', 'Ashanti'),
  ('agomeda-technical-institute', 'Agomeda Technical Institute', true, now(), 'agomeda-technical-institute', 'Greater Accra'),
  ('agona-fankobaa-senior-high', 'Agona Fankobaa Senior High', true, now(), 'agona-fankobaa-senior-high', 'Central'),
  ('agona-namonwora-comm-senior-high', 'Agona Namonwora Comm.Senior High', true, now(), 'agona-namonwora-comm-senior-high', 'Central'),
  ('agotime-senior-high', 'Agotime Senior High', true, now(), 'agotime-senior-high', 'Volta'),
  ('agric-nzema-senior-high-kumasi', 'Agric Nzema Senior High, Kumasi', true, now(), 'agric-nzema-senior-high-kumasi', 'Ashanti'),
  ('ahamansu-islamic-senior-high-school', 'Ahamansu Islamic Senior High School', true, now(), 'ahamansu-islamic-senior-high-school', 'Oti'),
  ('ajumako-afranse-technical-institute', 'Ajumako-Afranse Technical Institute', true, now(), 'ajumako-afranse-technical-institute', 'Central'),
  ('akatsi-senior-high-tech', 'Akatsi Senior High/Tech', true, now(), 'akatsi-senior-high-tech', 'Volta'),
  ('akim-asafo-senior-high', 'Akim Asafo Senior High', true, now(), 'akim-asafo-senior-high', 'Eastern'),
  ('akim-state-senior-high', 'Akim State Senior High', true, now(), 'akim-state-senior-high', 'Eastern'),
  ('akokoaso-senior-high-tech', 'Akokoaso Senior High/Tech', true, now(), 'akokoaso-senior-high-tech', 'Eastern'),
  ('akome-senior-high-tech', 'Akome Senior High/Tech.', true, now(), 'akome-senior-high-tech', 'Volta'),
  ('akpafu-senior-high-tech', 'Akpafu Senior High/Tech.', true, now(), 'akpafu-senior-high-tech', 'Oti'),
  ('akramaman-senior-high', 'Akramaman Senior High', true, now(), 'akramaman-senior-high', 'Greater Accra'),
  ('akro-senior-high-tech', 'Akro Senior High/Tech', true, now(), 'akro-senior-high-tech', 'Eastern'),
  ('akrodie-technical-institute', 'Akrodie Technical Institute', true, now(), 'akrodie-technical-institute', 'Ahafo'),
  ('akrofufu-technical-institute', 'Akrofufu Technical Institute', true, now(), 'akrofufu-technical-institute', 'Eastern'),
  ('akroso-senior-high-tech', 'Akroso Senior High/Tech', true, now(), 'akroso-senior-high-tech', 'Eastern'),
  ('akuapem-technical-institute', 'Akuapem Technical Institute', true, now(), 'akuapem-technical-institute', 'Eastern'),
  ('akumadan-applied-technology-institute', 'Akumadan Applied Technology Institute', true, now(), 'akumadan-applied-technology-institute', 'Ashanti'),
  ('akumadan-senior-high', 'Akumadan Senior High', true, now(), 'akumadan-senior-high', 'Ashanti'),
  ('akuse-methodist-senior-high-tech', 'Akuse Methodist Senior High/Tech', true, now(), 'akuse-methodist-senior-high-tech', 'Eastern'),
  ('akwesi-awobaa-senior-high-tech', 'Akwesi Awobaa Senior High/Tech', true, now(), 'akwesi-awobaa-senior-high-tech', 'Ashanti'),
  ('akyem-adonten-senior-high', 'AKYEM ADONTEN SENIOR HIGH', true, now(), 'akyem-adonten-senior-high', 'Eastern'),
  ('akyin-senior-high-school', 'Akyin Senior High School', true, now(), 'akyin-senior-high-school', 'Central'),
  ('al-basar-senior-high-school', 'AL BASAR SENIOR HIGH SCHOOL', true, now(), 'al-basar-senior-high-school', 'Greater Accra'),
  ('al-khulafau-arashiduun-islamic-senior-high', 'AL KHULAFAU ARASHIDUUN ISLAMIC SENIOR HIGH', true, now(), 'al-khulafau-arashiduun-islamic-senior-high', 'Central'),
  ('alavanyo-senior-high-tech', 'Alavanyo Senior High/Tech.', true, now(), 'alavanyo-senior-high-tech', 'Volta'),
  ('alsalam-excellent-academy-senior-high-school', 'Alsalam Excellent Academy Senior High School', true, now(), 'alsalam-excellent-academy-senior-high-school', 'Northern'),
  ('amaniampong-senior-high', 'Amaniampong Senior High', true, now(), 'amaniampong-senior-high', 'Ashanti'),
  ('amasaman-senior-high-tech', 'Amasaman Senior High/Tech', true, now(), 'amasaman-senior-high-tech', 'Greater Accra'),
  ('amedzofe-technical-institute', 'Amedzofe Technical Institute', true, now(), 'amedzofe-technical-institute', 'Volta'),
  ('amoafo-technical-institute', 'Amoafo Technical Institute', true, now(), 'amoafo-technical-institute', 'Ashanti'),
  ('amoaya-senior-high-school', 'Amoaya Senior High School', true, now(), 'amoaya-senior-high-school', 'Western North'),
  ('amuana-praso-senior-high', 'Amuana Praso Senior High', true, now(), 'amuana-praso-senior-high', 'Eastern'),
  ('anfoega-senior-high', 'Anfoega Senior High', true, now(), 'anfoega-senior-high', 'Volta'),
  ('anfoeta-technical-institute', 'Anfoeta Technical Institute', true, now(), 'anfoeta-technical-institute', 'Volta'),
  ('angel-educational-complex', 'Angel Educational Complex', true, now(), 'angel-educational-complex', 'Ashanti'),
  ('anlo-afiadenyigba-senior-high', 'Anlo Afiadenyigba Senior High', true, now(), 'anlo-afiadenyigba-senior-high', 'Volta'),
  ('anlo-awomefia-senior-high', 'Anlo Awomefia Senior High', true, now(), 'anlo-awomefia-senior-high', 'Volta'),
  ('annor-adjaye-senior-high', 'Annor Adjaye Senior High', true, now(), 'annor-adjaye-senior-high', 'Western'),
  ('antoa-senior-high', 'Antoa Senior High', true, now(), 'antoa-senior-high', 'Ashanti'),
  ('anum-apapam-comm-day', 'Anum Apapam Comm. Day', true, now(), 'anum-apapam-comm-day', 'Eastern'),
  ('anum-asamoah-senior-high-tech', 'Anum Asamoah Senior High/Tech', true, now(), 'anum-asamoah-senior-high-tech', 'Ashanti'),
  ('anum-presby-senior-high', 'Anum Presby Senior High', true, now(), 'anum-presby-senior-high', 'Eastern'),
  ('apagya-senior-high', 'Apagya Senior High', true, now(), 'apagya-senior-high', 'Ashanti'),
  ('apedwa-presby-senior-high', 'Apedwa Presby Senior High', true, now(), 'apedwa-presby-senior-high', 'Eastern'),
  ('apeguso-senior-high', 'Apeguso Senior High', true, now(), 'apeguso-senior-high', 'Eastern'),
  ('aperade-senior-high-tech', 'Aperade Senior High/Tech.', true, now(), 'aperade-senior-high-tech', 'Eastern'),
  ('apesua-comm-senior-high', 'Apesua Comm. Senior High', true, now(), 'apesua-comm-senior-high', 'Eastern'),
  ('applied-technology-institute-anyinam', 'Applied Technology Institute - Anyinam', true, now(), 'applied-technology-institute-anyinam', 'Eastern'),
  ('artic-senior-high-school', 'Artic Senior High School', true, now(), 'artic-senior-high-school', 'Ashanti'),
  ('asafora-technical-institute', 'Asafora Technical Institute', true, now(), 'asafora-technical-institute', 'Central'),
  ('asakraka-technical-institute', 'Asakraka Technical Institute', true, now(), 'asakraka-technical-institute', 'Eastern'),
  ('asankrangwa-senior-high', 'Asankrangwa Senior High', true, now(), 'asankrangwa-senior-high', 'Western'),
  ('asankrangwa-senior-high-tech', 'Asankrangwa Senior High/Tech', true, now(), 'asankrangwa-senior-high-tech', 'Western'),
  ('asante-tano-methodist-technical-institute', 'Asante Tano Methodist Technical Institute', true, now(), 'asante-tano-methodist-technical-institute', 'Bono'),
  ('asasetre-technical-institute', 'Asasetre Technical Institute', true, now(), 'asasetre-technical-institute', 'Western'),
  ('asesewa-senior-high-tech', 'Asesewa Senior High/Tech', true, now(), 'asesewa-senior-high-tech', 'Eastern'),
  ('ashiaman-senior-high', 'Ashiaman Senior High', true, now(), 'ashiaman-senior-high', 'Greater Accra'),
  ('ashiaman-technical-institute', 'Ashiaman Technical Institute', true, now(), 'ashiaman-technical-institute', 'Greater Accra'),
  ('assin-jakai-applied-technology-institute', 'Assin Jakai Applied Technology Institute', true, now(), 'assin-jakai-applied-technology-institute', 'Central'),
  ('assin-manso-senior-high', 'Assin Manso Senior High', true, now(), 'assin-manso-senior-high', 'Central'),
  ('assin-north-senior-high-tech', 'Assin North Senior High/Tech', true, now(), 'assin-north-senior-high-tech', 'Central'),
  ('assin-nsuta-senior-high-school', 'Assin Nsuta Senior High School', true, now(), 'assin-nsuta-senior-high-school', 'Central'),
  ('assin-state-college', 'Assin State College', true, now(), 'assin-state-college', 'Central'),
  ('asukawkaw-senior-high', 'Asukawkaw Senior High', true, now(), 'asukawkaw-senior-high', 'Oti'),
  ('asuom-senior-high', 'Asuom Senior High', true, now(), 'asuom-senior-high', 'Eastern'),
  ('asuoso-comm-senior-high', 'Asuoso Comm. Senior High', true, now(), 'asuoso-comm-senior-high', 'Ashanti'),
  ('atebubu-senior-high', 'Atebubu Senior High', true, now(), 'atebubu-senior-high', 'Bono East'),
  ('atiavi-senior-high-tech', 'Atiavi Senior High/Tech', true, now(), 'atiavi-senior-high-tech', 'Volta'),
  ('atweaman-senior-high', 'Atweaman Senior High', true, now(), 'atweaman-senior-high', 'Eastern'),
  ('atwima-kwanwoma-snr-high-tech', 'Atwima Kwanwoma Snr High/Tech', true, now(), 'atwima-kwanwoma-snr-high-tech', 'Ashanti'),
  ('avatime-senior-high', 'Avatime Senior High', true, now(), 'avatime-senior-high', 'Volta'),
  ('ave-senior-high', 'Ave Senior High', true, now(), 'ave-senior-high', 'Volta'),
  ('ave-technical-institute', 'Ave Technical Institute', true, now(), 'ave-technical-institute', 'Volta'),
  ('avenor-senior-high', 'Avenor Senior High', true, now(), 'avenor-senior-high', 'Volta'),
  ('avenorpeme-technical-institute', 'Avenorpeme Technical Institute', true, now(), 'avenorpeme-technical-institute', 'Volta'),
  ('avenui-awudome-technical-institute', 'Avenui-Awudome Technical Institute', true, now(), 'avenui-awudome-technical-institute', 'Volta'),
  ('aveyime-battor-senior-high-tech', 'Aveyime Battor Senior High/Tech.', true, now(), 'aveyime-battor-senior-high-tech', 'Volta'),
  ('awe-senior-high-tech', 'Awe Senior High/Tech.', true, now(), 'awe-senior-high-tech', 'Upper East'),
  ('awutu-bawjiase-comm-senior-high-school', 'Awutu Bawjiase Comm. Senior High School', true, now(), 'awutu-bawjiase-comm-senior-high-school', 'Central'),
  ('axim-girls-senior-high', 'Axim Girls Senior High', true, now(), 'axim-girls-senior-high', 'Western'),
  ('ayanfuri-senior-high', 'Ayanfuri Senior High', true, now(), 'ayanfuri-senior-high', 'Central'),
  ('ayirebi-senior-high', 'Ayirebi Senior High', true, now(), 'ayirebi-senior-high', 'Eastern'),
  ('azeem-namoa-senior-high-tech', 'Azeem-Namoa Senior High/Tech', true, now(), 'azeem-namoa-senior-high-tech', 'Upper East'),
  ('azoka-senior-high-school', 'AZOKA SENIOR HIGH SCHOOL', true, now(), 'azoka-senior-high-school', 'Upper East'),
  ('baffoe-senior-high-school', 'Baffoe Senior High School', true, now(), 'baffoe-senior-high-school', 'Bono East'),
  ('baidoo-bonso-senior-high-tech', 'Baidoo Bonso Senior High/Tech', true, now(), 'baidoo-bonso-senior-high-tech', 'Western'),
  ('bamboi-comm-senior-high', 'Bamboi Comm. Senior High', true, now(), 'bamboi-comm-senior-high', 'Savannah'),
  ('bandaman-senior-high', 'Bandaman Senior High', true, now(), 'bandaman-senior-high', 'Bono'),
  ('banka-comm-senior-high', 'Banka Comm. Senior High', true, now(), 'banka-comm-senior-high', 'Ashanti'),
  ('baptist-technical-institute', 'Baptist Technical Institute', true, now(), 'baptist-technical-institute', 'Upper West'),
  ('barekese-senior-high-school', 'Barekese Senior High School', true, now(), 'barekese-senior-high-school', 'Ashanti'),
  ('bassa-community-senior-high', 'Bassa Community Senior High', true, now(), 'bassa-community-senior-high', 'Bono East'),
  ('battor-senior-high', 'Battor Senior High', true, now(), 'battor-senior-high', 'Volta'),
  ('bawia-technical-institute', 'Bawia Technical institute', true, now(), 'bawia-technical-institute', 'Western'),
  ('bawku-senior-high-tech', 'Bawku Senior High/Tech.', true, now(), 'bawku-senior-high-tech', 'Upper East'),
  ('baworo-technical-institute', 'Baworo Technical Institute', true, now(), 'baworo-technical-institute', 'Ashanti'),
  ('bechem-business-college', 'BECHEM BUSINESS COLLEGE', true, now(), 'bechem-business-college', 'Ahafo'),
  ('bedeku-technical-institute', 'Bedeku Technical Institute', true, now(), 'bedeku-technical-institute', 'Greater Accra'),
  ('benso-senior-high-tech', 'Benso Senior High/Tech', true, now(), 'benso-senior-high-tech', 'Western'),
  ('beo-comm-senior-high-tech', 'Beo Comm. Senior High/Tech', true, now(), 'beo-comm-senior-high-tech', 'Upper East'),
  ('bepoase-shts', 'Bepoase Shts', true, now(), 'bepoase-shts', 'Ashanti'),
  ('bepong-senior-high-school', 'Bepong Senior High School', true, now(), 'bepong-senior-high-school', 'Eastern'),
  ('berekum-star-senior-high-school', 'Berekum Star Senior High School', true, now(), 'berekum-star-senior-high-school', 'Bono'),
  ('biakoye-comm-school', 'Biakoye Comm. School', true, now(), 'biakoye-comm-school', 'Oti'),
  ('bibiani-senior-high-tech', 'Bibiani Senior High/Tech.', true, now(), 'bibiani-senior-high-tech', 'Western North'),
  ('bimbagu-senior-high-tech', 'Bimbagu Senior High/Tech', true, now(), 'bimbagu-senior-high-tech', 'North East'),
  ('bimbilla-senior-high', 'Bimbilla Senior High', true, now(), 'bimbilla-senior-high', 'Northern'),
  ('binduri-comm-day-senior-high', 'Binduri Comm. Day Senior High', true, now(), 'binduri-comm-day-senior-high', 'Upper East'),
  ('birifo-technical-institute', 'Birifo Technical Institute', true, now(), 'birifo-technical-institute', 'Upper West'),
  ('birifoh-senior-high-sch', 'Birifoh Senior High Sch.', true, now(), 'birifoh-senior-high-sch', 'Upper West'),
  ('bisease-senior-high-school', 'Bisease Senior High School', true, now(), 'bisease-senior-high-school', 'Central'),
  ('blessed-child-senior-high-school', 'Blessed Child Senior High School', true, now(), 'blessed-child-senior-high-school', 'Ashanti'),
  ('boanim-senior-high-tech-sch', 'Boanim Senior High/ Tech Sch', true, now(), 'boanim-senior-high-tech-sch', 'Ashanti'),
  ('bodada-presby-senior-high-school', 'BODADA PRESBY SENIOR HIGH SCHOOL', true, now(), 'bodada-presby-senior-high-school', 'Oti'),
  ('bodomase-senior-high-tech', 'Bodomase Senior High/Tech', true, now(), 'bodomase-senior-high-tech', 'Ashanti'),
  ('bodwesango-senior-high', 'Bodwesango Senior High', true, now(), 'bodwesango-senior-high', 'Ashanti'),
  ('bole-senior-high', 'Bole Senior High', true, now(), 'bole-senior-high', 'Savannah'),
  ('bole-technical-institute', 'Bole Technical Institute', true, now(), 'bole-technical-institute', 'Savannah'),
  ('bolga-sherigu-comm-senior-high', 'Bolga Sherigu Comm. Senior High', true, now(), 'bolga-sherigu-comm-senior-high', 'Upper East'),
  ('bolgatanga-central-technical-institute', 'Bolgatanga Central Technical Institute', true, now(), 'bolgatanga-central-technical-institute', 'Upper East'),
  ('bongo-senior-high', 'Bongo Senior High', true, now(), 'bongo-senior-high', 'Upper East'),
  ('bongo-technical-institute', 'Bongo Technical Institute', true, now(), 'bongo-technical-institute', 'Upper East'),
  ('bonsu-nkwanta-technical-institute', 'Bonsu Nkwanta Technical Institute', true, now(), 'bonsu-nkwanta-technical-institute', 'Western North'),
  ('bontrase-senior-high-tech-sch', 'Bontrase Senior High Tech. Sch', true, now(), 'bontrase-senior-high-tech-sch', 'Central'),
  ('bonwire-senior-high-tech', 'Bonwire Senior High/Tech', true, now(), 'bonwire-senior-high-tech', 'Ashanti'),
  ('bonzo-kaku-senior-high', 'Bonzo-Kaku Senior High', true, now(), 'bonzo-kaku-senior-high', 'Western'),
  ('bortianor-senior-high-school', 'Bortianor Senior High School', true, now(), 'bortianor-senior-high-school', 'Greater Accra'),
  ('boso-senior-high-technical', 'Boso Senior High Technical', true, now(), 'boso-senior-high-technical', 'Eastern'),
  ('bosome-senior-high-tech', 'Bosome Senior High/Tech.', true, now(), 'bosome-senior-high-tech', 'Ashanti'),
  ('bosomtwe-oyoko-comm-senior-high', 'Bosomtwe Oyoko Comm. Senior High', true, now(), 'bosomtwe-oyoko-comm-senior-high', 'Ashanti'),
  ('bosomtwe-senior-high-tech', 'Bosomtwe Senior High/Tech', true, now(), 'bosomtwe-senior-high-tech', 'Ashanti'),
  ('botoku-technical-insitute', 'Botoku Technical Insitute', true, now(), 'botoku-technical-insitute', 'Volta'),
  ('bowiri-comm-day-senior-high-tech', 'Bowiri Comm. Day Senior High/Tech.', true, now(), 'bowiri-comm-day-senior-high-tech', 'Oti'),
  ('brakwa-senior-high-tech', 'Brakwa Senior High/Tech', true, now(), 'brakwa-senior-high-tech', 'Central'),
  ('breman-asikuma-technical-institute', 'Breman Asikuma Technical Institute', true, now(), 'breman-asikuma-technical-institute', 'Central'),
  ('bright-senior-high', 'Bright Senior High', true, now(), 'bright-senior-high', 'Eastern'),
  ('buipe-senior-high', 'Buipe Senior High', true, now(), 'buipe-senior-high', 'Savannah'),
  ('buipe-technical-institute', 'Buipe Technical Institute', true, now(), 'buipe-technical-institute', 'Savannah'),
  ('bunkpurugu-senior-high-tech', 'Bunkpurugu Senior High/Tech', true, now(), 'bunkpurugu-senior-high-tech', 'North East'),
  ('business-college-international', 'BUSINESS COLLEGE INTERNATIONAL', true, now(), 'business-college-international', 'Northern'),
  ('business-secretarial-and-technical-institute', 'Business Secretarial and Technical Institute', true, now(), 'business-secretarial-and-technical-institute', 'Ashanti'),
  ('bussie-technical-institute', 'Bussie Technical Institute', true, now(), 'bussie-technical-institute', 'Upper West'),
  ('busunya-senior-high', 'Busunya Senior High', true, now(), 'busunya-senior-high', 'Bono East'),
  ('c-y-o-tech-voc-inst', 'C.Y.O. Tech/Voc. Inst.', true, now(), 'c-y-o-tech-voc-inst', 'Volta'),
  ('cambridge-senior-high-school', 'Cambridge Senior High School', true, now(), 'cambridge-senior-high-school', 'Ashanti'),
  ('catholic-technical-institute', 'Catholic Technical Institute', true, now(), 'catholic-technical-institute', 'Ashanti'),
  ('centre-college-of-ghana', 'Centre College of Ghana', true, now(), 'centre-college-of-ghana', 'Bono'),
  ('chereponi-senior-high-tech', 'Chereponi Senior High/Tech.', true, now(), 'chereponi-senior-high-tech', 'North East'),
  ('chiana-senior-high', 'Chiana Senior High', true, now(), 'chiana-senior-high', 'Upper East'),
  ('chiana-technical-institute', 'Chiana Technical Institute', true, now(), 'chiana-technical-institute', 'Upper East'),
  ('chirano-comm-day-school', 'Chirano Comm. Day School', true, now(), 'chirano-comm-day-school', 'Western North'),
  ('christian-methodist-senior-high', 'Christian Methodist Senior High', true, now(), 'christian-methodist-senior-high', 'Greater Accra'),
  ('church-of-christ-senior-high', 'Church Of Christ Senior High', true, now(), 'church-of-christ-senior-high', 'Ashanti'),
  ('city-business-senior-high', 'City Business Senior High', true, now(), 'city-business-senior-high', 'Greater Accra'),
  ('college-of-music-senior-high', 'College of Music Senior High', true, now(), 'college-of-music-senior-high', 'Central'),
  ('cosmos-senior-high-school', 'Cosmos Senior High School', true, now(), 'cosmos-senior-high-school', 'Ashanti'),
  ('crystal-heights-international-school', 'Crystal Heights International School', true, now(), 'crystal-heights-international-school', 'Greater Accra'),
  ('dabala-senior-high-tech', 'Dabala Senior High/Tech.', true, now(), 'dabala-senior-high-tech', 'Volta'),
  ('daboya-comm-day-school', 'Daboya Comm. Day School', true, now(), 'daboya-comm-day-school', 'Savannah'),
  ('dadease-agric-senior-high', 'Dadease Agric Senior High', true, now(), 'dadease-agric-senior-high', 'Ashanti'),
  ('daffiama-technical-institute', 'Daffiama Technical institute', true, now(), 'daffiama-technical-institute', 'Upper West'),
  ('daffiamah-senior-high', 'Daffiamah Senior High', true, now(), 'daffiamah-senior-high', 'Upper West'),
  ('dagbon-state-senior-high-tech', 'Dagbon State Senior High/Tech', true, now(), 'dagbon-state-senior-high-tech', 'Northern'),
  ('dambai-technical-institute', 'Dambai Technical Institute', true, now(), 'dambai-technical-institute', 'Oti'),
  ('damongo-senior-high', 'Damongo Senior High', true, now(), 'damongo-senior-high', 'Savannah'),
  ('damongo-technical-institute', 'Damongo Technical Institute', true, now(), 'damongo-technical-institute', 'Savannah'),
  ('danfa-technical-institute', 'Danfa Technical Institute', true, now(), 'danfa-technical-institute', 'Greater Accra'),
  ('danso-agyei-senior-high-technical', 'Danso Agyei Senior high technical', true, now(), 'danso-agyei-senior-high-technical', 'Ahafo'),
  ('datus-senior-high-school', 'DATUS SENIOR HIGH SCHOOL', true, now(), 'datus-senior-high-school', 'Greater Accra'),
  ('deboziir-technical-institute', 'Deboziir Technical Institute', true, now(), 'deboziir-technical-institute', 'Upper West'),
  ('delcam-shs', 'Delcam SHS', true, now(), 'delcam-shs', 'Greater Accra'),
  ('denkyembour-technical-institute', 'Denkyembour Technical Institute', true, now(), 'denkyembour-technical-institute', 'Eastern'),
  ('denyaseman-cath-senior-high', 'Denyaseman Cath.Senior High', true, now(), 'denyaseman-cath-senior-high', 'Ashanti'),
  ('diabene-senior-high-tech', 'Diabene Senior High/Tech', true, now(), 'diabene-senior-high-tech', 'Western'),
  ('diamono-senior-high-sch', 'Diamono Senior High Sch.', true, now(), 'diamono-senior-high-sch', 'Bono'),
  ('diaspora-girls-senior-high', 'Diaspora Girls'' Senior High', true, now(), 'diaspora-girls-senior-high', 'Eastern'),
  ('dodi-papase-senior-high-tech', 'Dodi-Papase Senior High/Tech', true, now(), 'dodi-papase-senior-high-tech', 'Oti'),
  ('dodowa-technical-institute', 'Dodowa Technical Institute', true, now(), 'dodowa-technical-institute', 'Greater Accra'),
  ('dofor-senior-high', 'Dofor Senior High', true, now(), 'dofor-senior-high', 'Volta'),
  ('donkorkrom-agric-senior-high', 'Donkorkrom Agric Senior High', true, now(), 'donkorkrom-agric-senior-high', 'Eastern'),
  ('donkro-nkwanta-senior-high-school', 'Donkro- Nkwanta Senior High School', true, now(), 'donkro-nkwanta-senior-high-school', 'Bono East'),
  ('dr-hilla-limann-senior-high-schoolgwollu', 'Dr. Hilla Limann Senior High SchoolGwollu', true, now(), 'dr-hilla-limann-senior-high-schoolgwollu', 'Upper West'),
  ('drobonso-senior-high-school', 'Drobonso Senior High School', true, now(), 'drobonso-senior-high-school', 'Ashanti'),
  ('duadaso-no-1-senior-high-tech', 'Duadaso No. 1 Senior High/Tech.', true, now(), 'duadaso-no-1-senior-high-tech', 'Bono'),
  ('dunkwa-senior-high-tech', 'Dunkwa Senior High/Tech', true, now(), 'dunkwa-senior-high-tech', 'Central'),
  ('dwease-praaso-technical-institute', 'Dwease-Praaso Technical Institute', true, now(), 'dwease-praaso-technical-institute', 'Ashanti'),
  ('dzodze-penyi-senior-high', 'Dzodze Penyi Senior High', true, now(), 'dzodze-penyi-senior-high', 'Volta'),
  ('dzodze-technical-institute', 'Dzodze Technical Institute', true, now(), 'dzodze-technical-institute', 'Volta'),
  ('dzolo-senior-high', 'Dzolo Senior High', true, now(), 'dzolo-senior-high', 'Volta'),
  ('e-p-agric-senior-high-tech', 'E. P. Agric Senior High/Tech.', true, now(), 'e-p-agric-senior-high-tech', 'Northern'),
  ('e-p-senior-high', 'E. P. Senior High', true, now(), 'e-p-senior-high', 'Volta'),
  ('e-p-tech-voc-inst', 'E.P. Tech/Voc Inst', true, now(), 'e-p-tech-voc-inst', 'Volta'),
  ('ebenezer-senior-high', 'Ebenezer Senior High', true, now(), 'ebenezer-senior-high', 'Greater Accra'),
  ('effiduase-senior-high-com', 'Effiduase Senior High/Com', true, now(), 'effiduase-senior-high-com', 'Ashanti'),
  ('effiduase-senior-high-tech', 'Effiduase Senior High/Tech', true, now(), 'effiduase-senior-high-tech', 'Ashanti'),
  ('effutu-senior-high-tech', 'Effutu Senior High/Tech', true, now(), 'effutu-senior-high-tech', 'Central'),
  ('eguafo-abrem-senior-high', 'Eguafo-Abrem Senior High', true, now(), 'eguafo-abrem-senior-high', 'Central'),
  ('ejisuman-senior-high', 'Ejisuman Senior High', true, now(), 'ejisuman-senior-high', 'Ashanti'),
  ('ejuraman-anglican-senior-high', 'Ejuraman Anglican Senior High', true, now(), 'ejuraman-anglican-senior-high', 'Ashanti'),
  ('ejuraman-technical-institute', 'Ejuraman Technical Institute', true, now(), 'ejuraman-technical-institute', 'Ashanti'),
  ('elite-college-kumasi', 'ELITE COLLEGE, KUMASI', true, now(), 'elite-college-kumasi', 'Ashanti'),
  ('eltra-senior-high-school', 'Eltra Senior High School', true, now(), 'eltra-senior-high-school', 'Central'),
  ('enyan-denkyira-senior-high-tech', 'Enyan Denkyira Senior High/Tech', true, now(), 'enyan-denkyira-senior-high-tech', 'Central'),
  ('enyan-maim-comm-day-school', 'Enyan Maim Comm. Day School', true, now(), 'enyan-maim-comm-day-school', 'Central'),
  ('eremon-senior-high-tech', 'Eremon Senior High/Tech.', true, now(), 'eremon-senior-high-tech', 'Upper West'),
  ('esaase-bontefufuo-snr-high-tech', 'Esaase Bontefufuo Snr. High/Tech.', true, now(), 'esaase-bontefufuo-snr-high-tech', 'Ashanti'),
  ('essipun-technical-institute', 'Essipun Technical Institute', true, now(), 'essipun-technical-institute', 'Western'),
  ('excellence-college-international', 'Excellence College International', true, now(), 'excellence-college-international', 'North East'),
  ('fawohoyeden-technical-institute', 'Fawohoyeden Technical Institute', true, now(), 'fawohoyeden-technical-institute', 'Ahafo'),
  ('fettehman-senior-high', 'Fettehman Senior High', true, now(), 'fettehman-senior-high', 'Central'),
  ('feyiase-senior-high-school', 'Feyiase Senior High School', true, now(), 'feyiase-senior-high-school', 'Ashanti'),
  ('fiaseman-senior-high', 'Fiaseman Senior High', true, now(), 'fiaseman-senior-high', 'Western'),
  ('fodoa-comm-senior-high', 'Fodoa Comm. Senior High', true, now(), 'fodoa-comm-senior-high', 'Eastern'),
  ('fr-dogli-memorial-technical-institute', 'Fr. Dogli Memorial Technical Institute', true, now(), 'fr-dogli-memorial-technical-institute', 'Oti'),
  ('frafraha-comm-senior-high', 'Frafraha Comm. Senior High', true, now(), 'frafraha-comm-senior-high', 'Greater Accra'),
  ('fumbisi-senior-high', 'Fumbisi Senior High', true, now(), 'fumbisi-senior-high', 'Upper East'),
  ('funsi-senior-high-school', 'Funsi Senior High School', true, now(), 'funsi-senior-high-school', 'Upper West'),
  ('gambigo-comm-day-senior-high', 'Gambigo Comm. Day Senior High', true, now(), 'gambigo-comm-day-senior-high', 'Upper East'),
  ('garden-city-senior-high-school', 'Garden City Senior High School', true, now(), 'garden-city-senior-high-school', 'Ashanti'),
  ('garu-comm-day-senior-high', 'Garu Comm. Day Senior High', true, now(), 'garu-comm-day-senior-high', 'Upper East'),
  ('gbekor-senior-high-school', 'Gbekor Senior High School', true, now(), 'gbekor-senior-high-school', 'Volta'),
  ('gbewa-technical-institute', 'Gbewa Technical Institute', true, now(), 'gbewa-technical-institute', 'Northern'),
  ('gbintiri-senior-high-tech', 'Gbintiri Senior High/Tech', true, now(), 'gbintiri-senior-high-tech', 'North East'),
  ('ghana-college-senior-high-tech', 'GHANA COLLEGE SENIOR HIGH TECH', true, now(), 'ghana-college-senior-high-tech', 'Greater Accra'),
  ('ghana-stem-technical-school', 'Ghana Stem Technical School', true, now(), 'ghana-stem-technical-school', 'Ashanti'),
  ('ghana-lebanon-islamic-school', 'GHANA-LEBANON ISLAMIC SCHOOL', true, now(), 'ghana-lebanon-islamic-school', 'Greater Accra'),
  ('golden-gate-shs', 'Golden Gate SHS', true, now(), 'golden-gate-shs', 'Western'),
  ('golden-step-senior-high-school', 'Golden Step Senior High School', true, now(), 'golden-step-senior-high-school', 'Upper East'),
  ('gomoa-gyaman-senior-high', 'Gomoa Gyaman Senior High', true, now(), 'gomoa-gyaman-senior-high', 'Central'),
  ('gomoa-mampong-technical-institute', 'Gomoa Mampong Technical Institute', true, now(), 'gomoa-mampong-technical-institute', 'Central'),
  ('gomoa-senior-high-tech', 'Gomoa Senior High/Tech', true, now(), 'gomoa-senior-high-tech', 'Central'),
  ('gowrie-senior-high-tech', 'Gowrie Senior High/Tech.', true, now(), 'gowrie-senior-high-tech', 'Upper East'),
  ('gratis-technical-institute-bolga', 'GRATIS Technical Institute, Bolga', true, now(), 'gratis-technical-institute-bolga', 'Upper East'),
  ('gratis-technical-institute-cape-coast', 'GRATIS Technical Institute, Cape Coast', true, now(), 'gratis-technical-institute-cape-coast', 'Central'),
  ('gratis-technical-institute-tamale', 'GRATIS Technical Institute, Tamale', true, now(), 'gratis-technical-institute-tamale', 'Northern'),
  ('gratis-technical-institute-wa', 'GRATIS Technical Institute, Wa', true, now(), 'gratis-technical-institute-wa', 'Upper West'),
  ('great-dafco-senior-high-school', 'GREAT DAFCO SENIOR HIGH SCHOOL', true, now(), 'great-dafco-senior-high-school', 'Ashanti'),
  ('guo-technical-insititute', 'Guo Technical Insititute', true, now(), 'guo-technical-insititute', 'Upper West'),
  ('gushegu-senior-high', 'Gushegu Senior High', true, now(), 'gushegu-senior-high', 'Northern'),
  ('gwiraman-comm-senior-high', 'Gwiraman Comm.Senior High', true, now(), 'gwiraman-comm-senior-high', 'Western'),
  ('gyaama-pensan-senior-high-tech', 'Gyaama Pensan Senior High/Tech', true, now(), 'gyaama-pensan-senior-high-tech', 'Ashanti'),
  ('gyaase-community-senior-high', 'Gyaase Community Senior High', true, now(), 'gyaase-community-senior-high', 'Central'),
  ('gyarko-comm-day-senior-high', 'Gyarko Comm. Day Senior High', true, now(), 'gyarko-comm-day-senior-high', 'Bono East'),
  ('gyedu-technical-institute', 'Gyedu Technical Institute', true, now(), 'gyedu-technical-institute', 'Ahafo'),
  ('han-senior-high', 'Han Senior High', true, now(), 'han-senior-high', 'Upper West'),
  ('hemang-buoho-technical-institute', 'Hemang Buoho Technical Institute', true, now(), 'hemang-buoho-technical-institute', 'Ashanti'),
  ('hidaayah-islamic-senior-high-school', 'Hidaayah Islamic Senior High School', true, now(), 'hidaayah-islamic-senior-high-school', 'Bono'),
  ('h-mount-sinai-senior-high-school', 'H''Mount Sinai Senior High School', true, now(), 'h-mount-sinai-senior-high-school', 'Eastern'),
  ('holy-child-senior-high-school', 'Holy Child Senior High School', true, now(), 'holy-child-senior-high-school', 'Upper West'),
  ('holy-city-senior-high-tech', 'Holy City Senior High/Tech', true, now(), 'holy-city-senior-high-tech', 'Central'),
  ('holy-family-senior-high', 'Holy Family Senior High', true, now(), 'holy-family-senior-high', 'Upper West'),
  ('holy-trinity-senior-high', 'Holy Trinity Senior High', true, now(), 'holy-trinity-senior-high', 'Greater Accra'),
  ('huni-valley-senior-high', 'Huni Valley Senior High', true, now(), 'huni-valley-senior-high', 'Western'),
  ('huyira-islamic-technical-institute', 'Huyira Islamic Technical Institute', true, now(), 'huyira-islamic-technical-institute', 'Upper West'),
  ('icodehs-senior-high', 'ICODEHS SENIOR HIGH', true, now(), 'icodehs-senior-high', 'Northern'),
  ('ideal-college-kasoa', 'Ideal College, Kasoa', true, now(), 'ideal-college-kasoa', 'Central'),
  ('ideal-college-legon', 'Ideal College, Legon', true, now(), 'ideal-college-legon', 'Greater Accra'),
  ('ideal-college-sunyani', 'Ideal College, Sunyani', true, now(), 'ideal-college-sunyani', 'Bono'),
  ('ideal-college-takoradi', 'Ideal College, Takoradi', true, now(), 'ideal-college-takoradi', 'Western'),
  ('ideal-college-wa', 'IDEAL COLLEGE, WA', true, now(), 'ideal-college-wa', 'Upper West'),
  ('islamic-mission-technical-institute', 'Islamic Mission Technical Institute', true, now(), 'islamic-mission-technical-institute', 'Ahafo'),
  ('islamic-senior-high-wa', 'Islamic Senior High, Wa', true, now(), 'islamic-senior-high-wa', 'Upper West'),
  ('issa-technical-institute', 'Issa Technical Institute', true, now(), 'issa-technical-institute', 'Upper West'),
  ('j-a-kufuor-senior-high', 'J. A. Kufuor Senior High', true, now(), 'j-a-kufuor-senior-high', 'Ashanti'),
  ('j-a-kufour-stem-technical-school', 'J.A. Kufour Stem Technical School', true, now(), 'j-a-kufour-stem-technical-school', 'Ashanti'),
  ('j-e-a-mills-senior-high', 'J.E.A. Mills Senior High', true, now(), 'j-e-a-mills-senior-high', 'Central'),
  ('jachie-technical-institute', 'Jachie Technical Institute', true, now(), 'jachie-technical-institute', 'Ashanti'),
  ('jamiat-al-hidaya-islamic-girls', 'Jamiat Al-Hidaya Islamic Girls', true, now(), 'jamiat-al-hidaya-islamic-girls', 'Upper West'),
  ('janga-senior-high-tech', 'Janga Senior High/Tech', true, now(), 'janga-senior-high-tech', 'North East'),
  ('jim-bourton-mem-agric-senior-high', 'Jim Bourton Mem Agric. Senior High', true, now(), 'jim-bourton-mem-agric-senior-high', 'Volta'),
  ('jirapa-senior-high', 'Jirapa Senior High', true, now(), 'jirapa-senior-high', 'Upper West'),
  ('joy-standard-college', 'Joy Standard College', true, now(), 'joy-standard-college', 'Ashanti'),
  ('juaben-technical-institute', 'Juaben Technical Institute', true, now(), 'juaben-technical-institute', 'Ashanti'),
  ('juaso-senior-high-tech', 'Juaso Senior High/Tech', true, now(), 'juaso-senior-high-tech', 'Ashanti'),
  ('jubilee-senior-high', 'Jubilee Senior High', true, now(), 'jubilee-senior-high', 'Ashanti'),
  ('jukwa-senior-high-tech', 'Jukwa Senior High/Tech', true, now(), 'jukwa-senior-high-tech', 'Central'),
  ('kaakyi-technical-institute', 'Kaakyi Technical Institute', true, now(), 'kaakyi-technical-institute', 'Oti'),
  ('kadjebi-asato-senior-high', 'Kadjebi-Asato Senior High', true, now(), 'kadjebi-asato-senior-high', 'Oti'),
  ('kajaji-technical-institute', 'Kajaji Technical Institute', true, now(), 'kajaji-technical-institute', 'Bono East'),
  ('kaleo-senior-high-tech', 'Kaleo Senior High/Tech', true, now(), 'kaleo-senior-high-tech', 'Upper West'),
  ('kanda-technical-institute', 'Kanda Technical Institute', true, now(), 'kanda-technical-institute', 'Greater Accra'),
  ('kandiga-technical-institute', 'Kandiga Technical Institute', true, now(), 'kandiga-technical-institute', 'Upper East'),
  ('kaneshie-senior-high-tech', 'Kaneshie Senior High/Tech.', true, now(), 'kaneshie-senior-high-tech', 'Greater Accra'),
  ('kanjarga-comm-senior-high', 'Kanjarga Comm. Senior High', true, now(), 'kanjarga-comm-senior-high', 'Upper East'),
  ('karaga-senior-high', 'Karaga Senior High', true, now(), 'karaga-senior-high', 'Northern'),
  ('karni-technical-institute', 'Karni Technical Institute', true, now(), 'karni-technical-institute', 'Upper West'),
  ('kedzi-technical-institute', 'Kedzi Technical Institute', true, now(), 'kedzi-technical-institute', 'Volta'),
  ('ken-hammer-senior-high-tech-school', 'KEN HAMMER SENIOR HIGH TECH. SCHOOL', true, now(), 'ken-hammer-senior-high-tech-school', 'Bono'),
  ('kesse-basahyia-senior-high-school', 'Kesse Basahyia Senior High School', true, now(), 'kesse-basahyia-senior-high-school', 'Bono East'),
  ('keta-business-college', 'Keta Business College', true, now(), 'keta-business-college', 'Volta'),
  ('kete-krachi-senior-high-tech', 'Kete Krachi Senior High/Tech.', true, now(), 'kete-krachi-senior-high-tech', 'Oti'),
  ('kinbu-senior-high-tech', 'Kinbu Senior High/Tech', true, now(), 'kinbu-senior-high-tech', 'Greater Accra'),
  ('king-david-comm-college-kpong', 'KING DAVID COMM. COLLEGE, KPONG', true, now(), 'king-david-comm-college-kpong', 'Eastern'),
  ('kintampo-senior-high', 'Kintampo Senior High', true, now(), 'kintampo-senior-high', 'Bono East'),
  ('kintampo-technical-institute', 'Kintampo Technical Institute', true, now(), 'kintampo-technical-institute', 'Bono East'),
  ('klefe-technical-institute', 'Klefe Technical Institute', true, now(), 'klefe-technical-institute', 'Volta'),
  ('klikor-senior-high-tech', 'Klikor Senior High/Tech.', true, now(), 'klikor-senior-high-tech', 'Volta'),
  ('klo-agogo-senior-high-tech', 'Klo-Agogo Senior High/Tech', true, now(), 'klo-agogo-senior-high-tech', 'Eastern'),
  ('ko-senior-high', 'Ko Senior High', true, now(), 'ko-senior-high', 'Upper West'),
  ('koase-senior-high-tech', 'Koase Senior High/Tech', true, now(), 'koase-senior-high-tech', 'Bono'),
  ('kobina-ansah-shs', 'Kobina Ansah SHS', true, now(), 'kobina-ansah-shs', 'Central'),
  ('kofi-adjei-senior-high-tech', 'Kofi Adjei Senior High/Tech', true, now(), 'kofi-adjei-senior-high-tech', 'Ashanti'),
  ('koforidua-gratis-technical-institute', 'Koforidua GRATIS Technical Institute', true, now(), 'koforidua-gratis-technical-institute', 'Eastern'),
  ('kokoben-technical-institute', 'Kokoben Technical Institute', true, now(), 'kokoben-technical-institute', 'Ashanti'),
  ('komenda-senior-high-tech', 'Komenda Senior High/Tech.', true, now(), 'komenda-senior-high-tech', 'Central'),
  ('kongo-senior-high', 'Kongo Senior High', true, now(), 'kongo-senior-high', 'Upper East'),
  ('konkoma-technical-institute', 'Konkoma Technical Institute', true, now(), 'konkoma-technical-institute', 'Ashanti'),
  ('kpalwega-technical-institute', 'Kpalwega Technical Institute', true, now(), 'kpalwega-technical-institute', 'Upper East'),
  ('kpandai-senior-high', 'Kpandai Senior High', true, now(), 'kpandai-senior-high', 'Northern'),
  ('kpassa-senior-high-tech', 'Kpassa Senior High/Tech', true, now(), 'kpassa-senior-high-tech', 'Oti'),
  ('kpedze-senior-high', 'Kpedze Senior High', true, now(), 'kpedze-senior-high', 'Volta'),
  ('kpeve-senior-high-tech', 'Kpeve Senior High Tech', true, now(), 'kpeve-senior-high-tech', 'Volta'),
  ('kpone-comm-senior-high', 'Kpone Comm. Senior High', true, now(), 'kpone-comm-senior-high', 'Greater Accra'),
  ('kraboa-coaltar-presby-snr-high-tech', 'Kraboa-Coaltar Presby Snr. High/Tech.', true, now(), 'kraboa-coaltar-presby-snr-high-tech', 'Eastern'),
  ('krachi-senior-high', 'Krachi Senior High', true, now(), 'krachi-senior-high', 'Oti'),
  ('krankaman-senior-high', 'Krankaman Senior High', true, now(), 'krankaman-senior-high', 'Bono East'),
  ('krobo-comm-senior-high', 'Krobo Comm.Senior High', true, now(), 'krobo-comm-senior-high', 'Bono East'),
  ('kumasi-senior-high-tech', 'Kumasi Senior High/Tech', true, now(), 'kumasi-senior-high-tech', 'Ashanti'),
  ('kumbungu-senior-high', 'Kumbungu Senior High', true, now(), 'kumbungu-senior-high', 'Northern'),
  ('kumbungu-vocational-technical-institute', 'Kumbungu Vocational Technical Institute', true, now(), 'kumbungu-vocational-technical-institute', 'Northern'),
  ('kurofa-methodist-senior-high-tech', 'Kurofa Methodist Senior High Tech', true, now(), 'kurofa-methodist-senior-high-tech', 'Ashanti'),
  ('kusanaba-senior-high-school', 'Kusanaba Senior High School', true, now(), 'kusanaba-senior-high-school', 'Upper East'),
  ('kwabenya-comm-senior-high', 'Kwabenya Comm. Senior High', true, now(), 'kwabenya-comm-senior-high', 'Greater Accra'),
  ('kwahu-ridge-senior-high', 'Kwahu Ridge Senior High', true, now(), 'kwahu-ridge-senior-high', 'Eastern'),
  ('kwahu-tafo-senior-high', 'Kwahu Tafo Senior High', true, now(), 'kwahu-tafo-senior-high', 'Eastern'),
  ('kwame-danso-senior-high-tech', 'Kwame Danso Senior High/Tech', true, now(), 'kwame-danso-senior-high-tech', 'Bono East'),
  ('kwanyarko-senior-high', 'Kwanyarko Senior High', true, now(), 'kwanyarko-senior-high', 'Central'),
  ('kwaobaah-nyanoa-comm-senior-high', 'Kwaobaah Nyanoa Comm. Senior High', true, now(), 'kwaobaah-nyanoa-comm-senior-high', 'Eastern'),
  ('kwapong-technical-institute', 'Kwapong Technical Institute', true, now(), 'kwapong-technical-institute', 'Ahafo'),
  ('kwarteng-ankomah-senior-high', 'Kwarteng Ankomah Senior High', true, now(), 'kwarteng-ankomah-senior-high', 'Bono East'),
  ('kwegyir-aggrey-senior-high', 'Kwegyir Aggrey Senior High', true, now(), 'kwegyir-aggrey-senior-high', 'Central'),
  ('kyabobo-girls-school', 'Kyabobo Girls'' School', true, now(), 'kyabobo-girls-school', 'Oti'),
  ('kyekyewere-comm-senior-high-school', 'Kyekyewere Comm. Senior High School', true, now(), 'kyekyewere-comm-senior-high-school', 'Central'),
  ('kyem-amponsah-senior-high-school-fiapre', 'Kyem Amponsah Senior High School, Fiapre', true, now(), 'kyem-amponsah-senior-high-school-fiapre', 'Bono'),
  ('la-presby-senior-high', 'La Presby Senior High', true, now(), 'la-presby-senior-high', 'Greater Accra'),
  ('lamashegu-technical-institute', 'Lamashegu Technical Institute', true, now(), 'lamashegu-technical-institute', 'Northern'),
  ('lambussie-comm-senior-high-school', 'Lambussie Comm. Senior High School', true, now(), 'lambussie-comm-senior-high-school', 'Upper West'),
  ('langbinsi-senior-high-tech', 'Langbinsi Senior High/Tech', true, now(), 'langbinsi-senior-high-tech', 'North East'),
  ('lapaz-community-senior-high-school', 'Lapaz Community Senior High School', true, now(), 'lapaz-community-senior-high-school', 'Greater Accra'),
  ('larabanga-senior-high', 'Larabanga Senior High', true, now(), 'larabanga-senior-high', 'Savannah'),
  ('lashibi-comm-day', 'Lashibi Comm. Day', true, now(), 'lashibi-comm-day', 'Greater Accra'),
  ('leading-edge-islamic-girls-senior-high-school', 'LEADING-EDGE ISLAMIC GIRLS'' SENIOR HIGH SCHOOL', true, now(), 'leading-edge-islamic-girls-senior-high-school', 'Ashanti'),
  ('leklebi-senior-high', 'Leklebi Senior High', true, now(), 'leklebi-senior-high', 'Volta'),
  ('libermann-technical-institute', 'Libermann Technical Institute', true, now(), 'libermann-technical-institute', 'Western'),
  ('lighthouse-senior-high-school', 'LIGHTHOUSE SENIOR HIGH SCHOOL', true, now(), 'lighthouse-senior-high-school', 'Ashanti'),
  ('likpe-senior-high', 'Likpe Senior High', true, now(), 'likpe-senior-high', 'Oti'),
  ('loagri-technical-institute', 'Loagri Technical Institute', true, now(), 'loagri-technical-institute', 'North East'),
  ('loggu-comm-day-school', 'Loggu Comm. Day School', true, now(), 'loggu-comm-day-school', 'Upper West'),
  ('lolobi-technical-institute', 'Lolobi Technical Institute', true, now(), 'lolobi-technical-institute', 'Oti'),
  ('maame-krobo-comm-senior-high', 'Maame Krobo Comm. Senior High', true, now(), 'maame-krobo-comm-senior-high', 'Eastern'),
  ('mabang-senior-high-tech', 'Mabang Senior High/Tech', true, now(), 'mabang-senior-high-tech', 'Ashanti'),
  ('mampong-akwapim-senior-high-technical-for-the-deaf', 'Mampong Akwapim Senior High Technical for the Deaf', true, now(), 'mampong-akwapim-senior-high-technical-for-the-deaf', 'Ashanti'),
  ('mancell-girls-senior-high-tech', 'Mancell Girls'' Senior High/Tech.', true, now(), 'mancell-girls-senior-high-tech', 'Ashanti'),
  ('mando-senior-high-tech', 'Mando Senior High/Tech.', true, now(), 'mando-senior-high-tech', 'Central'),
  ('mangoase-senior-high', 'Mangoase Senior High', true, now(), 'mangoase-senior-high', 'Eastern'),
  ('mankessim-senior-high-tech', 'Mankessim Senior High/Tech', true, now(), 'mankessim-senior-high-tech', 'Central'),
  ('mankessim-technical-institute', 'Mankessim Technical Institute', true, now(), 'mankessim-technical-institute', 'Central'),
  ('mankranso-senior-high', 'Mankranso Senior High', true, now(), 'mankranso-senior-high', 'Ashanti'),
  ('manso-nkwanta-technical-institute', 'Manso Nkwanta Technical Institute', true, now(), 'manso-nkwanta-technical-institute', 'Ashanti'),
  ('manso-adubia-senior-high', 'Manso-Adubia Senior High', true, now(), 'manso-adubia-senior-high', 'Ashanti'),
  ('manso-amenfi-comm-day-school', 'Manso-Amenfi Comm. Day School', true, now(), 'manso-amenfi-comm-day-school', 'Western North'),
  ('manso-amenfi-technical-institute', 'Manso-Amenfi Technical Institute', true, now(), 'manso-amenfi-technical-institute', 'Western'),
  ('mansoman-senior-high', 'Mansoman Senior High', true, now(), 'mansoman-senior-high', 'Ashanti'),
  ('maranatha-business-senior-high-school', 'Maranatha Business Senior High School', true, now(), 'maranatha-business-senior-high-school', 'Bono'),
  ('mem-chemfre-comm-senior-high', 'Mem-Chemfre Comm. Senior High', true, now(), 'mem-chemfre-comm-senior-high', 'Eastern'),
  ('mepe-st-kizito-senior-high-tech', 'Mepe St. Kizito Senior High/Tech.', true, now(), 'mepe-st-kizito-senior-high-tech', 'Volta'),
  ('mercy-islamic-senior-high', 'MERCY ISLAMIC SENIOR HIGH', true, now(), 'mercy-islamic-senior-high', 'Greater Accra'),
  ('mesu-akompi-technical-institute', 'Mesu Akompi Technical Institute', true, now(), 'mesu-akompi-technical-institute', 'Western'),
  ('methodist-senior-high-sekondi', 'Methodist Senior High, Sekondi', true, now(), 'methodist-senior-high-sekondi', 'Western'),
  ('methodist-senior-high-tech-biadan', 'Methodist Senior High/Tech.,Biadan', true, now(), 'methodist-senior-high-tech-biadan', 'Bono'),
  ('mirigu-community-day-senior-high', 'Mirigu Community Day Senior High', true, now(), 'mirigu-community-day-senior-high', 'Upper East'),
  ('mist-senior-high-school', 'MIST SENIOR HIGH SCHOOL', true, now(), 'mist-senior-high-school', 'Bono'),
  ('mist-senior-high-school-oti', 'Mist Senior High School', true, now(), 'mist-senior-high-school-oti', 'Oti'),
  ('modern-senior-high-school-kpong', 'MODERN SENIOR HIGH SCHOOL, KPONG', true, now(), 'modern-senior-high-school-kpong', 'Eastern'),
  ('mokwaa-senior-high-school', 'Mokwaa Senior High School', true, now(), 'mokwaa-senior-high-school', 'Central'),
  ('moree-comm-senior-high', 'Moree Comm. Senior High', true, now(), 'moree-comm-senior-high', 'Central'),
  ('morning-star-senior-high-school', 'Morning Star Senior High School', true, now(), 'morning-star-senior-high-school', 'Bono East'),
  ('morso-senior-high-tech', 'Morso Senior High/Tech', true, now(), 'morso-senior-high-tech', 'Ashanti'),
  ('mount-hebron-college', 'MOUNT HEBRON COLLEGE', true, now(), 'mount-hebron-college', 'Central'),
  ('mpaha-comm-senior-high-school', 'Mpaha Comm. Senior High School', true, now(), 'mpaha-comm-senior-high-school', 'Savannah'),
  ('naab-azantilow-senior-high-tech', 'Naab Azantilow Senior High/Tech.', true, now(), 'naab-azantilow-senior-high-tech', 'Upper East'),
  ('naa-momori-technical-institute', 'Naa-Momori Technical Institute', true, now(), 'naa-momori-technical-institute', 'Upper West'),
  ('nabango-senior-high-tech', 'Nabango Senior High Tech', true, now(), 'nabango-senior-high-tech', 'Upper East'),
  ('nabango-technical-institute', 'Nabango Technical Institute', true, now(), 'nabango-technical-institute', 'Upper East'),
  ('najong-no-2-technical-institute', 'Najong No.2 Technical Institute', true, now(), 'najong-no-2-technical-institute', 'North East'),
  ('nakori-chansa-technical-institute', 'Nakori Chansa Technical Institute', true, now(), 'nakori-chansa-technical-institute', 'Upper West'),
  ('nakpanduri-senior-high', 'Nakpanduri Senior High', true, now(), 'nakpanduri-senior-high', 'North East'),
  ('nalerigu-technical-institute', 'Nalerigu Technical Institute', true, now(), 'nalerigu-technical-institute', 'North East'),
  ('namalteng-technical-institute', 'Namalteng Technical Institute', true, now(), 'namalteng-technical-institute', 'Upper East'),
  ('namong-senior-high-tech', 'Namong Senior High/Tech', true, now(), 'namong-senior-high-tech', 'Ashanti'),
  ('nana-ampontua-technical-institute', 'Nana Ampontua Technical Institute', true, now(), 'nana-ampontua-technical-institute', 'Ashanti'),
  ('nana-brentu-senior-high-tech', 'Nana Brentu Senior High/Tech', true, now(), 'nana-brentu-senior-high-tech', 'Western North'),
  ('nananom-senior-high-school', 'NANANOM SENIOR HIGH SCHOOL', true, now(), 'nananom-senior-high-school', 'Central'),
  ('nanton-senior-high-tech', 'Nanton Senior High/Tech', true, now(), 'nanton-senior-high-tech', 'Northern'),
  ('nasuan-senior-high-school', 'Nasuan Senior High School', true, now(), 'nasuan-senior-high-school', 'North East'),
  ('navrongo-technical-institute', 'Navrongo Technical Institute', true, now(), 'navrongo-technical-institute', 'Upper East'),
  ('nchumuruman-comm-day-senior-high', 'Nchumuruman Comm. Day Senior High', true, now(), 'nchumuruman-comm-day-senior-high', 'Oti'),
  ('ndewura-jakpa-senior-high-tech', 'Ndewura Jakpa Senior High/Tech.', true, now(), 'ndewura-jakpa-senior-high-tech', 'Savannah'),
  ('nerebehi-technical-institute', 'Nerebehi Technical Institute', true, now(), 'nerebehi-technical-institute', 'Ashanti'),
  ('new-abirem-afosu-senior-high', 'New Abirem/Afosu Senior High', true, now(), 'new-abirem-afosu-senior-high', 'Eastern'),
  ('new-ebu-technical-institute', 'New Ebu Technical Institute', true, now(), 'new-ebu-technical-institute', 'Central'),
  ('new-kokrompe-comm-senior-high', 'New Kokrompe Comm. Senior High', true, now(), 'new-kokrompe-comm-senior-high', 'Bono East'),
  ('new-longoro-comm-school-dega', 'New Longoro Comm.School (Dega)', true, now(), 'new-longoro-comm-school-dega', 'Bono East'),
  ('new-nsutam-senior-high-tech', 'New Nsutam Senior High/Tech', true, now(), 'new-nsutam-senior-high-tech', 'Eastern'),
  ('ngleshie-amanfro-senior-high', 'Ngleshie Amanfro Senior High', true, now(), 'ngleshie-amanfro-senior-high', 'Greater Accra'),
  ('ngleshie-amanfro-technical-institute', 'Ngleshie Amanfro Technical Institute', true, now(), 'ngleshie-amanfro-technical-institute', 'Greater Accra'),
  ('nima-technical-institute', 'Nima Technical Institute', true, now(), 'nima-technical-institute', 'Greater Accra'),
  ('nkawie-senior-high-tech', 'Nkawie Senior High/Tech', true, now(), 'nkawie-senior-high-tech', 'Ashanti'),
  ('nkenkansu-community-senior-high', 'Nkenkansu Community Senior High', true, now(), 'nkenkansu-community-senior-high', 'Ashanti'),
  ('nkonya-senior-high-school', 'Nkonya Senior High School', true, now(), 'nkonya-senior-high-school', 'Oti'),
  ('nkroful-agric-senior-high-tech', 'Nkroful Agric. Senior High/Tech', true, now(), 'nkroful-agric-senior-high-tech', 'Western'),
  ('nkwabeng-technical-institute', 'Nkwabeng Technical Institute', true, now(), 'nkwabeng-technical-institute', 'Bono East'),
  ('nkwanta-comm-senior-high-tech', 'Nkwanta Comm.Senior High/Tech', true, now(), 'nkwanta-comm-senior-high-tech', 'Oti'),
  ('nkwanta-senior-high', 'Nkwanta Senior High', true, now(), 'nkwanta-senior-high', 'Oti'),
  ('nkwatia-presby-senior-high-com', 'Nkwatia Presby Senior High/Com', true, now(), 'nkwatia-presby-senior-high-com', 'Eastern'),
  ('nkyeraa-senior-high-sch', 'Nkyeraa Senior High Sch.', true, now(), 'nkyeraa-senior-high-sch', 'Bono'),
  ('northern-star-senior-high', 'Northern Star Senior High', true, now(), 'northern-star-senior-high', 'Upper West'),
  ('nsawam-senior-high', 'Nsawam Senior High', true, now(), 'nsawam-senior-high', 'Eastern'),
  ('nsawora-edumafa-senior-high-school', 'Nsawora Edumafa Senior High School', true, now(), 'nsawora-edumafa-senior-high-school', 'Western North'),
  ('ntruboman-senior-high', 'Ntruboman Senior High', true, now(), 'ntruboman-senior-high', 'Oti'),
  ('nyankumasi-ahenkro-snr-high', 'Nyankumasi Ahenkro Snr. High', true, now(), 'nyankumasi-ahenkro-snr-high', 'Central'),
  ('nyanyanoman-senior-high-technical-school', 'Nyanyanoman Senior High/Technical School', true, now(), 'nyanyanoman-senior-high-technical-school', 'Central'),
  ('nyinahin-cath-senior-high', 'Nyinahin Cath. Senior High', true, now(), 'nyinahin-cath-senior-high', 'Ashanti'),
  ('nyohini-community-technical-institute', 'Nyohini Community Technical Institute', true, now(), 'nyohini-community-technical-institute', 'Northern'),
  ('nyong-technical-institute', 'Nyong Technical Institute', true, now(), 'nyong-technical-institute', 'Northern'),
  ('o-l-l-girls-senior-high', 'O.L.L. Girls Senior High', true, now(), 'o-l-l-girls-senior-high', 'Upper East'),
  ('obama-college', 'OBAMA COLLEGE', true, now(), 'obama-college', 'Central'),
  ('obrachire-senior-high-tech', 'Obrachire Senior High/Tech', true, now(), 'obrachire-senior-high-tech', 'Central'),
  ('obuasi-senior-high-tech', 'Obuasi Senior High/Tech', true, now(), 'obuasi-senior-high-tech', 'Ashanti'),
  ('odoben-senior-high', 'Odoben Senior High', true, now(), 'odoben-senior-high', 'Central'),
  ('odoku-boatemaa-educational-complex-senior-high', 'Odoku Boatemaa Educational Complex Senior High', true, now(), 'odoku-boatemaa-educational-complex-senior-high', 'Ashanti'),
  ('odupong-comm-day-school', 'Odupong Comm. Day School', true, now(), 'odupong-comm-day-school', 'Central'),
  ('offinso-technical-institute', 'Offinso Technical Institute', true, now(), 'offinso-technical-institute', 'Ashanti'),
  ('ofoase-senior-high-tech', 'Ofoase Senior High/Tech', true, now(), 'ofoase-senior-high-tech', 'Ashanti'),
  ('oguaa-senior-high-tech', 'Oguaa Senior High/Tech', true, now(), 'oguaa-senior-high-tech', 'Central'),
  ('ogyeedom-comm-snr-high-tech', 'Ogyeedom Comm.Snr High/Tech', true, now(), 'ogyeedom-comm-snr-high-tech', 'Central'),
  ('onwe-senior-high-school', 'Onwe Senior High School', true, now(), 'onwe-senior-high-school', 'Ashanti'),
  ('opoku-agyeman-senior-high-tech', 'Opoku Agyeman Senior High/Tech', true, now(), 'opoku-agyeman-senior-high-tech', 'Ashanti'),
  ('opportunities-industralisation-technical-inst', 'Opportunities Industralisation Technical Inst.', true, now(), 'opportunities-industralisation-technical-inst', 'Western'),
  ('opportunities-industrialization-tech-inst', 'Opportunities Industrialization Tech. Inst.', true, now(), 'opportunities-industrialization-tech-inst', 'Greater Accra'),
  ('osei-adutwum-senior-high', 'Osei Adutwum Senior High', true, now(), 'osei-adutwum-senior-high', 'Ashanti'),
  ('osino-presby-senior-high-tech', 'Osino Presby Senior High/Tech.', true, now(), 'osino-presby-senior-high-tech', 'Eastern'),
  ('osudoku-senior-high-tech', 'Osudoku Senior High/Tech.', true, now(), 'osudoku-senior-high-tech', 'Greater Accra'),
  ('otaakrom-technical-institute', 'Otaakrom Technical Institute', true, now(), 'otaakrom-technical-institute', 'Ashanti'),
  ('oti-senior-high-tech-sch', 'Oti Senior High/Tech Sch', true, now(), 'oti-senior-high-tech-sch', 'Oti'),
  ('otoo-memorial', 'Otoo Memorial', true, now(), 'otoo-memorial', 'Western'),
  ('owerriman-senior-high-tech', 'Owerriman Senior High/Tech', true, now(), 'owerriman-senior-high-tech', 'Ashanti'),
  ('oxford-business-senior-high-school', 'Oxford Business Senior High School', true, now(), 'oxford-business-senior-high-school', 'Bono'),
  ('paga-senior-high', 'Paga Senior High', true, now(), 'paga-senior-high', 'Upper East'),
  ('pakyi-applied-technology-institute', 'Pakyi Applied Technology Institute', true, now(), 'pakyi-applied-technology-institute', 'Ashanti'),
  ('parkoso-comm-senior-high', 'Parkoso Comm. Senior High', true, now(), 'parkoso-comm-senior-high', 'Ashanti'),
  ('peki-senior-high-technical', 'Peki Senior High/Technical', true, now(), 'peki-senior-high-technical', 'Volta'),
  ('pentecost-senior-high-kumasi', 'Pentecost Senior High, Kumasi', true, now(), 'pentecost-senior-high-kumasi', 'Ashanti'),
  ('pentecost-senior-high-technical-school', 'Pentecost Senior High/Technical School', true, now(), 'pentecost-senior-high-technical-school', 'Greater Accra'),
  ('piina-senior-high', 'Piina Senior High', true, now(), 'piina-senior-high', 'Upper West'),
  ('pishigu-senior-high-school', 'PISHIGU SENIOR HIGH SCHOOL', true, now(), 'pishigu-senior-high-school', 'Northern'),
  ('pong-tamale-senior-high', 'Pong-Tamale Senior High', true, now(), 'pong-tamale-senior-high', 'Northern'),
  ('potsin-t-i-ahm-senior-high', 'Potsin T.I. Ahm. Senior High', true, now(), 'potsin-t-i-ahm-senior-high', 'Central'),
  ('prampram-technical-institute', 'Prampram Technical Institute', true, now(), 'prampram-technical-institute', 'Greater Accra'),
  ('presby-boys-model-senior-high', 'Presby Boys Model Senior High', true, now(), 'presby-boys-model-senior-high', 'Eastern'),
  ('presby-girls-senior-high-school', 'Presby Girls Senior High School', true, now(), 'presby-girls-senior-high-school', 'Ashanti'),
  ('presby-senior-high-osu', 'Presby Senior High, Osu', true, now(), 'presby-senior-high-osu', 'Greater Accra'),
  ('presby-senior-high-suhum', 'Presby Senior High, Suhum', true, now(), 'presby-senior-high-suhum', 'Eastern'),
  ('presby-senior-high-tamale', 'Presby Senior High, Tamale', true, now(), 'presby-senior-high-tamale', 'Northern'),
  ('presby-senior-high-tema', 'Presby Senior High, Tema', true, now(), 'presby-senior-high-tema', 'Greater Accra'),
  ('presby-senior-high-teshie', 'Presby Senior High, Teshie', true, now(), 'presby-senior-high-teshie', 'Greater Accra'),
  ('presby-senior-high-tech-adukrom', 'Presby Senior High/Tech, Adukrom', true, now(), 'presby-senior-high-tech-adukrom', 'Eastern'),
  ('presby-senior-high-tech-kwamang', 'Presby Senior High/Tech, Kwamang', true, now(), 'presby-senior-high-tech-kwamang', 'Ashanti'),
  ('presby-senior-high-tech-larteh', 'Presby Senior High/Tech, Larteh', true, now(), 'presby-senior-high-tech-larteh', 'Eastern'),
  ('presby-shts-nankpanduri', 'Presby SHTS, Nankpanduri', true, now(), 'presby-shts-nankpanduri', 'North East'),
  ('prestea-senior-high-tech', 'Prestea Senior High/Tech', true, now(), 'prestea-senior-high-tech', 'Western'),
  ('prince-boateng-memorial-senior-high-school', 'Prince Boateng Memorial Senior High School', true, now(), 'prince-boateng-memorial-senior-high-school', 'Eastern'),
  ('prince-of-peace-girls', 'Prince Of Peace Girls', true, now(), 'prince-of-peace-girls', 'Ashanti'),
  ('purdue-scholars-college', 'Purdue Scholars College', true, now(), 'purdue-scholars-college', 'Greater Accra'),
  ('pusiga-comm-day-senior-high-sch', 'Pusiga Comm. Day Senior High Sch.', true, now(), 'pusiga-comm-day-senior-high-sch', 'Upper East'),
  ('queens-girls-senior-high-sefwi-awhiaso', 'Queens Girls'' Senior High, Sefwi Awhiaso', true, now(), 'queens-girls-senior-high-sefwi-awhiaso', 'Western North'),
  ('ramseyer-technical-institute', 'Ramseyer Technical Institute', true, now(), 'ramseyer-technical-institute', 'Ashanti'),
  ('regentropfen-senior-high-school', 'REGENTROPFEN SENIOR HIGH SCHOOL', true, now(), 'regentropfen-senior-high-school', 'Upper East'),
  ('rock-foundation-senior-high-school', 'ROCK FOUNDATION SENIOR HIGH SCHOOL', true, now(), 'rock-foundation-senior-high-school', 'Upper East'),
  ('royal-majesty-senior-high-school', 'Royal Majesty Senior High School', true, now(), 'royal-majesty-senior-high-school', 'Central'),
  ('s-d-a-senior-high-akim-sekyere', 'S.D.A. Senior High. Akim Sekyere', true, now(), 's-d-a-senior-high-akim-sekyere', 'Eastern'),
  ('saboba-e-p-senior-high', 'Saboba E.P. Senior High', true, now(), 'saboba-e-p-senior-high', 'Northern'),
  ('sabronum-methodist-senior-high-tech', 'Sabronum Methodist Senior High/Tech', true, now(), 'sabronum-methodist-senior-high-tech', 'Ashanti'),
  ('sakafia-islamic-senior-high', 'Sakafia Islamic Senior High', true, now(), 'sakafia-islamic-senior-high', 'Ashanti'),
  ('sakogu-senior-high-tech', 'Sakogu Senior High/Tech', true, now(), 'sakogu-senior-high-tech', 'North East'),
  ('salaga-senior-high', 'Salaga Senior High', true, now(), 'salaga-senior-high', 'Savannah'),
  ('salaga-t-i-ahmad-senior-high', 'Salaga T.I. Ahmad Senior High', true, now(), 'salaga-t-i-ahmad-senior-high', 'Savannah'),
  ('salaga-technical-institute', 'Salaga Technical Institute', true, now(), 'salaga-technical-institute', 'Savannah'),
  ('salvation-army-senior-high-akim-wenchi', 'Salvation Army Senior High, Akim Wenchi', true, now(), 'salvation-army-senior-high-akim-wenchi', 'Eastern'),
  ('sammo-senior-high', 'SAMMO SENIOR HIGH', true, now(), 'sammo-senior-high', 'Central'),
  ('samtet-oxford-senior-high-school', 'Samtet Oxford Senior High School', true, now(), 'samtet-oxford-senior-high-school', 'Central'),
  ('sandema-senior-high', 'Sandema Senior High', true, now(), 'sandema-senior-high', 'Upper East'),
  ('sandema-technical-institute', 'Sandema Technical Institute', true, now(), 'sandema-technical-institute', 'Upper East'),
  ('sang-comm-day-school', 'Sang Comm. Day School', true, now(), 'sang-comm-day-school', 'Northern'),
  ('sankor-senior-high-school', 'Sankor Senior High School', true, now(), 'sankor-senior-high-school', 'Western'),
  ('santa-esther-girls-senior-high', 'Santa Esther Girls'' Senior High', true, now(), 'santa-esther-girls-senior-high', 'Volta'),
  ('savelugu-senior-high', 'Savelugu Senior High', true, now(), 'savelugu-senior-high', 'Northern'),
  ('savelugu-technical-institute', 'Savelugu Technical Institute', true, now(), 'savelugu-technical-institute', 'Northern'),
  ('sawla-girls-vocational-institute', 'Sawla Girls Vocational Institute', true, now(), 'sawla-girls-vocational-institute', 'Savannah'),
  ('sawla-senior-high-sch', 'Sawla Senior High Sch.', true, now(), 'sawla-senior-high-sch', 'Savannah'),
  ('sda-shs-kenyasi', 'SDA SHS Kenyasi', true, now(), 'sda-shs-kenyasi', 'Ashanti'),
  ('sefwi-wiawso-senior-high-tech', 'Sefwi-Wiawso Senior High/Tech', true, now(), 'sefwi-wiawso-senior-high-tech', 'Western North'),
  ('sekondi-technical-institute', 'Sekondi Technical Institute', true, now(), 'sekondi-technical-institute', 'Western'),
  ('sekyere-kusi-senior-high-tech-school', 'Sekyere Kusi Senior High/Tech School', true, now(), 'sekyere-kusi-senior-high-tech-school', 'Ashanti'),
  ('senya-senior-high-school', 'Senya Senior High School', true, now(), 'senya-senior-high-school', 'Central'),
  ('seven-great-princes-academy-shs', 'Seven Great Princes Academy SHS', true, now(), 'seven-great-princes-academy-shs', 'Greater Accra'),
  ('shia-senior-hightechnical', 'Shia Senior HighTechnical', true, now(), 'shia-senior-hightechnical', 'Volta'),
  ('siraaj-deen-senior-high-school', 'Siraaj Deen Senior High School', true, now(), 'siraaj-deen-senior-high-school', 'Bono'),
  ('sirigu-senior-high', 'Sirigu Senior High', true, now(), 'sirigu-senior-high', 'Upper East'),
  ('social-welfare-girls-technical-institute', 'Social Welfare Girls'' Technical Institute', true, now(), 'social-welfare-girls-technical-institute', 'Central'),
  ('social-welfare-technical-institute-sunyani', 'Social Welfare Technical Institute, Sunyani', true, now(), 'social-welfare-technical-institute-sunyani', 'Bono'),
  ('sogakope-technial-institute', 'Sogakope Technial Institute', true, now(), 'sogakope-technial-institute', 'Volta'),
  ('sokode-senior-high-tech', 'Sokode Senior High/Tech', true, now(), 'sokode-senior-high-tech', 'Volta'),
  ('somanya-senior-high-tech-school', 'Somanya Senior High/Tech School', true, now(), 'somanya-senior-high-tech-school', 'Eastern'),
  ('sombo-senior-high', 'Sombo Senior High', true, now(), 'sombo-senior-high', 'Upper West'),
  ('some-senior-high', 'Some Senior High', true, now(), 'some-senior-high', 'Volta'),
  ('south-labone-girls-technical-institute', 'South Labone Girls Technical Institute', true, now(), 'south-labone-girls-technical-institute', 'Greater Accra'),
  ('spiritan-senior-high-tech', 'Spiritan Senior High/Tech', true, now(), 'spiritan-senior-high-tech', 'Ashanti'),
  ('st-augustine-technical-institute', 'St Augustine Technical Institute', true, now(), 'st-augustine-technical-institute', 'Upper West'),
  ('st-benedict-shs-sefwi-asawinso', 'St Benedict SHS, Sefwi Asawinso', true, now(), 'st-benedict-shs-sefwi-asawinso', 'Western'),
  ('st-sebastian-cath-senior-high', 'St Sebastian Cath. Senior High', true, now(), 'st-sebastian-cath-senior-high', 'Ashanti'),
  ('st-theresa-technical-institute', 'St Theresa Technical Institute', true, now(), 'st-theresa-technical-institute', 'Western'),
  ('st-theresa-s-technical-institute', 'St Theresa''s Technical Institute', true, now(), 'st-theresa-s-technical-institute', 'Oti'),
  ('st-andrews-shs', 'St. Andrews SHS', true, now(), 'st-andrews-shs', 'Greater Accra'),
  ('st-ann-s-technical-institute', 'St. Ann''s Technical Institute', true, now(), 'st-ann-s-technical-institute', 'Western'),
  ('st-anthony-of-padua-senior-high-tech', 'St. Anthony of Padua Senior High/Tech', true, now(), 'st-anthony-of-padua-senior-high-tech', 'Savannah'),
  ('st-anthony-senior-high-school', 'St. Anthony Senior High School', true, now(), 'st-anthony-senior-high-school', 'Eastern'),
  ('st-augustine-senior-high-school', 'St. Augustine Senior High School', true, now(), 'st-augustine-senior-high-school', 'Bono'),
  ('st-augustine-senior-high-tech-saan-charikpong', 'St. Augustine Senior High/Tech, Saan Charikpong', true, now(), 'st-augustine-senior-high-tech-saan-charikpong', 'Upper West'),
  ('st-augustine-s-senior-high-bogoso', 'St. Augustine''s Senior High, Bogoso', true, now(), 'st-augustine-s-senior-high-bogoso', 'Western'),
  ('st-benedict-senior-high-school', 'St. Benedict Senior High School', true, now(), 'st-benedict-senior-high-school', 'Bono East'),
  ('st-bernadettes-tech-voc-institute', 'St. Bernadettes Tech/Voc. Institute', true, now(), 'st-bernadettes-tech-voc-institute', 'Upper East'),
  ('st-catherine-girls-senior-high-school', 'St. Catherine Girls Senior High School', true, now(), 'st-catherine-girls-senior-high-school', 'Volta'),
  ('st-clare-s-technical-institute', 'St. Clare''s Technical Institute', true, now(), 'st-clare-s-technical-institute', 'Upper West'),
  ('st-fidelis-senior-high-tech', 'St. Fidelis Senior High/Tech', true, now(), 'st-fidelis-senior-high-tech', 'Eastern'),
  ('st-francis-seminary-senior-high-buoyem', 'St. Francis Seminary Senior High, Buoyem', true, now(), 'st-francis-seminary-senior-high-buoyem', 'Bono East'),
  ('st-george-s-senior-high-tech', 'St. George''s Senior High Tech.', true, now(), 'st-george-s-senior-high-tech', 'Ashanti'),
  ('st-gregory-catholic-senior-high-school', 'St. Gregory Catholic Senior High School', true, now(), 'st-gregory-catholic-senior-high-school', 'Central'),
  ('st-jerome-senior-high-abofour', 'St. Jerome Senior High, Abofour', true, now(), 'st-jerome-senior-high-abofour', 'Ashanti'),
  ('st-john-s-integrated-snr-high-tech', 'St. John''s Integrated Snr. High/Tech', true, now(), 'st-john-s-integrated-snr-high-tech', 'Upper East'),
  ('st-joseph-sem-senior-high-mampong', 'St. Joseph Sem/Senior High, Mampong', true, now(), 'st-joseph-sem-senior-high-mampong', 'Ashanti'),
  ('st-luke-inclusive-catholic-technical-institute', 'St. Luke Inclusive Catholic Technical Institute', true, now(), 'st-luke-inclusive-catholic-technical-institute', 'Western'),
  ('st-luke-shs', 'St. Luke SHS', true, now(), 'st-luke-shs', 'Central'),
  ('st-mary-s-technical-institute', 'St. Mary''s Technical Institute', true, now(), 'st-mary-s-technical-institute', 'Upper West'),
  ('st-mary-s-technical-institute-tamale', 'St. Mary''s Technical Institute,Tamale', true, now(), 'st-mary-s-technical-institute-tamale', 'Northern'),
  ('st-mary-s-voc-tech-inst', 'St. Mary''s Voc./Tech. Inst.', true, now(), 'st-mary-s-voc-tech-inst', 'Eastern'),
  ('st-matthew-technical-institute', 'St. Matthew Technical Institute', true, now(), 'st-matthew-technical-institute', 'Upper East'),
  ('st-michael-s-senior-high-akoase-nkawkaw', 'St. Michael''s Senior High, Akoase (Nkawkaw)', true, now(), 'st-michael-s-senior-high-akoase-nkawkaw', 'Eastern'),
  ('st-paul-s-senior-high-asakraka-kwahu', 'St. Paul''s Senior High, Asakraka Kwahu', true, now(), 'st-paul-s-senior-high-asakraka-kwahu', 'Eastern'),
  ('st-paul-s-senior-high-denu', 'St. Paul''s Senior High, Denu', true, now(), 'st-paul-s-senior-high-denu', 'Volta'),
  ('st-peters-mission-school', 'ST. PETERS MISSION SCHOOL', true, now(), 'st-peters-mission-school', 'Greater Accra'),
  ('st-prospers-college', 'St. Prospers College', true, now(), 'st-prospers-college', 'Volta'),
  ('st-richards-senior-high-school', 'ST. RICHARDS SENIOR HIGH SCHOOL', true, now(), 'st-richards-senior-high-school', 'Central'),
  ('st-stephen-s-presby-snr-high-tech-asiakwa', 'St. Stephen''s Presby Snr. High/Tech, Asiakwa', true, now(), 'st-stephen-s-presby-snr-high-tech-asiakwa', 'Eastern'),
  ('st-thomas-senior-high-tech', 'St. Thomas Senior High/Tech', true, now(), 'st-thomas-senior-high-tech', 'Eastern'),
  ('suntreso-technical-institute', 'Suntreso Technical Institute', true, now(), 'suntreso-technical-institute', 'Ashanti'),
  ('sunyani-methodist-technical-inst', 'Sunyani Methodist Technical Inst.', true, now(), 'sunyani-methodist-technical-inst', 'Bono'),
  ('swedru-sch-of-business', 'Swedru Sch. Of Business', true, now(), 'swedru-sch-of-business', 'Central'),
  ('takoradi-community-technical-institute', 'Takoradi Community Technical Institute', true, now(), 'takoradi-community-technical-institute', 'Western'),
  ('takoradi-islamic-shs', 'Takoradi Islamic SHS', true, now(), 'takoradi-islamic-shs', 'Western'),
  ('takoradi-senior-high', 'Takoradi Senior High', true, now(), 'takoradi-senior-high', 'Western'),
  ('takpo-senior-high-sch', 'Takpo Senior High Sch.', true, now(), 'takpo-senior-high-sch', 'Upper West'),
  ('takrowase-comm-senior-high', 'Takrowase Comm. Senior High', true, now(), 'takrowase-comm-senior-high', 'Eastern'),
  ('tanyigbe-senior-high', 'Tanyigbe Senior High', true, now(), 'tanyigbe-senior-high', 'Volta'),
  ('tapaman-senior-high-tech', 'Tapaman Senior High/Tech', true, now(), 'tapaman-senior-high-tech', 'Oti'),
  ('tatale-technical-institute', 'Tatale Technical Institute', true, now(), 'tatale-technical-institute', 'Northern'),
  ('taviefe-senior-high', 'Taviefe Senior High', true, now(), 'taviefe-senior-high', 'Volta'),
  ('techiman-technical-institute', 'Techiman Technical Institute', true, now(), 'techiman-technical-institute', 'Bono East'),
  ('tema-manhean-senior-high-tech', 'Tema Manhean Senior High/Tech', true, now(), 'tema-manhean-senior-high-tech', 'Greater Accra'),
  ('tema-meth-day-senior-high', 'Tema Meth. Day Senior High', true, now(), 'tema-meth-day-senior-high', 'Greater Accra'),
  ('tempane-senior-high', 'Tempane Senior High', true, now(), 'tempane-senior-high', 'Upper East'),
  ('terchire-senior-high', 'Terchire Senior High', true, now(), 'terchire-senior-high', 'Ahafo'),
  ('teshie-tech-instittute', 'Teshie Tech. Instittute', true, now(), 'teshie-tech-instittute', 'Greater Accra'),
  ('tetrefu-technical-institute', 'Tetrefu Technical Institute', true, now(), 'tetrefu-technical-institute', 'Ashanti'),
  ('three-town-senior-high', 'Three Town Senior High', true, now(), 'three-town-senior-high', 'Volta'),
  ('tibani-technical-institute', 'Tibani Technical Institute', true, now(), 'tibani-technical-institute', 'Upper West'),
  ('tijjaniya-senior-high', 'Tijjaniya Senior High', true, now(), 'tijjaniya-senior-high', 'Ashanti'),
  ('toh-kpalime-technical-institute', 'Toh-Kpalime Technical Institute', true, now(), 'toh-kpalime-technical-institute', 'Volta'),
  ('tolon-senior-high', 'Tolon Senior High', true, now(), 'tolon-senior-high', 'Northern'),
  ('tongo-senior-high-tech', 'Tongo Senior High/Tech', true, now(), 'tongo-senior-high-tech', 'Upper East'),
  ('tsc-technical-institute-asankragwa', 'TSC Technical Institute - Asankragwa', true, now(), 'tsc-technical-institute-asankragwa', 'Western'),
  ('tsc-technical-institute-bibiani', 'TSC Technical Institute - Bibiani', true, now(), 'tsc-technical-institute-bibiani', 'Western North'),
  ('tsc-technical-institute-garu', 'TSC Technical Institute - Garu', true, now(), 'tsc-technical-institute-garu', 'Upper East'),
  ('tsc-technical-institute-half-assini', 'TSC Technical Institute - Half Assini', true, now(), 'tsc-technical-institute-half-assini', 'Western'),
  ('tsc-technical-institute-kassena-nankana', 'TSC Technical Institute -Kassena Nankana', true, now(), 'tsc-technical-institute-kassena-nankana', 'Upper East'),
  ('tsc-technical-institute-asamankese', 'TSC Technical Institute, Asamankese', true, now(), 'tsc-technical-institute-asamankese', 'Eastern'),
  ('tsc-technical-institute-assin-edubiase', 'TSC Technical Institute, Assin Edubiase', true, now(), 'tsc-technical-institute-assin-edubiase', 'Central'),
  ('tsc-technical-institute-awutu-breku', 'TSC Technical Institute, Awutu Breku', true, now(), 'tsc-technical-institute-awutu-breku', 'Central'),
  ('tsc-technical-institute-bechem', 'TSC Technical Institute, Bechem', true, now(), 'tsc-technical-institute-bechem', 'Ahafo'),
  ('tsc-technical-institute-bekwai', 'TSC Technical Institute, Bekwai', true, now(), 'tsc-technical-institute-bekwai', 'Ashanti'),
  ('tsc-technical-institute-donkorkrom', 'TSC Technical Institute, Donkorkrom', true, now(), 'tsc-technical-institute-donkorkrom', 'Eastern'),
  ('tsc-technical-institute-dormaa-ahenkro', 'TSC Technical Institute, Dormaa Ahenkro', true, now(), 'tsc-technical-institute-dormaa-ahenkro', 'Bono'),
  ('tsc-technical-institute-drobo', 'TSC Technical Institute, Drobo', true, now(), 'tsc-technical-institute-drobo', 'Bono'),
  ('tsc-technical-institute-konongo', 'TSC Technical Institute, Konongo', true, now(), 'tsc-technical-institute-konongo', 'Ashanti'),
  ('tsc-technical-institute-mampong', 'TSC Technical Institute, Mampong', true, now(), 'tsc-technical-institute-mampong', 'Ashanti'),
  ('tsc-technical-institute-nadowli-kaleo', 'TSC Technical Institute, Nadowli - Kaleo', true, now(), 'tsc-technical-institute-nadowli-kaleo', 'Upper West'),
  ('tsc-technical-institute-sekyere-kumawu', 'TSC Technical Institute, Sekyere Kumawu', true, now(), 'tsc-technical-institute-sekyere-kumawu', 'Ashanti'),
  ('tsiame-senior-high', 'Tsiame Senior High', true, now(), 'tsiame-senior-high', 'Volta'),
  ('tsibu-technical-institute', 'Tsibu Technical Institute', true, now(), 'tsibu-technical-institute', 'Volta'),
  ('tsito-senior-high-tech', 'Tsito Senior High/Tech', true, now(), 'tsito-senior-high-tech', 'Volta'),
  ('tuba-islamic-senior-high-school', 'Tuba Islamic Senior High School', true, now(), 'tuba-islamic-senior-high-school', 'Greater Accra'),
  ('tumu-senior-high-tech', 'Tumu Senior High/Tech.', true, now(), 'tumu-senior-high-tech', 'Upper West'),
  ('tuna-senior-high-tech', 'Tuna Senior High/Tech.', true, now(), 'tuna-senior-high-tech', 'Savannah'),
  ('tupaso-senior-high-school', 'Tupaso Senior High School', true, now(), 'tupaso-senior-high-school', 'Upper West'),
  ('tutu-methodist-technical-institute', 'Tutu Methodist Technical Institute', true, now(), 'tutu-methodist-technical-institute', 'Eastern'),
  ('tweapease-senior-high-school', 'Tweapease Senior High School', true, now(), 'tweapease-senior-high-school', 'Ashanti'),
  ('twedie-technical-institute', 'Twedie Technical Institute', true, now(), 'twedie-technical-institute', 'Ashanti'),
  ('twereku-ampem-senior-high-school', 'Twereku Ampem Senior High School', true, now(), 'twereku-ampem-senior-high-school', 'Ahafo'),
  ('ullo-senior-high', 'Ullo Senior High', true, now(), 'ullo-senior-high', 'Upper West'),
  ('uthman-bin-affan-islamic-shs', 'Uthman Bin Affan Islamic SHS', true, now(), 'uthman-bin-affan-islamic-shs', 'Western'),
  ('uthmaniya-senior-high-tafo', 'Uthmaniya Senior High, Tafo', true, now(), 'uthmaniya-senior-high-tafo', 'Ashanti'),
  ('vakpo-senior-high-tech', 'Vakpo Senior High/Tech', true, now(), 'vakpo-senior-high-tech', 'Volta'),
  ('ve-comm-senior-high', 'Ve Comm. Senior High', true, now(), 've-comm-senior-high', 'Volta'),
  ('ve-golokwati-technical-institute', 'Ve- Golokwati Technical Institute', true, now(), 've-golokwati-technical-institute', 'Volta'),
  ('vision-obama-senior-high', 'VISION OBAMA SENIOR HIGH', true, now(), 'vision-obama-senior-high', 'Bono East'),
  ('vittoria-business-college', 'VITTORIA BUSINESS COLLEGE', true, now(), 'vittoria-business-college', 'Bono East'),
  ('volo-comm-senior-high', 'Volo Comm. Senior High', true, now(), 'volo-comm-senior-high', 'Volta'),
  ('volta-senior-high-school', 'Volta Senior High School', true, now(), 'volta-senior-high-school', 'Volta'),
  ('volta-tech-inst', 'Volta Tech Inst', true, now(), 'volta-tech-inst', 'Volta'),
  ('wa-senior-high-tech', 'Wa Senior High/Tech.', true, now(), 'wa-senior-high-tech', 'Upper West'),
  ('walewale-senior-high', 'Walewale Senior High', true, now(), 'walewale-senior-high', 'North East'),
  ('walewale-technical-institute', 'Walewale Technical Institute', true, now(), 'walewale-technical-institute', 'North East'),
  ('wallahs-academy-shs', 'Wallahs Academy SHS', true, now(), 'wallahs-academy-shs', 'Volta'),
  ('wamanafo-senior-high-tech', 'Wamanafo Senior High/Tech', true, now(), 'wamanafo-senior-high-tech', 'Bono'),
  ('wapuli-comm-senior-high', 'Wapuli Comm. Senior High', true, now(), 'wapuli-comm-senior-high', 'Northern'),
  ('wechiau-community-day-technical-institute', 'Wechiau Community Day Technical Institute', true, now(), 'wechiau-community-day-technical-institute', 'Upper West'),
  ('wesley-high-school-bekwai', 'Wesley High School, Bekwai', true, now(), 'wesley-high-school-bekwai', 'Ashanti'),
  ('westfield-bridge-college', 'Westfield Bridge College', true, now(), 'westfield-bridge-college', 'Greater Accra'),
  ('westphalian-senior-high-school', 'WESTPHALIAN SENIOR HIGH SCHOOL', true, now(), 'westphalian-senior-high-school', 'Ashanti'),
  ('weta-senior-high-tech', 'Weta Senior High/Tech.', true, now(), 'weta-senior-high-tech', 'Volta'),
  ('wiafe-akenten-presby-senior-high', 'Wiafe Akenten Presby Senior High', true, now(), 'wiafe-akenten-presby-senior-high', 'Ashanti'),
  ('wiaga-comm-senior-high', 'Wiaga Comm. Senior High', true, now(), 'wiaga-comm-senior-high', 'Upper East'),
  ('winneba-zion-girls-senior-high-school', 'Winneba Zion Girls Senior High School', true, now(), 'winneba-zion-girls-senior-high-school', 'Central'),
  ('wioso-shs', 'WIOSO SHS', true, now(), 'wioso-shs', 'Ashanti'),
  ('woe-technical-institute', 'Woe Technical Institute', true, now(), 'woe-technical-institute', 'Volta'),
  ('worawora-senior-high', 'Worawora Senior High', true, now(), 'worawora-senior-high', 'Oti'),
  ('wovenu-senior-high-technical', 'Wovenu Senior High Technical', true, now(), 'wovenu-senior-high-technical', 'Volta'),
  ('wulensi-senior-high', 'Wulensi Senior High', true, now(), 'wulensi-senior-high', 'Northern'),
  ('wulugu-senior-high', 'Wulugu Senior High', true, now(), 'wulugu-senior-high', 'North East'),
  ('yaa-pokua-technical-institute', 'Yaa Pokua Technical Institute', true, now(), 'yaa-pokua-technical-institute', 'Ashanti'),
  ('yabram-comm-day-school', 'Yabram Comm. Day School', true, now(), 'yabram-comm-day-school', 'Oti'),
  ('yagaba-senior-high-school', 'Yagaba Senior High School', true, now(), 'yagaba-senior-high-school', 'North East'),
  ('yilo-krobo-senior-high-com', 'Yilo Krobo Senior High/Com', true, now(), 'yilo-krobo-senior-high-com', 'Eastern'),
  ('yizesi-senior-high-school', 'Yizesi Senior High School', true, now(), 'yizesi-senior-high-school', 'North East'),
  ('yunyoo-senior-high-school', 'Yunyoo Senior High School', true, now(), 'yunyoo-senior-high-school', 'North East'),
  ('zabzugu-senior-high', 'Zabzugu Senior High', true, now(), 'zabzugu-senior-high', 'Northern'),
  ('zabzugu-technical-institute', 'Zabzugu Technical Institute', true, now(), 'zabzugu-technical-institute', 'Northern'),
  ('ziavi-senior-high-tech', 'Ziavi Senior High/Tech', true, now(), 'ziavi-senior-high-tech', 'Volta'),
  ('zion-senior-high', 'Zion Senior High', true, now(), 'zion-senior-high', 'Volta'),
  ('ziope-senior-high-sch', 'Ziope Senior High Sch.', true, now(), 'ziope-senior-high-sch', 'Volta'),
  ('zorkor-senior-high', 'Zorkor Senior High', true, now(), 'zorkor-senior-high', 'Upper East'),
  ('zuarungu-senior-high', 'Zuarungu Senior High', true, now(), 'zuarungu-senior-high', 'Upper East'),
  ('zugu-dabogni-technical-institute', 'Zugu Dabogni Technical Institute', true, now(), 'zugu-dabogni-technical-institute', 'Northern')
on conflict (slug) do update
set name = excluded.name,
    is_active = true,
    code = excluded.code,
    region = excluded.region;
