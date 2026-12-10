-- =====================================================================
--  Staff Hub: database setup for Supabase
--  Run this ONCE: Supabase > SQL Editor > New query > paste > Run.
--
--  BEFORE YOU RUN IT: scroll to the very bottom ("YOUR OWN ACCOUNT")
--  and type your employee number and your name between the quotes.
--
--  What it makes:
--    tables     employees, linkcodes, leave, decisions, changelog,
--               config, showrooms, sales, targets, reasons
--    rules      who may read and change each table (Row Level Security)
--    functions  first sign-in with a one-time code, and sign-in lookup
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 0. A private place for helper functions (not reachable from the web)
-- ---------------------------------------------------------------------
create schema if not exists app;
revoke all on schema app from public;
grant usage on schema app to authenticated;

-- ---------------------------------------------------------------------
-- 1. Tables
--    Each row keeps Staff Hub's record as it is today (the "data"
--    column). A few fields are copied out into their own columns
--    automatically, so the access rules can check them.
-- ---------------------------------------------------------------------

-- Staff records (one row per person)
create table public.employees (
  eid        text primary key,
  data       jsonb not null default '{}'::jsonb,
  emp_no     text generated always as (nullif(btrim(data->>'empNo'), '')) stored,
  user_id    text generated always as (nullif(data->>'userId', '')) stored,
  role       text generated always as (coalesce(nullif(data->>'role', ''), 'staff')) stored,
  manager_id text generated always as (nullif(data->>'managerId', '')) stored,
  dept       text generated always as (nullif(data->>'dept', '')) stored,
  showroom   text generated always as (nullif(data->>'showroom', '')) stored,
  sales_name text generated always as (nullif(data->>'salesName', '')) stored,
  active     boolean generated always as ((data->'active') is distinct from 'false'::jsonb) stored,
  updated_at timestamptz not null default now(),
  constraint employees_role_ok check (role in ('staff','manager','hr','director','admin'))
);
create unique index employees_emp_no_key on public.employees (lower(emp_no)) where emp_no is not null;
create unique index employees_user_id_key on public.employees (user_id) where user_id is not null;
create index employees_manager_idx on public.employees (manager_id);

-- One-time first sign-in codes (HR hands these out)
create table public.linkcodes (
  eid        text primary key references public.employees(eid) on delete cascade,
  data       jsonb not null default '{}'::jsonb,   -- {"code": "ABC234"}
  fails      int not null default 0,               -- wrong guesses; 5 locks the code
  updated_at timestamptz not null default now()
);

-- Leave: one row per person, holding all of their requests
create table public.leave (
  id         text primary key,                      -- the person's sign-in id
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

-- Approve / decline decisions, one row per request
create table public.decisions (
  id         text primary key,
  data       jsonb not null default '{}'::jsonb,
  owner_uid  text generated always as (nullif(data->>'uid', '')) stored,
  updated_at timestamptz not null default now()
);
create index decisions_owner_idx on public.decisions (owner_uid);

-- Change log (who changed what). Rows can be added, never edited.
create table public.changelog (
  id         text primary key,
  data       jsonb not null default '{}'::jsonb,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

-- Settings: 'leave' (leave rules), 'holidays', 'scheme' (bonus scheme)
create table public.config (
  id         text primary key check (id in ('leave','holidays','scheme')),
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

-- Showrooms and their sales
create table public.showrooms (
  id         text primary key,                      -- showroom short name (slug)
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create table public.sales (
  id         text primary key,                      -- 'slug~YYYY-MM'
  data       jsonb not null default '{}'::jsonb,
  showroom   text generated always as (split_part(id, '~', 1)) stored,
  updated_at timestamptz not null default now()
);
create table public.targets (
  id         text primary key,                      -- 'slug~YYYY-MM'
  data       jsonb not null default '{}'::jsonb,
  showroom   text generated always as (split_part(id, '~', 1)) stored,
  updated_at timestamptz not null default now()
);
create table public.reasons (
  id         text primary key,
  data       jsonb not null default '{}'::jsonb,
  showroom   text generated always as (nullif(data->>'showroom', '')) stored,
  person     text generated always as (nullif(data->>'person', '')) stored,
  updated_at timestamptz not null default now()
);
create index reasons_showroom_idx on public.reasons (showroom);

-- ---------------------------------------------------------------------
-- 2. Helper checks used by the rules
--    "security definer" lets them look up the signed-in person's staff
--    record without tripping over the rules themselves.
-- ---------------------------------------------------------------------

-- The signed-in person's own staff record (only if linked and active)
create function app.me() returns public.employees
language sql stable security definer set search_path = '' as $$
  select e.* from public.employees e
  where e.user_id = (select auth.uid())::text and e.active
  limit 1
$$;

create function app.my_role() returns text
language sql stable security definer set search_path = '' as $$
  select (app.me()).role
$$;

create function app.is_member() returns boolean
language sql stable security definer set search_path = '' as $$
  select app.my_role() is not null
$$;

-- HR powers: HR, Director, Administrator
create function app.is_hr() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(app.my_role() in ('hr','director','admin'), false)
$$;

-- Boss powers: Director, Administrator
create function app.is_dir() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(app.my_role() in ('director','admin'), false)
$$;

create function app.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(app.my_role() = 'admin', false)
$$;

-- Is this supervisor power switched on for me? (approve, calendar, sales, upload)
-- Anyone who is not a supervisor is unaffected.
create function app.my_perm(k text) returns boolean
language sql stable security definer set search_path = '' as $$
  select case
    when m.eid is null then false
    when m.role <> 'manager' then true
    else (m.data->'perms'->k) is distinct from 'false'::jsonb
  end
  from (select (app.me()).*) m
$$;

-- May I see this person's leave? (owner_uid = their sign-in id)
create function app.can_see_leave(owner_uid text) returns boolean
language sql stable security definer set search_path = '' as $$
  select
    owner_uid = (select auth.uid())::text
    or app.is_hr()
    or exists (
      select 1
      from public.employees e, (select (app.me()).*) m
      where m.role = 'manager'
        and e.user_id = owner_uid
        and (
          (e.manager_id = m.eid and (app.my_perm('approve') or app.my_perm('calendar')))
          or (m.dept is not null and e.dept = m.dept and app.my_perm('calendar'))
        )
    )
$$;

-- May I approve or decline this person's leave?
create function app.can_decide(owner_uid text) returns boolean
language sql stable security definer set search_path = '' as $$
  select
    app.is_hr()
    or exists (
      select 1
      from public.employees e, (select (app.me()).*) m
      where m.role = 'manager'
        and e.user_id = owner_uid
        and e.manager_id = m.eid
        and app.my_perm('approve')
    )
$$;

-- May I add or edit a staff record with this role?
--   Administrator: anyone.  Director: anyone except Administrators.
--   HR: Staff, Supervisors and HR only.
create function app.can_manage_role(target_role text) returns boolean
language sql stable security definer set search_path = '' as $$
  select case app.my_role()
    when 'admin'    then true
    when 'director' then target_role <> 'admin'
    when 'hr'       then target_role in ('staff','manager','hr')
    else false
  end
$$;

-- Showroom access
create function app.can_read_showroom(slug text) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_dir() or coalesce((app.me()).showroom = slug, false)
$$;

create function app.can_upload(slug text) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_dir()
      or coalesce(app.my_role() = 'manager' and (app.me()).showroom = slug and app.my_perm('upload'), false)
$$;

create function app.can_target(slug text) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_dir()
      or coalesce(app.my_role() = 'manager' and (app.me()).showroom = slug and app.my_perm('sales'), false)
$$;

grant execute on all functions in schema app to authenticated;

-- ---------------------------------------------------------------------
-- 3. Safety checks that run on every save
-- ---------------------------------------------------------------------

-- Keep updated_at current
create function app.touch() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array['employees','linkcodes','leave','decisions','config','showrooms','sales','targets','reasons'] loop
    execute format('create trigger touch before update on public.%I for each row execute function app.touch()', t);
  end loop;
end $$;

-- Only HR, Director or Administrator may write the HR part of a
-- decision, or cancel one. Supervisors can only write their own part.
create function app.guard_decision() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  old_data jsonb := case when tg_op = 'UPDATE' then old.data else '{}'::jsonb end;
begin
  if not app.is_hr() then
    if (new.data->'hr') is distinct from (old_data->'hr')
       or (new.data->'cancelled') is distinct from (old_data->'cancelled') then
      raise exception 'Only HR can make the final decision or cancel leave.';
    end if;
  end if;
  return new;
end $$;
create trigger guard_decision before insert or update on public.decisions
  for each row execute function app.guard_decision();

-- Nobody but HR/Director/Admin may link a staff record to a sign-in by
-- hand; normal linking goes through the first sign-in code below.
-- (Covered by the employees rules: only those roles can edit employees.)

-- ---------------------------------------------------------------------
-- 4. Who may read and change what (Row Level Security)
-- ---------------------------------------------------------------------
alter table public.employees enable row level security;
alter table public.linkcodes enable row level security;
alter table public.leave     enable row level security;
alter table public.decisions enable row level security;
alter table public.changelog enable row level security;
alter table public.config    enable row level security;
alter table public.showrooms enable row level security;
alter table public.sales     enable row level security;
alter table public.targets   enable row level security;
alter table public.reasons   enable row level security;

-- employees: every signed-in staff member can see the staff list
-- (names, departments, who approves whom). HR and up can change it,
-- within their limits.
create policy employees_read on public.employees for select to authenticated
  using (app.is_member());
create policy employees_add on public.employees for insert to authenticated
  with check (app.can_manage_role(role));
create policy employees_edit on public.employees for update to authenticated
  using (app.can_manage_role(role)) with check (app.can_manage_role(role));
create policy employees_remove on public.employees for delete to authenticated
  using (app.can_manage_role(role));

-- linkcodes: HR and up only
create policy linkcodes_all on public.linkcodes for all to authenticated
  using (app.is_hr()) with check (app.is_hr());

-- leave: your own; your supervisor (team / department); HR and up
create policy leave_read on public.leave for select to authenticated
  using (app.can_see_leave(id));
create policy leave_add on public.leave for insert to authenticated
  with check (app.is_member() and (id = (select auth.uid())::text or app.is_hr()));
create policy leave_edit on public.leave for update to authenticated
  using (id = (select auth.uid())::text or app.is_hr())
  with check (app.is_member() and (id = (select auth.uid())::text or app.is_hr()));
create policy leave_remove on public.leave for delete to authenticated
  using (app.is_hr());

-- decisions: seen by whoever can see the leave; made by the approver or HR
create policy decisions_read on public.decisions for select to authenticated
  using (app.can_see_leave(owner_uid));
create policy decisions_add on public.decisions for insert to authenticated
  with check (app.can_decide(owner_uid));
create policy decisions_edit on public.decisions for update to authenticated
  using (app.can_decide(owner_uid)) with check (app.can_decide(owner_uid));

-- changelog: anyone on staff may add a line; HR and up may read it
create policy changelog_read on public.changelog for select to authenticated
  using (app.is_hr());
create policy changelog_add on public.changelog for insert to authenticated
  with check (app.is_member() and created_by = (select auth.uid()));

-- config: everyone on staff reads; HR changes leave rules and holidays;
-- Director/Administrator change the bonus scheme
create policy config_read on public.config for select to authenticated
  using (app.is_member());
create policy config_add on public.config for insert to authenticated
  with check (case when id = 'scheme' then app.is_dir() else app.is_hr() end);
create policy config_edit on public.config for update to authenticated
  using (case when id = 'scheme' then app.is_dir() else app.is_hr() end)
  with check (case when id = 'scheme' then app.is_dir() else app.is_hr() end);

-- showrooms: staff see their own showroom, bosses see all
create policy showrooms_read on public.showrooms for select to authenticated
  using (app.can_read_showroom(id));
create policy showrooms_add on public.showrooms for insert to authenticated
  with check (app.can_upload(id));
create policy showrooms_edit on public.showrooms for update to authenticated
  using (app.can_upload(id)) with check (app.can_upload(id));
create policy showrooms_remove on public.showrooms for delete to authenticated
  using (app.is_dir());

-- sales: read by people of that showroom; written by its supervisor (upload power) or bosses
create policy sales_read on public.sales for select to authenticated
  using (app.can_read_showroom(showroom));
create policy sales_add on public.sales for insert to authenticated
  with check (app.can_upload(showroom));
create policy sales_edit on public.sales for update to authenticated
  using (app.can_upload(showroom)) with check (app.can_upload(showroom));
create policy sales_remove on public.sales for delete to authenticated
  using (app.is_dir());

-- targets: read by people of that showroom; set by its supervisor (sales power) or bosses
create policy targets_read on public.targets for select to authenticated
  using (app.can_read_showroom(showroom));
create policy targets_add on public.targets for insert to authenticated
  with check (app.can_target(showroom));
create policy targets_edit on public.targets for update to authenticated
  using (app.can_target(showroom)) with check (app.can_target(showroom));
create policy targets_remove on public.targets for delete to authenticated
  using (app.is_dir());

-- reasons (notes on missed days): a salesperson writes their own;
-- the showroom's supervisor and bosses see and write all of that showroom's
create policy reasons_read on public.reasons for select to authenticated
  using (app.can_upload(showroom) or app.can_target(showroom)
         or (app.can_read_showroom(showroom) and person = (app.me()).sales_name));
create policy reasons_add on public.reasons for insert to authenticated
  with check (app.can_upload(showroom) or app.can_target(showroom)
              or (app.can_read_showroom(showroom) and person = (app.me()).sales_name));
create policy reasons_edit on public.reasons for update to authenticated
  using (app.can_upload(showroom) or app.can_target(showroom)
         or (app.can_read_showroom(showroom) and person = (app.me()).sales_name))
  with check (app.can_upload(showroom) or app.can_target(showroom)
              or (app.can_read_showroom(showroom) and person = (app.me()).sales_name));

-- ---------------------------------------------------------------------
-- 5. Table access for the web page
--    (This project does not grant access to new tables automatically,
--     so we grant exactly what is needed. Nothing at all for visitors
--     who are not signed in.)
-- ---------------------------------------------------------------------
revoke all on public.employees, public.linkcodes, public.leave, public.decisions,
              public.changelog, public.config, public.showrooms, public.sales,
              public.targets, public.reasons
  from anon, authenticated;

grant select, insert, update, delete on public.employees to authenticated;
grant select, insert, update, delete on public.linkcodes to authenticated;
grant select, insert, update, delete on public.leave     to authenticated;
grant select, insert, update         on public.decisions to authenticated;
grant select, insert                 on public.changelog to authenticated;
grant select, insert, update         on public.config    to authenticated;
grant select, insert, update, delete on public.showrooms to authenticated;
grant select, insert, update, delete on public.sales     to authenticated;
grant select, insert, update, delete on public.targets   to authenticated;
grant select, insert, update         on public.reasons   to authenticated;

-- ---------------------------------------------------------------------
-- 6. Sign-in helpers the web page calls
-- ---------------------------------------------------------------------

-- Makes a 6-letter one-time code (no 0/O or 1/I to avoid mix-ups)
create function app.new_code() returns text
language plpgsql volatile set search_path = '' as $$
declare
  v_chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_code  text := '';
begin
  for i in 1..6 loop
    v_code := v_code || substr(v_chars, 1 + floor(random() * 32)::int, 1);
  end loop;
  return v_code;
end $$;

-- Turns an employee number into the hidden sign-in name, e.g. "1042-0".
-- The number after the dash goes up each time HR resets someone's
-- sign-in, so they can choose a new password with a new code.
create function public.login_name(p_emp_no text) returns text
language sql stable security definer set search_path = '' as $$
  select lower(e.emp_no) || '-' || coalesce(nullif(e.data->>'loginVer', ''), '0')
  from public.employees e
  where lower(e.emp_no) = lower(btrim(p_emp_no)) and e.active
  limit 1
$$;

-- Checks a first sign-in code BEFORE an account is made.
-- Five wrong tries locks that code until HR issues a new one.
create function public.check_first_code(p_emp_no text, p_code text) returns boolean
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_eid text;
  v_ok  boolean;
begin
  select e.eid into v_eid
  from public.employees e
  where lower(e.emp_no) = lower(btrim(p_emp_no)) and e.active and e.user_id is null
  limit 1;
  if v_eid is null then return false; end if;

  select (c.fails < 5 and upper(btrim(p_code)) = upper(c.data->>'code')) into v_ok
  from public.linkcodes c where c.eid = v_eid;
  if v_ok is null then return false; end if;

  if not v_ok then
    update public.linkcodes set fails = fails + 1 where eid = v_eid;
  end if;
  return v_ok;
end $$;

-- Links the newly made sign-in account to the staff record, using the
-- one-time code, then throws the code away. Returns the staff record id,
-- or nothing if the number and code do not match.
create function public.claim_account(p_emp_no text, p_code text) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid   text := (select auth.uid())::text;
  v_email text := (select auth.jwt()->>'email');
  v_eid   text;
begin
  if v_uid is null then return null; end if;
  if exists (select 1 from public.employees where user_id = v_uid) then return null; end if;
  -- the sign-in must have been made for this employee number
  if split_part(coalesce(v_email, ''), '@', 1) is distinct from public.login_name(p_emp_no) then
    return null;
  end if;
  if not public.check_first_code(p_emp_no, p_code) then
    return null;
  end if;

  select e.eid into v_eid
  from public.employees e
  where lower(e.emp_no) = lower(btrim(p_emp_no)) and e.active and e.user_id is null
  limit 1;

  update public.employees
     set data = jsonb_set(data, '{userId}', to_jsonb(v_uid))
                || jsonb_build_object('linkedAt', to_jsonb(now()))
   where eid = v_eid;
  delete from public.linkcodes where eid = v_eid;
  return v_eid;
end $$;

-- HR resets someone's sign-in: unlinks it, bumps the sign-in name and
-- issues a fresh code. Returns the new code to show HR.
create function public.reset_sign_in(p_eid text) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_role text;
  v_code text := app.new_code();
begin
  select role into v_role from public.employees where eid = p_eid;
  if v_role is null then raise exception 'No such staff record.'; end if;
  if not app.can_manage_role(v_role) then raise exception 'You cannot reset this person''s sign-in.'; end if;

  update public.employees
     set data = (data - 'userId' - 'linkedAt')
                || jsonb_build_object('loginVer', coalesce(nullif(data->>'loginVer','')::int, 0) + 1)
   where eid = p_eid;
  insert into public.linkcodes (eid, data, fails) values (p_eid, jsonb_build_object('code', v_code), 0)
  on conflict (eid) do update set data = excluded.data, fails = 0;
  return v_code;
end $$;

revoke all on function public.login_name(text), public.check_first_code(text, text),
                       public.claim_account(text, text), public.reset_sign_in(text)
  from public;
grant execute on function public.login_name(text)              to anon, authenticated;
grant execute on function public.check_first_code(text, text)  to anon, authenticated;
grant execute on function public.claim_account(text, text)     to authenticated;
grant execute on function public.reset_sign_in(text)           to authenticated;

-- ---------------------------------------------------------------------
-- 7. YOUR OWN ACCOUNT (the first Administrator)
--    Type your employee number and name between the quotes below.
--    After running, the result shows your one-time first sign-in code.
-- ---------------------------------------------------------------------
do $$
declare
  -- >>> TYPE YOUR DETAILS HERE, between the quotes <<<
  v_emp_no text := 'YOUR-EMPLOYEE-NUMBER';
  v_name   text := 'YOUR NAME';
begin
  if v_emp_no = 'YOUR-EMPLOYEE-NUMBER' or v_name = 'YOUR NAME' or btrim(v_emp_no) = '' then
    raise exception 'Please type your employee number and name in section 7 before running.';
  end if;
  insert into public.employees (eid, data) values (
    'admin-1',
    jsonb_build_object(
      'eid', 'admin-1', 'empNo', btrim(v_emp_no), 'name', btrim(v_name),
      'role', 'admin', 'title', 'Administrator', 'dept', 'Management',
      'active', true, 'workWeek', 'mon-fri', 'updatedAt', now()
    )
  );
  insert into public.linkcodes (eid, data) values ('admin-1', jsonb_build_object('code', app.new_code()));
end $$;

commit;

-- Shows your first sign-in details. Write the code down.
select e.data->>'empNo' as your_employee_number, c.data->>'code' as your_first_sign_in_code
from public.employees e join public.linkcodes c using (eid)
where e.eid = 'admin-1';
