-- DFLES (PROMAS Digital Farmer Learning and Extension System) — Supabase schema v1.0.0
-- One Supabase project = the mixer. Public kit (Deck A) can only INSERT; back office (Deck B) reads/edits by role.
-- Idempotent: safe to run twice. Paste the CONTENTS of this file into the SQL editor (not the file name).

create extension if not exists pgcrypto;

-- ============ Roles ============
create table if not exists public.admin_roles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('viewer','editor','owner')),
  agrodealer_id uuid,               -- null = sees all partners (PROMAS team)
  created_at timestamptz not null default now()
);
create table if not exists public.admin_audit_log (
  id bigint generated always as identity primary key,
  actor uuid default auth.uid(), action text not null, detail jsonb default '{}'::jsonb,
  at timestamptz not null default now()
);

create or replace function public.my_role() returns text language sql stable security definer set search_path=public as
$$ select role from public.admin_roles where user_id = auth.uid() $$;
create or replace function public.is_admin() returns boolean language sql stable security definer set search_path=public as
$$ select exists(select 1 from public.admin_roles where user_id = auth.uid()) $$;
create or replace function public.can_edit() returns boolean language sql stable security definer set search_path=public as
$$ select coalesce(public.my_role() in ('editor','owner'), false) $$;

-- First signed-in account becomes owner (works once)
create or replace function public.claim_first_owner() returns text language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'sign in first' using errcode='42501'; end if;
  if exists(select 1 from admin_roles) then return 'already_claimed'; end if;
  insert into admin_roles(user_id, role) values (auth.uid(), 'owner');
  insert into admin_audit_log(action) values ('claim_first_owner');
  return 'owner';
end $$;

create or replace function public.set_admin_role(target uuid, new_role text, dealer uuid default null) returns void
language plpgsql security definer set search_path=public as $$
begin
  if public.my_role() is distinct from 'owner' then raise exception 'owner only' using errcode='42501'; end if;
  if new_role is null then delete from admin_roles where user_id = target;
  else insert into admin_roles(user_id, role, agrodealer_id) values (target, new_role, dealer)
       on conflict (user_id) do update set role = excluded.role, agrodealer_id = excluded.agrodealer_id; end if;
  insert into admin_audit_log(action, detail) values ('set_admin_role', jsonb_build_object('target',target,'role',new_role,'dealer',dealer));
end $$;

-- ============ Private tables (back office) ============
create table if not exists public.agrodealers (
  id uuid primary key default gen_random_uuid(),
  name text not null, district text, province text default 'Niassa',
  partnership_season int not null default 1 check (partnership_season between 1 and 10),
  contact_phone text, is_sample boolean not null default false,
  created_at timestamptz not null default now()
);
create table if not exists public.technicians (
  id uuid primary key default gen_random_uuid(),
  agrodealer_id uuid references public.agrodealers(id) on delete set null,
  name text not null, phone text, is_sample boolean not null default false,
  created_at timestamptz not null default now()
);
create table if not exists public.lead_farmers (
  id uuid primary key default gen_random_uuid(),
  agrodealer_id uuid references public.agrodealers(id) on delete set null,
  technician_id uuid references public.technicians(id) on delete set null,
  name text not null, sex text check (sex in ('f','m') or sex is null), village text, district text,
  phone text, languages text[] default '{}', device_id text, has_smartphone boolean default true,
  is_sample boolean not null default false, created_at timestamptz not null default now()
);
create table if not exists public.demo_plots (
  id uuid primary key default gen_random_uuid(),
  lead_farmer_id uuid references public.lead_farmers(id) on delete set null,
  agrodealer_id uuid references public.agrodealers(id) on delete set null,
  season text not null default '2026/27' check (season ~ '^\d{4}/\d{2}$'),
  crop text not null check (crop ~ '^[a-z_]{2,20}$'), variety text,
  lat double precision check (lat between -90 and 90), lon double precision check (lon between -180 and 180),
  planting_date date, inputs jsonb default '[]'::jsonb,       -- [{item, qty, unit, date}]
  final_yield_kg_ha numeric check (final_yield_kg_ha >= 0), farmer_observations text,
  status text not null default 'planned' check (status in ('planned','established','harvested','abandoned')),
  is_sample boolean not null default false, created_at timestamptz not null default now()
);
create table if not exists public.plot_observations (
  id uuid primary key default gen_random_uuid(),
  plot_id uuid not null references public.demo_plots(id) on delete cascade,
  observed_on date not null default current_date,
  stage text, operation text, pest_disease text, severity int check (severity between 0 and 3),
  photo_url text, notes text, recorded_by uuid default auth.uid(),
  is_sample boolean not null default false, created_at timestamptz not null default now()
);

-- ============ Public insert-only tables (Lead Farmer Kit) ============
create table if not exists public.demo_events (
  id bigint generated always as identity primary key,
  device_id text not null check (length(device_id) between 6 and 64),
  event text not null check (event ~ '^[a-z_]{2,40}$'), view text, meta jsonb default '{}'::jsonb,
  app_version text, created_at timestamptz not null default now()
);
create table if not exists public.training_sessions (
  id bigint generated always as identity primary key,
  device_id text not null check (length(device_id) between 6 and 64),
  lead_farmer text, village text, district text,
  crop text not null check (crop ~ '^[a-z_]{2,20}$'),
  module_id text not null check (module_id ~ '^m[0-9]{1,2}$'),
  steps_completed int not null check (steps_completed between 0 and 6),
  farmers_present int not null check (farmers_present between 0 and 500),
  women_present int not null default 0 check (women_present >= 0 and women_present <= farmers_present),
  could_demonstrate int not null default 0 check (could_demonstrate >= 0 and could_demonstrate <= farmers_present),
  started_at timestamptz, finished_at timestamptz, lang text check (lang ~ '^[a-z]{2,8}$'), app_version text,
  is_sample boolean not null default false, created_at timestamptz not null default now()
);
create table if not exists public.feedback (
  id bigint generated always as identity primary key,
  device_id text not null check (length(device_id) between 6 and 64),
  kind text not null default 'question' check (kind in ('question','problem','photo','idea')),
  message text not null check (length(message) between 1 and 2000),
  village text, district text, app_version text,
  status text not null default 'open' check (status in ('open','answered','escalated')),
  answer text, answered_by uuid, answered_at timestamptz,
  is_sample boolean not null default false, created_at timestamptz not null default now()
);

-- Device rate limit: 60 rows per hour per table
create or replace function public.rate_limit_device() returns trigger language plpgsql security definer set search_path=public as $$
declare n int;
begin
  if auth.role() = 'anon' or auth.uid() is null then
    execute format('select count(*) from public.%I where device_id = $1 and created_at > now() - interval ''1 hour''', TG_TABLE_NAME)
      into n using NEW.device_id;
    if n >= 60 then raise exception 'rate limit' using errcode='42501'; end if;
    NEW.is_sample := false;  -- anon can never flag sample rows
  end if;
  return NEW;
end $$;

-- demo_events has no is_sample column, so give it its own trigger function
create or replace function public.rate_limit_events() returns trigger language plpgsql security definer set search_path=public as $$
declare n int;
begin
  select count(*) into n from public.demo_events where device_id = NEW.device_id and created_at > now() - interval '1 hour';
  if n >= 60 then raise exception 'rate limit' using errcode='42501'; end if;
  return NEW;
end $$;

drop trigger if exists rl on public.training_sessions;
create trigger rl before insert on public.training_sessions for each row execute function public.rate_limit_device();
drop trigger if exists rl on public.feedback;
create trigger rl before insert on public.feedback for each row execute function public.rate_limit_device();
drop trigger if exists rl on public.demo_events;
create trigger rl before insert on public.demo_events for each row execute function public.rate_limit_events();

-- ============ RLS ============
do $$ declare t text;
begin
  -- private tables: admins read, editors write
  foreach t in array array['agrodealers','technicians','lead_farmers','demo_plots','plot_observations'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists adm_read on public.%I', t);
    execute format('drop policy if exists adm_write on public.%I', t);
    execute format('create policy adm_read on public.%I for select to authenticated using (public.is_admin())', t);
    execute format('create policy adm_write on public.%I for all to authenticated using (public.can_edit()) with check (public.can_edit())', t);
  end loop;
  -- public tables: anyone inserts, only admins read, editors update/delete
  foreach t in array array['demo_events','training_sessions','feedback'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists pub_insert on public.%I', t);
    execute format('drop policy if exists adm_read on public.%I', t);
    execute format('drop policy if exists adm_edit on public.%I', t);
    execute format('drop policy if exists adm_del on public.%I', t);
    execute format('create policy pub_insert on public.%I for insert to anon, authenticated with check (true)', t);
    execute format('create policy adm_read on public.%I for select to authenticated using (public.is_admin())', t);
    execute format('create policy adm_edit on public.%I for update to authenticated using (public.can_edit()) with check (public.can_edit())', t);
    execute format('create policy adm_del on public.%I for delete to authenticated using (public.can_edit())', t);
  end loop;
end $$;

alter table public.admin_roles enable row level security;
drop policy if exists self_read on public.admin_roles;
create policy self_read on public.admin_roles for select to authenticated using (user_id = auth.uid() or public.my_role() = 'owner');
alter table public.admin_audit_log enable row level security;
drop policy if exists owner_read on public.admin_audit_log;
create policy owner_read on public.admin_audit_log for select to authenticated using (public.my_role() = 'owner');

revoke all on public.admin_roles, public.admin_audit_log from anon;
grant insert on public.demo_events, public.training_sessions, public.feedback to anon;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage on all sequences in schema public to anon, authenticated;
grant execute on function public.claim_first_owner(), public.set_admin_role(uuid,text,uuid), public.is_admin(), public.can_edit(), public.my_role() to authenticated;

-- ============ Indicators view (the doc's 8 dimensions, the measurable ones) ============
create or replace view public.v_indicators with (security_invoker = true) as
select
  (select coalesce(sum(farmers_present),0) from training_sessions)                         as reach_farmers,
  (select coalesce(sum(women_present),0) from training_sessions)                           as reach_women,
  (select count(distinct device_id) from training_sessions where created_at > now() - interval '30 days') as active_lead_farmers_30d,
  (select count(*) from lead_farmers)                                                       as lead_farmers_total,
  (select round(100.0 * avg((steps_completed = 6)::int), 1) from training_sessions)         as quality_pct_full_sequence,
  (select round(100.0 * sum(could_demonstrate) / nullif(sum(farmers_present),0), 1) from training_sessions) as learning_pct_demonstrate,
  (select count(*) from demo_plots where status in ('established','harvested'))             as plots_active,
  (select count(*) from feedback where status = 'open')                                     as questions_open;
grant select on public.v_indicators to authenticated;

-- ============ Sample data (clearly flagged; remove with remove_samples.sql) ============
insert into public.agrodealers (id, name, district, partnership_season, is_sample) values
  ('00000000-0000-4000-8000-000000000001','Exemplo Agro Lichinga','Lichinga',1,true),
  ('00000000-0000-4000-8000-000000000002','Exemplo Agro Cuamba','Cuamba',3,true)
on conflict (id) do nothing;
-- MDF 1.2.0: farmer photos/videos per lesson step and demo plot.
-- Files go to a PRIVATE storage bucket; phones (anon) can only upload into it, never list or read.
-- Only signed-in admins can view (via signed URLs). Idempotent.

create table if not exists public.step_media (
  id bigint generated always as identity primary key,
  device_id text not null check (length(device_id) between 6 and 64),
  storage_path text not null unique check (storage_path ~ '^[A-Za-z0-9_-]{6,64}/[0-9]{8}/[A-Za-z0-9_.-]{6,80}$'),
  kind text not null check (kind in ('photo','video')),
  mime text not null check (mime in ('image/jpeg','image/webp','video/mp4','video/webm','video/quicktime')),
  bytes int not null check (bytes between 1 and 20000000),
  crop text check (crop ~ '^[a-z_]{2,20}$'),
  module_id text check (module_id ~ '^m[0-9]{1,2}$'),
  step_id text not null check (step_id in ('introduce','explain','demonstrate','practice','check','reinforce','plot')),
  plot_code text check (length(plot_code) <= 40),
  lead_farmer text, village text, district text,
  caption text check (length(caption) <= 500),
  taken_at timestamptz,
  review text not null default 'new' check (review in ('new','good','needs_help','hidden')),
  reviewer_note text,
  app_version text,
  is_sample boolean not null default false,
  created_at timestamptz not null default now()
);

drop trigger if exists rl on public.step_media;
create trigger rl before insert on public.step_media for each row execute function public.rate_limit_device();

alter table public.step_media enable row level security;
drop policy if exists pub_insert on public.step_media;
drop policy if exists adm_read on public.step_media;
drop policy if exists adm_edit on public.step_media;
drop policy if exists adm_del on public.step_media;
create policy pub_insert on public.step_media for insert to anon, authenticated with check (review = 'new');
create policy adm_read on public.step_media for select to authenticated using (public.is_admin());
create policy adm_edit on public.step_media for update to authenticated using (public.can_edit()) with check (public.can_edit());
create policy adm_del on public.step_media for delete to authenticated using (public.can_edit());
grant insert on public.step_media to anon;
grant select, insert, update, delete on public.step_media to authenticated;
grant usage on all sequences in schema public to anon, authenticated;

-- Private bucket, 20 MB cap, only compressed photo + short video types
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('step-media', 'step-media', false, 20000000,
        array['image/jpeg','image/webp','video/mp4','video/webm','video/quicktime'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
        allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "mdf media anon upload" on storage.objects;
drop policy if exists "mdf media admin read" on storage.objects;
drop policy if exists "mdf media editor delete" on storage.objects;
create policy "mdf media anon upload" on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'step-media' and name ~ '^[A-Za-z0-9_-]{6,64}/[0-9]{8}/[A-Za-z0-9_.-]{6,80}$');
create policy "mdf media admin read" on storage.objects for select to authenticated
  using (bucket_id = 'step-media' and public.is_admin());
create policy "mdf media editor delete" on storage.objects for delete to authenticated
  using (bucket_id = 'step-media' and public.can_edit());

-- Indicator: how many sessions came back with visual evidence
create or replace view public.v_media_by_step with (security_invoker = true) as
select module_id, step_id, kind, count(*) as items, count(distinct device_id) as lead_farmers, max(created_at) as latest
from public.step_media where review <> 'hidden' group by 1,2,3;
grant select on public.v_media_by_step to authenticated;

-- ============ 1.3.0: team by email (same as migrations/20261127000000_team_by_email.sql) ============

create or replace function public.admin_grant(p_email text, p_role text default 'editor') returns text
language plpgsql security definer set search_path = '' as $$
declare uid uuid;
begin
  if public.my_role() is distinct from 'owner' then raise exception 'Only the owner can add team members' using errcode = '42501'; end if;
  if p_role is null or p_role not in ('viewer','editor','owner') then raise exception 'Role must be viewer, editor or owner' using errcode = '22023'; end if;
  select u.id into uid from auth.users u where lower(u.email) = lower(trim(p_email)) limit 1;
  if uid is null then return 'no_account'; end if;
  insert into public.admin_roles(user_id, role) values (uid, p_role)
    on conflict (user_id) do update set role = excluded.role;
  insert into public.admin_audit_log(action, detail) values ('admin_grant', jsonb_build_object('target', uid, 'role', p_role));
  return p_role;
end $$;

create or replace function public.admin_team() returns table(email text, role text, since timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Admins only' using errcode = '42501'; end if;
  return query select u.email::text, r.role, r.created_at from public.admin_roles r join auth.users u on u.id = r.user_id order by r.created_at;
end $$;

revoke all on function public.admin_grant(text, text), public.admin_team() from public, anon;
grant execute on function public.admin_grant(text, text), public.admin_team() to authenticated;
notify pgrst, 'reload schema';

-- ============ 1.5.0: reporter role (organogram) ============
do $$ declare t text;
begin
  foreach t in array array['training_sessions','feedback','step_media'] loop
    execute format('alter table public.%I add column if not exists reporter_role text', t);
    execute format('alter table public.%I drop constraint if exists %I', t, t || '_reporter_role_chk');
    execute format('alter table public.%I add constraint %I check (reporter_role is null or reporter_role in (''agrodealer'',''technician'',''lead_farmer'',''farmer''))', t, t || '_reporter_role_chk');
  end loop;
end $$;

-- ============ 1.6.0: role-based access, IAM / PAM (same as migrations/20261130000000_rbac_iam_pam.sql) ============
-- MDF back office 1.6.0: role-based access (IAM / PAM, RBAC) built on the organogram.
-- Who can see and do what, scoped by agrodealer / technician / district; two-step sign-in (MFA) for privileged roles;
-- separation of duties; two-person approval for admin grants; time-boxed access for outsiders; periodic access review;
-- tamper-evident (hash-chained, append-only) audit log of every role change and privileged action.
-- Idempotent: safe to run twice. Paste the CONTENTS into the Supabase SQL editor and Run.
-- Break-glass: the SQL editor (postgres) can always fix access directly; such changes are still logged by trigger.

-- ============ 1. The role catalogue (single source of truth for the matrix) ============
create table if not exists public.rbac_roles (
  role text primary key,
  label text not null,
  tier text not null check (tier in ('privileged','leadership','oversight','programme','field','external','community')),
  scope text not null check (scope in ('global','agrodealer','technician','district','reports','none')),
  mfa_required boolean not null default false,
  review_days int,              -- how often access must be re-confirmed
  max_days int,                 -- longest grant allowed (null = no end date needed)
  grant_perm text,              -- permission a granter needs; null = cannot get back-office access
  sort int not null default 100,
  summary text not null default ''
);
create table if not exists public.rbac_permissions (
  perm text primary key, label text not null, sort int not null default 100
);
create table if not exists public.rbac_role_permissions (
  role text not null references public.rbac_roles(role) on delete cascade,
  perm text not null references public.rbac_permissions(perm) on delete cascade,
  primary key (role, perm)
);

insert into public.rbac_roles(role,label,tier,scope,mfa_required,review_days,max_days,grant_perm,sort,summary) values
 ('super_admin','Super admin (platform owner)','privileged','global',true,90,null,'access.grant.privileged',10,'Break-glass owner. Everything, including other admins. Keep to two people.'),
 ('admin','Access admin','privileged','global',true,90,null,'access.grant.privileged',20,'Adds, changes, suspends and reviews accounts below admin. Cannot change programme data.'),
 ('executive','C-suite / executive','leadership','global',true,90,null,'access.grant.privileged',30,'CEO, COO, CFO, CTO, country director. Sees every district, reports and the audit log. Read-only.'),
 ('auditor','Auditor (internal or external)','oversight','global',true,90,365,'access.grant.privileged',40,'Checks the controls: audit log, access register, aggregate reports. No personal data. Time-boxed.'),
 ('programme_manager','PROMAS programme manager','programme','global',true,180,null,'access.grant.standard',50,'Runs the programme: edits all districts, answers questions, reviews media, removes bad rows.'),
 ('programme_officer','PROMAS programme officer','programme','global',false,180,null,'access.grant.standard',60,'Reads all districts for follow-up and reporting. No edits.'),
 ('agrodealer','Agrodealer (owner / manager)','field','agrodealer',false,180,null,'access.grant.standard',70,'Sees and manages their own technicians, lead farmers and demo plots, and their districts.'),
 ('technician','Technician','field','technician',false,180,null,'access.grant.standard',80,'Manages their own lead farmers and plots; answers questions and reviews photos in their districts.'),
 ('lead_farmer','Lead farmer','field','district',false,180,null,'access.grant.standard',90,'Uses the kit. In the back office: aggregate results for their own district only.'),
 ('stakeholder','Stakeholder / donor','external','reports',false,180,365,'access.grant.standard',100,'Donors, partners, government. Aggregate reports only (no names or phones). Time-boxed.'),
 ('farmer','Farmer','community','none',false,null,null,null,110,'Joins trainings. Kit only, no back-office account.')
on conflict (role) do update set label=excluded.label, tier=excluded.tier, scope=excluded.scope, mfa_required=excluded.mfa_required,
  review_days=excluded.review_days, max_days=excluded.max_days, grant_perm=excluded.grant_perm, sort=excluded.sort, summary=excluded.summary;

insert into public.rbac_permissions(perm,label,sort) values
 ('data.read','Read programme data (in scope)',10),
 ('data.write','Add and edit programme data (in scope)',20),
 ('data.delete','Delete programme rows',30),
 ('feedback.answer','Answer farmer questions',40),
 ('media.review','Review photos and videos',50),
 ('reports.read','Aggregate reports (no personal data)',60),
 ('directory.read','See agrodealer and technician names',70),
 ('audit.read','Read the audit log',80),
 ('access.read','See who has access',90),
 ('access.grant.standard','Grant / change / remove standard roles',100),
 ('access.grant.privileged','Grant / change / remove privileged roles',110),
 ('access.review','Run the access review',120),
 ('access.approve','Approve privileged grants (second person)',130)
on conflict (perm) do update set label=excluded.label, sort=excluded.sort;

delete from public.rbac_role_permissions;
insert into public.rbac_role_permissions(role,perm)
select 'super_admin', perm from public.rbac_permissions
union all select r, p from (values
 ('admin','directory.read'),('admin','audit.read'),('admin','access.read'),('admin','access.grant.standard'),('admin','access.review'),
 ('executive','data.read'),('executive','reports.read'),('executive','directory.read'),('executive','audit.read'),('executive','access.read'),
 ('auditor','reports.read'),('auditor','audit.read'),('auditor','access.read'),
 ('programme_manager','data.read'),('programme_manager','data.write'),('programme_manager','data.delete'),('programme_manager','feedback.answer'),
 ('programme_manager','media.review'),('programme_manager','reports.read'),('programme_manager','directory.read'),
 ('programme_officer','data.read'),('programme_officer','reports.read'),('programme_officer','directory.read'),
 ('agrodealer','data.read'),('agrodealer','data.write'),('agrodealer','reports.read'),
 ('technician','data.read'),('technician','data.write'),('technician','feedback.answer'),('technician','media.review'),('technician','reports.read'),
 ('lead_farmer','reports.read'),
 ('stakeholder','reports.read')) v(r, p);

-- ============ 2. Grants: one row per person ============
alter table public.admin_roles drop constraint if exists admin_roles_role_check;
alter table public.admin_roles add column if not exists technician_id uuid references public.technicians(id) on delete set null;
alter table public.admin_roles add column if not exists districts text[] not null default '{}';
alter table public.admin_roles add column if not exists status text not null default 'active';
alter table public.admin_roles add column if not exists expires_at timestamptz;
alter table public.admin_roles add column if not exists granted_by uuid;
alter table public.admin_roles add column if not exists granted_at timestamptz not null default now();
alter table public.admin_roles add column if not exists reason text;
alter table public.admin_roles add column if not exists last_reviewed_at timestamptz;
alter table public.admin_roles add column if not exists last_reviewed_by uuid;
-- old three roles -> organogram roles (owner = super admin, editor = programme manager, viewer = programme officer)
update public.admin_roles set role = case role when 'owner' then 'super_admin' when 'editor' then 'programme_manager' when 'viewer' then 'programme_officer' else role end
 where role in ('owner','editor','viewer');
alter table public.admin_roles drop constraint if exists admin_roles_role_fk;
alter table public.admin_roles add constraint admin_roles_role_fk foreign key (role) references public.rbac_roles(role);
alter table public.admin_roles drop constraint if exists admin_roles_status_chk;
alter table public.admin_roles add constraint admin_roles_status_chk check (status in ('active','suspended'));
alter table public.admin_roles drop constraint if exists admin_roles_agrodealer_fk;
alter table public.admin_roles add constraint admin_roles_agrodealer_fk foreign key (agrodealer_id) references public.agrodealers(id) on delete set null;

-- Two-person rule: a privileged grant waits here for a second super admin
create table if not exists public.access_requests (
  id bigint generated always as identity primary key,
  target uuid not null references auth.users(id) on delete cascade,
  role text not null references public.rbac_roles(role),
  agrodealer_id uuid, technician_id uuid, districts text[] not null default '{}', expires_at timestamptz,
  reason text not null,
  requested_by uuid not null, requested_at timestamptz not null default now(),
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  decided_by uuid, decided_at timestamptz, decision_note text
);
alter table public.access_requests add column if not exists target_email text;

-- ============ 3. Who am I? (helpers used by every policy) ============
create or replace function public.aal() returns text language sql stable set search_path = '' as
$$ select coalesce(auth.jwt() ->> 'aal', 'aal1') $$;

-- Effective role: active, not expired, and two-step verified when the role needs it. Null = no access right now.
create or replace function public.eff_role() returns text language sql stable security definer set search_path = '' as $$
  select g.role from public.admin_roles g join public.rbac_roles r on r.role = g.role
  where g.user_id = auth.uid() and g.status = 'active' and (g.expires_at is null or g.expires_at > now())
    and (not r.mfa_required or public.aal() = 'aal2') $$;
create or replace function public.has_perm(p text) returns boolean language sql stable security definer set search_path = '' as
$$ select exists(select 1 from public.rbac_role_permissions where role = public.eff_role() and perm = p) $$;
create or replace function public.my_scope() returns text language sql stable security definer set search_path = '' as
$$ select scope from public.rbac_roles where role = public.eff_role() $$;
create or replace function public.scope_global() returns boolean language sql stable security definer set search_path = '' as
$$ select coalesce(public.my_scope() = 'global', false) $$;
create or replace function public.my_agrodealer() returns uuid language sql stable security definer set search_path = '' as
$$ select g.agrodealer_id from public.admin_roles g where g.user_id = auth.uid() and public.eff_role() is not null $$;
create or replace function public.my_technician() returns uuid language sql stable security definer set search_path = '' as
$$ select g.technician_id from public.admin_roles g where g.user_id = auth.uid() and public.eff_role() is not null $$;
-- Districts in scope: the ones on the grant, plus the home district of the person's agrodealer
create or replace function public.my_districts() returns text[] language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(distinct lower(trim(x))) filter (where x is not null and trim(x) <> ''), '{}') from (
    select unnest(g.districts) x from public.admin_roles g where g.user_id = auth.uid()
    union all select a.district from public.admin_roles g join public.agrodealers a on a.id = g.agrodealer_id where g.user_id = auth.uid()
    union all select a.district from public.admin_roles g join public.technicians t on t.id = g.technician_id join public.agrodealers a on a.id = t.agrodealer_id where g.user_id = auth.uid()
  ) s where public.eff_role() is not null $$;
create or replace function public.district_ok(d text) returns boolean language sql stable security definer set search_path = '' as $$
  select public.scope_global() or (public.eff_role() is not null and (
     lower(trim(coalesce(d, ''))) = any(public.my_districts())
     or (public.my_scope() = 'reports' and cardinality(public.my_districts()) = 0))) $$;
-- Lead farmer belongs to me (my agrodealer or I am their technician)
create or replace function public.lf_mine(lf uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.scope_global() or exists(select 1 from public.lead_farmers l where l.id = lf and (
     (public.my_agrodealer() is not null and l.agrodealer_id = public.my_agrodealer())
     or (public.my_technician() is not null and l.technician_id = public.my_technician()))) $$;
create or replace function public.lf_seen(lf uuid) returns boolean language sql stable security definer set search_path = '' as
$$ select public.lf_mine(lf) or exists(select 1 from public.lead_farmers l where l.id = lf and public.district_ok(l.district)) $$;
create or replace function public.plot_mine(p uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.scope_global() or exists(select 1 from public.demo_plots x where x.id = p and (
     (public.my_agrodealer() is not null and x.agrodealer_id = public.my_agrodealer()) or public.lf_mine(x.lead_farmer_id))) $$;
create or replace function public.plot_seen(p uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.plot_mine(p) or exists(select 1 from public.demo_plots x where x.id = p and public.lf_seen(x.lead_farmer_id)) $$;

-- Old helper names keep working (now RBAC-aware)
create or replace function public.my_role() returns text language sql stable security definer set search_path = '' as $$ select public.eff_role() $$;
create or replace function public.is_admin() returns boolean language sql stable security definer set search_path = '' as $$ select public.eff_role() is not null $$;
create or replace function public.can_edit() returns boolean language sql stable security definer set search_path = '' as $$ select public.has_perm('data.write') $$;

-- ============ 4. Tamper-evident audit log ============
alter table public.admin_audit_log add column if not exists seq bigint;
alter table public.admin_audit_log add column if not exists actor_email text;
alter table public.admin_audit_log add column if not exists actor_role text;
alter table public.admin_audit_log add column if not exists target uuid;
alter table public.admin_audit_log add column if not exists aal text;
alter table public.admin_audit_log add column if not exists prev_hash text;
alter table public.admin_audit_log add column if not exists hash text;

create or replace function public.audit_hash(prev text, seq bigint, at timestamptz, actor uuid, action text, target uuid, detail jsonb) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(concat_ws('|', coalesce(prev, ''), seq::text, to_char(at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'),
         coalesce(actor::text, ''), action, coalesce(target::text, ''), coalesce(detail::text, '')), 'UTF8')), 'hex') $$;

drop trigger if exists audit_append_only on public.admin_audit_log;
drop trigger if exists audit_no_truncate on public.admin_audit_log;
drop trigger if exists audit_chain on public.admin_audit_log;
-- Chain any rows written before 1.6.0 (runs once; later runs find nothing to do)
do $$ declare r record; prev text; n bigint;
begin
  select hash, seq into prev, n from public.admin_audit_log where hash is not null order by seq desc limit 1;
  n := coalesce(n, 0);
  for r in select id, at, actor, action, target, detail from public.admin_audit_log where hash is null order by id loop
    n := n + 1;
    update public.admin_audit_log set seq = n, prev_hash = prev, hash = public.audit_hash(prev, n, r.at, r.actor, r.action, r.target, r.detail) where id = r.id;
    prev := public.audit_hash(prev, n, r.at, r.actor, r.action, r.target, r.detail);
  end loop;
end $$;

create or replace function public.audit_chain() returns trigger language plpgsql security definer set search_path = '' as $$
declare last record;
begin
  perform pg_advisory_xact_lock(hashtext('mdf_audit_chain'));
  NEW.at := clock_timestamp();
  NEW.actor := coalesce(NEW.actor, auth.uid());
  if NEW.actor is not null then
    select u.email::text into NEW.actor_email from auth.users u where u.id = NEW.actor;
    select g.role into NEW.actor_role from public.admin_roles g where g.user_id = NEW.actor;
  else NEW.actor_email := 'SQL editor / system'; end if;
  NEW.aal := public.aal();
  select a.seq, a.hash into last from public.admin_audit_log a order by a.seq desc nulls last limit 1;
  NEW.seq := coalesce(last.seq, 0) + 1; NEW.prev_hash := last.hash;
  NEW.hash := public.audit_hash(NEW.prev_hash, NEW.seq, NEW.at, NEW.actor, NEW.action, NEW.target, NEW.detail);
  return NEW;
end $$;
create or replace function public.audit_block() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'The audit log is append-only' using errcode = '42501'; end $$;
create trigger audit_chain before insert on public.admin_audit_log for each row execute function public.audit_chain();
create trigger audit_append_only before update or delete on public.admin_audit_log for each row execute function public.audit_block();
create trigger audit_no_truncate before truncate on public.admin_audit_log for each statement execute function public.audit_block();
create unique index if not exists admin_audit_log_seq on public.admin_audit_log(seq);

-- Every change to a grant is logged, however it was made (app, dashboard or SQL editor)
create or replace function public.audit_roles() returns trigger language plpgsql security definer set search_path = '' as $$
declare j jsonb; o jsonb; act text;
begin
  j := case when TG_OP <> 'DELETE' then jsonb_build_object('role', NEW.role, 'status', NEW.status, 'agrodealer', NEW.agrodealer_id, 'technician', NEW.technician_id, 'districts', NEW.districts, 'expires_at', NEW.expires_at) end;
  o := case when TG_OP <> 'INSERT' then jsonb_build_object('role', OLD.role, 'status', OLD.status, 'agrodealer', OLD.agrodealer_id, 'technician', OLD.technician_id, 'districts', OLD.districts, 'expires_at', OLD.expires_at) end;
  if TG_OP = 'UPDATE' and j = o then
    if NEW.last_reviewed_at is distinct from OLD.last_reviewed_at then act := 'access.reviewed_keep'; else return NEW; end if;
  else act := case TG_OP when 'INSERT' then 'access.granted' when 'DELETE' then 'access.revoked' else 'access.changed' end; end if;
  insert into public.admin_audit_log(action, target, detail) values (act, coalesce(NEW.user_id, OLD.user_id), jsonb_strip_nulls(jsonb_build_object(
    'old', o, 'new', j, 'reason', nullif(current_setting('mdf.reason', true), ''),
    'via', coalesce(nullif(current_setting('mdf.via', true), ''), 'direct (dashboard / SQL editor)'),
    'sod', nullif(current_setting('mdf.sod', true), ''))));
  return coalesce(NEW, OLD);
end $$;
drop trigger if exists audit_roles on public.admin_roles;
create trigger audit_roles after insert or update or delete on public.admin_roles for each row execute function public.audit_roles();

-- Keep at least one active super admin (only checked for app users; the SQL editor stays the break-glass door)
create or replace function public.keep_super_admin() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null and OLD.role = 'super_admin' and OLD.status = 'active'
     and (TG_OP = 'DELETE' or NEW.role <> 'super_admin' or NEW.status <> 'active')
     and not exists(select 1 from public.admin_roles g where g.role = 'super_admin' and g.status = 'active' and g.user_id <> OLD.user_id) then
    raise exception 'Keep at least one active super admin' using errcode = '42501';
  end if;
  return coalesce(NEW, OLD);
end $$;
drop trigger if exists keep_super_admin on public.admin_roles;
create trigger keep_super_admin before update or delete on public.admin_roles for each row execute function public.keep_super_admin();

-- Privileged data actions: back-office edits and every delete. Logs which columns changed, not the values (data minimisation).
create or replace function public.audit_data() returns trigger language plpgsql security definer set search_path = '' as $$
declare cols jsonb;
begin
  if TG_OP = 'INSERT' and auth.uid() is null then return NEW; end if;  -- kit uploads are not admin actions
  if TG_OP = 'UPDATE' then
    select coalesce(jsonb_agg(n.key), '[]') into cols from jsonb_each(to_jsonb(NEW)) n where n.value is distinct from to_jsonb(OLD) -> n.key;
    if cols = '[]'::jsonb then return NEW; end if;
  end if;
  insert into public.admin_audit_log(action, detail) values ('data.' || lower(TG_OP), jsonb_strip_nulls(jsonb_build_object(
    'table', TG_TABLE_NAME, 'id', (to_jsonb(coalesce(NEW, OLD)) ->> 'id'), 'columns', cols)));
  return coalesce(NEW, OLD);
end $$;
do $$ declare t text;
begin
  foreach t in array array['agrodealers','technicians','lead_farmers','demo_plots','plot_observations','training_sessions','feedback','step_media','demo_events'] loop
    execute format('drop trigger if exists audit_data on public.%I', t);
    execute format('create trigger audit_data after insert or update or delete on public.%I for each row execute function public.audit_data()', t);
  end loop;
end $$;

create or replace function public.audit_verify() returns table(ok boolean, rows_checked bigint, first_bad_seq bigint)
language plpgsql stable security definer set search_path = '' as $$
declare r record; prev text; n bigint := 0;
begin
  if not public.has_perm('audit.read') then raise exception 'Audit readers only' using errcode = '42501'; end if;
  for r in select * from public.admin_audit_log order by seq loop
    n := n + 1;
    if r.seq <> n or r.prev_hash is distinct from prev or r.hash <> public.audit_hash(r.prev_hash, r.seq, r.at, r.actor, r.action, r.target, r.detail) then
      return query select false, n, r.seq; return; end if;
    prev := r.hash;
  end loop;
  return query select true, n, null::bigint;
end $$;

create or replace function public.audit_signin() returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.eff_role() is null then return; end if;
  -- one line per person per hour is enough
  if exists(select 1 from public.admin_audit_log where actor = auth.uid() and action = 'session.start' and at > now() - interval '1 hour') then return; end if;
  insert into public.admin_audit_log(action) values ('session.start');
end $$;

-- ============ 5. Row Level Security by role and scope ============
do $$ declare t text;
begin
  foreach t in array array['agrodealers','technicians','lead_farmers','demo_plots','plot_observations','demo_events','training_sessions','feedback','step_media'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists adm_read on public.%I', t);
    execute format('drop policy if exists adm_write on public.%I', t);
    execute format('drop policy if exists adm_edit on public.%I', t);
    execute format('drop policy if exists adm_del on public.%I', t);
    execute format('drop policy if exists rb_select on public.%I', t);
    execute format('drop policy if exists rb_insert on public.%I', t);
    execute format('drop policy if exists rb_update on public.%I', t);
    execute format('drop policy if exists rb_delete on public.%I', t);
    execute format('create policy rb_delete on public.%I for delete to authenticated using (public.has_perm(''data.delete''))', t);
  end loop;
end $$;

create policy rb_select on public.agrodealers for select to authenticated using (public.has_perm('directory.read')
  or (public.has_perm('data.read') and (public.scope_global() or id = public.my_agrodealer() or public.district_ok(district))));
create policy rb_insert on public.agrodealers for insert to authenticated with check (public.has_perm('data.write') and public.scope_global());
create policy rb_update on public.agrodealers for update to authenticated
  using (public.has_perm('data.write') and (public.scope_global() or id = public.my_agrodealer()))
  with check (public.has_perm('data.write') and (public.scope_global() or id = public.my_agrodealer()));

create policy rb_select on public.technicians for select to authenticated using (public.has_perm('directory.read')
  or (public.has_perm('data.read') and (public.scope_global() or agrodealer_id = public.my_agrodealer() or id = public.my_technician())));
create policy rb_insert on public.technicians for insert to authenticated
  with check (public.has_perm('data.write') and (public.scope_global() or agrodealer_id = public.my_agrodealer()));
create policy rb_update on public.technicians for update to authenticated
  using (public.has_perm('data.write') and (public.scope_global() or agrodealer_id = public.my_agrodealer() or id = public.my_technician()))
  with check (public.has_perm('data.write') and (public.scope_global() or agrodealer_id = public.my_agrodealer() or id = public.my_technician()));

create policy rb_select on public.lead_farmers for select to authenticated
  using (public.has_perm('data.read') and (public.lf_mine(id) or public.district_ok(district)));
create policy rb_insert on public.lead_farmers for insert to authenticated with check (public.has_perm('data.write') and (public.scope_global()
  or (public.my_agrodealer() is not null and agrodealer_id = public.my_agrodealer()) or (public.my_technician() is not null and technician_id = public.my_technician())));
create policy rb_update on public.lead_farmers for update to authenticated
  using (public.has_perm('data.write') and public.lf_mine(id))
  with check (public.has_perm('data.write') and (public.scope_global()
  or (public.my_agrodealer() is not null and agrodealer_id = public.my_agrodealer()) or (public.my_technician() is not null and technician_id = public.my_technician())));

create policy rb_select on public.demo_plots for select to authenticated using (public.has_perm('data.read') and (public.scope_global()
  or (public.my_agrodealer() is not null and agrodealer_id = public.my_agrodealer()) or public.lf_seen(lead_farmer_id)));
create policy rb_insert on public.demo_plots for insert to authenticated with check (public.has_perm('data.write') and (public.scope_global()
  or (public.my_agrodealer() is not null and agrodealer_id = public.my_agrodealer()) or public.lf_mine(lead_farmer_id)));
create policy rb_update on public.demo_plots for update to authenticated
  using (public.has_perm('data.write') and public.plot_mine(id))
  with check (public.has_perm('data.write') and (public.scope_global()
  or (public.my_agrodealer() is not null and agrodealer_id = public.my_agrodealer()) or public.lf_mine(lead_farmer_id)));

create policy rb_select on public.plot_observations for select to authenticated using (public.has_perm('data.read') and public.plot_seen(plot_id));
create policy rb_insert on public.plot_observations for insert to authenticated with check (public.has_perm('data.write') and public.plot_mine(plot_id));
create policy rb_update on public.plot_observations for update to authenticated
  using (public.has_perm('data.write') and public.plot_mine(plot_id)) with check (public.has_perm('data.write') and public.plot_mine(plot_id));

create policy rb_select on public.demo_events for select to authenticated using (public.has_perm('data.read') and public.scope_global());
create policy rb_select on public.training_sessions for select to authenticated using (public.has_perm('data.read') and public.district_ok(district));
create policy rb_update on public.training_sessions for update to authenticated
  using (public.has_perm('data.write') and public.scope_global()) with check (public.has_perm('data.write') and public.scope_global());
create policy rb_select on public.feedback for select to authenticated using (public.has_perm('data.read') and public.district_ok(district));
create policy rb_update on public.feedback for update to authenticated
  using (public.has_perm('feedback.answer') and public.district_ok(district)) with check (public.has_perm('feedback.answer') and public.district_ok(district));
create policy rb_select on public.step_media for select to authenticated using (public.has_perm('data.read') and public.district_ok(district));
create policy rb_update on public.step_media for update to authenticated
  using (public.has_perm('media.review') and public.district_ok(district)) with check (public.has_perm('media.review') and public.district_ok(district));

-- Photos: you can open a file only if you can see its row
drop policy if exists "mdf media admin read" on storage.objects;
drop policy if exists "mdf media editor delete" on storage.objects;
create policy "mdf media admin read" on storage.objects for select to authenticated
  using (bucket_id = 'step-media' and exists(select 1 from public.step_media m where m.storage_path = objects.name));
create policy "mdf media editor delete" on storage.objects for delete to authenticated
  using (bucket_id = 'step-media' and public.has_perm('data.delete'));

-- Access tables: read through the app's functions; nobody writes them directly from the browser
alter table public.rbac_roles enable row level security;
alter table public.rbac_permissions enable row level security;
alter table public.rbac_role_permissions enable row level security;
alter table public.access_requests enable row level security;
drop policy if exists rb_select on public.rbac_roles; create policy rb_select on public.rbac_roles for select to authenticated using (true);
drop policy if exists rb_select on public.rbac_permissions; create policy rb_select on public.rbac_permissions for select to authenticated using (true);
drop policy if exists rb_select on public.rbac_role_permissions; create policy rb_select on public.rbac_role_permissions for select to authenticated using (true);
drop policy if exists rb_select on public.access_requests; create policy rb_select on public.access_requests for select to authenticated using (public.has_perm('access.read'));
drop policy if exists self_read on public.admin_roles;
drop policy if exists rb_select on public.admin_roles;
create policy rb_select on public.admin_roles for select to authenticated using (user_id = auth.uid() or public.has_perm('access.read'));
drop policy if exists owner_read on public.admin_audit_log;
drop policy if exists rb_select on public.admin_audit_log;
create policy rb_select on public.admin_audit_log for select to authenticated using (public.has_perm('audit.read'));

revoke all on public.admin_roles, public.admin_audit_log, public.rbac_roles, public.rbac_permissions, public.rbac_role_permissions, public.access_requests from anon;
revoke insert, update, delete, truncate on public.admin_roles, public.admin_audit_log, public.rbac_roles, public.rbac_permissions, public.rbac_role_permissions, public.access_requests from authenticated;
grant select on public.admin_roles, public.admin_audit_log, public.rbac_roles, public.rbac_permissions, public.rbac_role_permissions, public.access_requests to authenticated;

-- ============ 6. Access management (the Access tab calls these) ============
drop function if exists public.set_admin_role(uuid, text, uuid);
drop function if exists public.admin_grant(text, text);
drop function if exists public.admin_team();

create or replace function public.claim_first_owner() returns text language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'sign in first' using errcode = '42501'; end if;
  if exists(select 1 from public.admin_roles) then return 'already_claimed'; end if;
  perform set_config('mdf.via', 'claim_first_owner', true); perform set_config('mdf.reason', 'first account claims the platform', true);
  insert into public.admin_roles(user_id, role, granted_by) values (auth.uid(), 'super_admin', auth.uid());
  return 'super_admin';
end $$;

create or replace function public.my_access() returns jsonb language sql stable security definer set search_path = '' as $$
  select case when g.user_id is null then null else jsonb_build_object(
    'role', g.role, 'label', r.label, 'tier', r.tier, 'scope', r.scope, 'mfa_required', r.mfa_required, 'aal', public.aal(),
    'status', g.status, 'expires_at', g.expires_at, 'active', g.status = 'active' and (g.expires_at is null or g.expires_at > now()),
    'mfa_ok', (not r.mfa_required or public.aal() = 'aal2'),
    'perms', coalesce((select jsonb_agg(p.perm order by p.perm) from public.rbac_role_permissions p where p.role = public.eff_role()), '[]'),
    'districts', to_jsonb(public.my_districts()),
    'agrodealer', (select a.name from public.agrodealers a where a.id = g.agrodealer_id),
    'technician', (select t.name from public.technicians t where t.id = g.technician_id)) end
  from (select 1) one left join public.admin_roles g on g.user_id = auth.uid() left join public.rbac_roles r on r.role = g.role $$;

-- Shared checks for anyone changing someone else's access
create or replace function public.access_guard(p_target uuid, p_new_role text, p_reason text) returns void
language plpgsql stable security definer set search_path = '' as $$
declare cur text; need text;
begin
  if auth.uid() is null or public.eff_role() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if public.aal() <> 'aal2' then raise exception 'Changing access needs two-step verification (MFA). Set it up under Settings.' using errcode = '42501'; end if;
  if p_target = auth.uid() then raise exception 'You cannot change your own access. Ask another admin (separation of duties).' using errcode = '42501'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Write a short reason (who asked, ticket or purpose).' using errcode = '22023'; end if;
  select g.role into cur from public.admin_roles g where g.user_id = p_target;
  for need in select r.grant_perm from public.rbac_roles r where r.role in (cur, p_new_role) loop
    if need is null then raise exception 'That role cannot have back-office access.' using errcode = '22023'; end if;
    if not public.has_perm(need) then raise exception 'Your role cannot grant or change that role.' using errcode = '42501'; end if;
  end loop;
  if cur is not null or p_new_role is not null then
    if not public.has_perm('access.grant.standard') and not public.has_perm('access.grant.privileged') then raise exception 'Not allowed' using errcode = '42501'; end if;
  end if;
end $$;

create or replace function public.access_apply(p_target uuid, p_role text, p_agrodealer uuid, p_technician uuid, p_districts text[], p_expires timestamptz, p_reason text, p_by uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform set_config('mdf.reason', p_reason, true);
  insert into public.admin_roles(user_id, role, agrodealer_id, technician_id, districts, expires_at, status, granted_by, granted_at, reason, last_reviewed_at, last_reviewed_by)
  values (p_target, p_role, p_agrodealer, p_technician, coalesce(p_districts, '{}'), p_expires, 'active', p_by, now(), p_reason, null, null)
  on conflict (user_id) do update set role = excluded.role, agrodealer_id = excluded.agrodealer_id, technician_id = excluded.technician_id,
    districts = excluded.districts, expires_at = excluded.expires_at, status = 'active', granted_by = excluded.granted_by,
    granted_at = now(), reason = excluded.reason;
end $$;
revoke all on function public.access_apply(uuid, text, uuid, uuid, text[], timestamptz, text, uuid) from public, anon, authenticated;
revoke all on function public.access_guard(uuid, text, text) from public, anon, authenticated;

create or replace function public.access_grant(p_email text, p_role text, p_agrodealer uuid default null, p_technician uuid default null,
  p_districts text[] default '{}', p_expires timestamptz default null, p_reason text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare uid uuid; r public.rbac_roles; d text[]; ex timestamptz := p_expires;
begin
  select * into r from public.rbac_roles where role = p_role;
  if r.role is null or r.grant_perm is null then raise exception 'That role cannot have back-office access.' using errcode = '22023'; end if;
  if not (public.has_perm('access.grant.standard') or public.has_perm('access.grant.privileged')) then raise exception 'Your role cannot grant access.' using errcode = '42501'; end if;
  select u.id into uid from auth.users u where lower(u.email) = lower(trim(p_email)) limit 1;
  if uid is null then return 'no_account'; end if;
  perform public.access_guard(uid, p_role, p_reason);
  d := array(select distinct trim(x) from unnest(coalesce(p_districts, '{}')) x where trim(x) <> '');
  if r.scope = 'agrodealer' and (p_agrodealer is null or not exists(select 1 from public.agrodealers where id = p_agrodealer)) then raise exception 'Pick the agrodealer this person manages.' using errcode = '22023'; end if;
  if r.scope = 'technician' and (p_technician is null or not exists(select 1 from public.technicians where id = p_technician)) then raise exception 'Pick the technician record for this person.' using errcode = '22023'; end if;
  if r.scope = 'district' and cardinality(d) = 0 then raise exception 'Give at least one district.' using errcode = '22023'; end if;
  if r.max_days is not null then
    ex := coalesce(ex, now() + make_interval(days => r.max_days));
    if ex > now() + make_interval(days => r.max_days) then raise exception 'This role can be granted for % days at most.', r.max_days using errcode = '22023'; end if;
  end if;
  if ex is not null and ex <= now() then raise exception 'The end date must be in the future.' using errcode = '22023'; end if;
  perform set_config('mdf.via', 'access_grant', true);
  if r.tier = 'privileged' then
    if exists(select 1 from public.admin_roles g where g.role = 'super_admin' and g.status = 'active' and g.user_id <> auth.uid() and g.user_id <> uid) then
      insert into public.access_requests(target, target_email, role, agrodealer_id, technician_id, districts, expires_at, reason, requested_by)
      values (uid, lower(trim(p_email)), p_role, case when r.scope = 'agrodealer' then p_agrodealer end, case when r.scope = 'technician' then p_technician end, d, ex, trim(p_reason), auth.uid());
      insert into public.admin_audit_log(action, target, detail) values ('access.requested', uid, jsonb_build_object('role', p_role, 'reason', trim(p_reason)));
      return 'pending_approval';
    end if;
    perform set_config('mdf.sod', 'single_custodian_waiver: no second super admin to approve', true);
  end if;
  perform public.access_apply(uid, p_role, case when r.scope = 'agrodealer' then p_agrodealer end, case when r.scope = 'technician' then p_technician end, d, ex, trim(p_reason), auth.uid());
  return p_role;
end $$;

create or replace function public.access_decide(p_id bigint, p_approve boolean, p_note text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare q public.access_requests;
begin
  if not public.has_perm('access.approve') or public.aal() <> 'aal2' then raise exception 'Only a super admin with two-step verification can approve.' using errcode = '42501'; end if;
  select * into q from public.access_requests where id = p_id and status = 'pending' for update;
  if q.id is null then raise exception 'Request not found or already decided.' using errcode = '22023'; end if;
  if q.requested_by = auth.uid() or q.target = auth.uid() then raise exception 'A second person must approve (you asked for it, or it is for you).' using errcode = '42501'; end if;
  update public.access_requests set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(), decided_at = now(), decision_note = p_note where id = p_id;
  if p_approve then
    perform set_config('mdf.via', 'two_person_approval', true);
    perform public.access_apply(q.target, q.role, q.agrodealer_id, q.technician_id, q.districts, q.expires_at, q.reason || ' (approved: ' || coalesce(p_note, 'ok') || ')', q.requested_by);
  else
    insert into public.admin_audit_log(action, target, detail) values ('access.request_rejected', q.target, jsonb_build_object('role', q.role, 'note', p_note));
  end if;
  return case when p_approve then 'approved' else 'rejected' end;
end $$;

create or replace function public.access_revoke(p_user uuid, p_reason text) returns text
language plpgsql security definer set search_path = '' as $$
begin
  perform public.access_guard(p_user, null, p_reason);
  perform set_config('mdf.via', 'access_revoke', true); perform set_config('mdf.reason', trim(p_reason), true);
  delete from public.admin_roles where user_id = p_user;
  return 'revoked';
end $$;

create or replace function public.access_suspend(p_user uuid, p_suspend boolean, p_reason text) returns text
language plpgsql security definer set search_path = '' as $$
begin
  perform public.access_guard(p_user, null, p_reason);
  perform set_config('mdf.via', case when p_suspend then 'access_suspend' else 'access_reactivate' end, true); perform set_config('mdf.reason', trim(p_reason), true);
  update public.admin_roles set status = case when p_suspend then 'suspended' else 'active' end where user_id = p_user;
  return case when p_suspend then 'suspended' else 'active' end;
end $$;

-- Periodic access review: keep (re-confirm) or remove. Nobody reviews themselves.
create or replace function public.access_review(p_user uuid, p_keep boolean, p_note text default null) returns text
language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_perm('access.review') or public.aal() <> 'aal2' then raise exception 'Access reviews need the review permission and two-step verification.' using errcode = '42501'; end if;
  if p_user = auth.uid() then raise exception 'Someone else must review your own access.' using errcode = '42501'; end if;
  if not p_keep then return public.access_revoke(p_user, coalesce(nullif(trim(p_note), ''), 'removed in access review')); end if;
  perform set_config('mdf.via', 'access_review', true); perform set_config('mdf.reason', coalesce(p_note, 'still needed'), true);
  update public.admin_roles set last_reviewed_at = now(), last_reviewed_by = auth.uid() where user_id = p_user;
  return 'kept';
end $$;

create or replace function public.access_register() returns table(user_id uuid, email text, role text, label text, tier text, scope text,
  agrodealer text, technician text, districts text[], status text, expires_at timestamptz, granted_by text, granted_at timestamptz, reason text,
  mfa_required boolean, mfa_enrolled boolean, last_sign_in_at timestamptz, last_reviewed_at timestamptz, reviewed_by text, review_due boolean, dormant boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.has_perm('access.read') then raise exception 'Access register: admins, executives and auditors only' using errcode = '42501'; end if;
  return query select g.user_id, u.email::text, g.role, r.label, r.tier, r.scope,
    (select a.name from public.agrodealers a where a.id = g.agrodealer_id), (select t.name from public.technicians t where t.id = g.technician_id),
    g.districts, case when g.expires_at is not null and g.expires_at <= now() then 'expired' else g.status end, g.expires_at,
    (select b.email::text from auth.users b where b.id = g.granted_by), g.granted_at, g.reason, r.mfa_required,
    exists(select 1 from auth.mfa_factors f where f.user_id = g.user_id and f.status = 'verified'), u.last_sign_in_at,
    g.last_reviewed_at, (select v.email::text from auth.users v where v.id = g.last_reviewed_by),
    coalesce(g.last_reviewed_at, g.granted_at) < now() - make_interval(days => coalesce(r.review_days, 180)),
    coalesce(u.last_sign_in_at, g.granted_at) < now() - interval '90 days'
  from public.admin_roles g join public.rbac_roles r on r.role = g.role left join auth.users u on u.id = g.user_id order by r.sort, u.email;
end $$;

-- ============ 7. Aggregate reports (no names, no phones) for stakeholders, lead farmers and auditors ============
create or replace function public.report_aggregates() returns table(month date, district text, crop text, module_id text, reporter_role text,
  sessions bigint, farmers bigint, women bigint, could_demonstrate bigint, full_sequence bigint, questions bigint, media bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.has_perm('reports.read') then raise exception 'Reports: not in your role' using errcode = '42501'; end if;
  return query
  with s as (select date_trunc('month', created_at)::date m, initcap(lower(trim(coalesce(t.district, '')))) d, t.crop c, t.module_id mo, t.reporter_role rr,
                    1 n, farmers_present f, women_present w, t.could_demonstrate cd, (steps_completed = 6)::int fs, 0 q, 0 me
             from public.training_sessions t where public.district_ok(t.district)
             union all select date_trunc('month', created_at)::date, initcap(lower(trim(coalesce(f.district, '')))), null, null, f.reporter_role, 0, 0, 0, 0, 0, 1, 0
             from public.feedback f where public.district_ok(f.district)
             union all select date_trunc('month', created_at)::date, initcap(lower(trim(coalesce(x.district, '')))), x.crop, x.module_id, x.reporter_role, 0, 0, 0, 0, 0, 0, 1
             from public.step_media x where x.review <> 'hidden' and public.district_ok(x.district))
  select s.m, nullif(s.d, ''), s.c, s.mo, s.rr, sum(s.n)::bigint, sum(s.f)::bigint, sum(s.w)::bigint, sum(s.cd)::bigint, sum(s.fs)::bigint, sum(s.q)::bigint, sum(s.me)::bigint
  from s group by 1, 2, 3, 4, 5 order by 1 desc, 2;
end $$;

-- ============ 8. Execute rights ============
revoke all on function public.claim_first_owner(), public.my_access(), public.audit_verify(), public.audit_signin(),
  public.access_grant(text, text, uuid, uuid, text[], timestamptz, text), public.access_decide(bigint, boolean, text),
  public.access_revoke(uuid, text), public.access_suspend(uuid, boolean, text), public.access_review(uuid, boolean, text),
  public.access_register(), public.report_aggregates() from public, anon;
grant execute on function public.claim_first_owner(), public.my_access(), public.audit_verify(), public.audit_signin(),
  public.access_grant(text, text, uuid, uuid, text[], timestamptz, text), public.access_decide(bigint, boolean, text),
  public.access_revoke(uuid, text), public.access_suspend(uuid, boolean, text), public.access_review(uuid, boolean, text),
  public.access_register(), public.report_aggregates(),
  public.my_role(), public.is_admin(), public.can_edit(), public.eff_role(), public.has_perm(text) to authenticated;
grant execute on function public.aal(), public.has_perm(text), public.eff_role(), public.my_scope(), public.scope_global(), public.my_agrodealer(),
  public.my_technician(), public.my_districts(), public.district_ok(text), public.lf_mine(uuid), public.lf_seen(uuid), public.plot_mine(uuid), public.plot_seen(uuid) to authenticated;
notify pgrst, 'reload schema';

-- ============ 1.6.0: board reports (same as migrations/20261130010000_board_reports.sql) ============
-- MDF back office 1.6.0: board reports (executive summary + full build report) inside the back office.
-- Readable only by C-suite / executive, stakeholder / donor and super admin, enforced by Row Level Security and checked again in the functions.
-- Every opening is written to the audit log. Re-run this file to publish a newer version of the reports (upsert by slug).
-- Needs 20261130000000_rbac_iam_pam.sql first. Idempotent.

insert into public.rbac_permissions(perm,label,sort) values ('reports.board','Board reports (executive summary, full report)',65)
on conflict (perm) do update set label = excluded.label, sort = excluded.sort;
insert into public.rbac_role_permissions(role,perm) values ('super_admin','reports.board'),('executive','reports.board'),('stakeholder','reports.board')
on conflict do nothing;

create table if not exists public.board_reports (
  slug text primary key check (slug ~ '^[a-z0-9-]{3,40}$'),
  title text not null,
  body_md text not null,
  source_url text,
  source_rev int,
  sort int not null default 100,
  published_at timestamptz not null default now()
);
alter table public.board_reports enable row level security;
drop policy if exists rb_select on public.board_reports;
create policy rb_select on public.board_reports for select to authenticated using (public.has_perm('reports.board'));
revoke all on public.board_reports from anon;
revoke insert, update, delete, truncate on public.board_reports from authenticated;
grant select on public.board_reports to authenticated;

create or replace function public.board_reports_list() returns table(slug text, title text, published_at timestamptz, source_rev int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.has_perm('reports.board') then raise exception 'Board reports: C-suite and stakeholders only' using errcode = '42501'; end if;
  return query select r.slug, r.title, r.published_at, r.source_rev from public.board_reports r order by r.sort, r.slug;
end $$;

create or replace function public.board_report(p_slug text) returns table(slug text, title text, body_md text, published_at timestamptz, source_rev int)
language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_perm('reports.board') then raise exception 'Board reports: C-suite and stakeholders only' using errcode = '42501'; end if;
  if not exists(select 1 from public.admin_audit_log a where a.actor = auth.uid() and a.action = 'report.viewed' and a.detail ->> 'report' = p_slug and a.at > now() - interval '1 hour') then
    insert into public.admin_audit_log(action, detail) values ('report.viewed', jsonb_build_object('report', p_slug));
  end if;
  return query select r.slug, r.title, r.body_md, r.published_at, r.source_rev from public.board_reports r where r.slug = p_slug;
end $$;
revoke all on function public.board_reports_list(), public.board_report(text) from public, anon;
grant execute on function public.board_reports_list(), public.board_report(text) to authenticated;

insert into public.board_reports(slug, title, body_md, source_url, source_rev, sort) values
 ('executive-summary', 'MDF pilot: executive summary', $md$# MDF pilot: executive summary

Nov 29, 2026 · Ed Mundondo

MDF puts "Digital Extension 101" into practice in northern Mozambique: technicians train lead farmers, who train their neighbours on demo plots. Like a radio show, the content team makes the programme once and it reaches every village through people farmers already trust.

## What MDF does for farmers today

Every lead farmer carries a pocket trainer on a basic phone. It works in the field with no signal. [Virtually Certain, 95%: tested by reloading the kit with no network]

- **A step-by-step guide for each of 8 crops:** maize, sesame, pigeon pea, groundnuts, tomato, cabbage, onion, and couve and leafy vegetables. Each guide has 6 steps that follow the season, from land preparation or nursery to storage or market. Every step has three things to do, one check, a photo and a short video. The guides are in English and Portuguese, and the photos and videos are stand-ins until the real ones are filmed. [Highly Confident, 90%: built and tested on a phone screen in both languages; whether this release is live yet is unconfirmed]
- **This week's job:** the home screen shows where the farmer is in the season and the next guide step for their demo plot crop. [Virtually Certain, 95%: seen in the kit screenshots]
- **Training by doing:** 5 maize training sessions, each taught as introduce, explain, demonstrate, practice, check and reinforce, on the demo plot. Groups are 8 to 25 farmers. [Virtually Certain, 95%: seen in the kit; group size from the programme's own figures]
- **Proof that people learned:** the lead farmer counts who came, including women, and who could show the practice back. [Highly Confident, 85%: counters seen in the kit; the women's count read from the team website, not checked on the phone]
- **A line to the technician:** questions, photos and videos from the plot, plus WhatsApp and phone buttons. [Virtually Certain, 95%: seen in the kit screenshots]
- **Local languages:** Emakhuwa and Cinyanja drafts wait for review by native speakers. Ciyao will be written by native speakers. [Virtually Certain, 95%: from the translation run reports]

The programme team sees all of this by week, district, crop and lead farmer, set against the targets of 300 lead farmers in 11 districts. [Virtually Certain, 95%: seen on the team website with test data; no real field data yet]

## Why it pays

- **Reach:** 300 lead farmers training groups of 8 to 25 reach **2,400 to 7,500 farmers per round**, with no extra extension staff. [Highly Confident, 90%: simple arithmetic from the programme's own numbers; assumes every lead farmer runs one training per round] It is one seed planted and many plants harvested.
- **Running cost:** the tools cost nothing to run today. The real spending is on people and content: checking the guides, filming, translation, and phone data for lead farmers. Videos download only when someone taps play, which keeps data bills small. [Highly Confident, 85%: every service runs on a free tier today; free-tier limits have not been tested at full programme scale]
- **Cost per farmer trained:** divide the programme's spending by the number of farmers trained, which MDF counts automatically. [Virtually Certain, 95%: the farmers-trained count is on the team website]
- **Yield and income:** these are not measured yet. Recording each demo plot's harvest and sales this season, beside a neighbour's plot, would give the first evidence of return. [Virtually Certain, 99%: no harvest or sales records exist in MDF today]

## Before the first season

1. The content team checks the crop guides and maize lessons, which are marked as samples today.
2. Film the real photos and videos, one crop at a time.
3. Native speakers review the local languages.
4. Choose the 2 or 3 starting districts and the lead farmers.

## Help shape the roadmap

The next steps are open. Please pick and rank the three that matter most to you, or add your own:

- A voice line for farmers who cannot read
- Spotting pests and disease from a photo
- Recording harvest and sales to measure yield and income
- Linking farmers to agrodealers for seed and inputs
- Weather and planting-date alerts
- Market prices for each crop
- Certificates for lead farmers who reach their targets

Two questions to answer as you rank: which crop matters most to your farmers this season, and which result would convince your board or funder?

*Confidence summary: 12 claims, 8 Virtually Certain and 4 Highly Confident. Each tag is like a weather forecast: Virtually Certain (95% or more) was checked directly, and Highly Confident (80 to 95%) has one small gap, named in the tag.*
$md$, 'https://claude.ai/artifact/QBabhVPuDqX9wdxTKRZK8X', 24, 10),
 ('full-report', 'MDF pilot: full build report, A to Z', $md$# MDF pilot: full build report, A to Z

Nov 29, 2026 · Ed Mundondo

MDF puts "Digital Extension 101" into practice in northern Mozambique: technicians train lead farmers, who train their neighbours on demo plots. Like a radio show, the content team makes the programme once and it reaches every village through people farmers already trust.

This report explains, from A to Z, what MDF does in the field today: what a lead farmer carries, how a training runs, what the programme team can see, and what it could return. It ends with open roadmap options for you to rank. Screenshots of sample screens are in the shared document and PDF version.

## A. How training flows: lessons go down the chain, results come back up

The top row is the people chain: the content team writes the guides, the agrodealer's technicians train 300 lead farmers in 11 districts, and each lead farmer trains groups of 8 to 25 neighbours. The bottom row is what MDF adds: the lead farmer's phone records each training, the programme team sees the results, and what they learn goes back into better lessons.

## B. What a lead farmer carries: a pocket trainer that works with no signal

The lead farmer opens MDF on a basic Android phone. Everything is saved on the phone, so it works in the field without signal. Records wait on the phone like letters by the door, and go out when the phone next finds signal. [Virtually Certain, 95%: tested by reloading the kit with no network]

| Screen | What the lead farmer does with it |
| --- | --- |
| Today | Sees the month of the season (November to April or May), this week's job for their demo plot crop, and a take-home reminder for farmers |
| Lessons | Opens the step-by-step guide for any of the 8 crops, and the 5 maize training sessions |
| Demo plot | Ticks off the demo plot checklist and sends photos of the plot |
| Help | Calls or WhatsApps their technician, sends a question, and sees who does what in the programme |
| Me | Sets their name, role, village, district, planting date and demo plot crop |

*The kit on a phone: Today with this week's guide step, Lessons with all 8 crops, the groundnut guide, and the tomato guide in Portuguese. Photos and videos are stand-ins marked MOCK. [Virtually Certain, 95%: every screen in the table above is seen in these screenshots]*

## C. The crop guides: 8 crops, 6 steps each, following the season

Each crop has a step-by-step guide that follows the farming year, from preparing the land or nursery to storing or selling. Every step has three things to do, one check to make sure it was done right, a photo and a short video. The guides are in English and Portuguese. [Highly Confident, 90%: built and tested on a phone screen in both languages; whether this release is live yet is unconfirmed]

| Crop | 1 | 2 | 3 | 4 | 5 | 6 |
| --- | --- | --- | --- | --- | --- | --- |
| Maize | Clear and mark the land | Plant on moist soil | Fill gaps, weed and top-dress | Scout for fall armyworm | Harvest at maturity | Dry well and store sealed |
| Sesame | Make a fine, level seedbed | Sow thin and shallow | Thin and weed early | Check leaves and pods | Cut before pods split | Dry upright, shake out, store clean |
| Pigeon pea | Plan rows with the maize | Plant with the first rains | Thin, weed, let it grow on | Watch pods at flowering | Pick dry pods in rounds | Thresh and protect from weevils |
| Groundnuts | Loosen light soil | Plant whole seed early | Weed early, then leave the soil alone | Stop rosette and leaf spot | Test-lift, then harvest | Dry fast, sort, store dry |
| Tomato | Raise strong seedlings | Transplant in the cool of the day | Stake, mulch, water at the base | Find Tuta and blight early | Pick at first colour | Sort in shade, pack in crates |
| Cabbage | Raise seedlings in a nursery | Transplant at 4 to 5 leaves | Water steadily and feed | Look under the leaves | Cut firm heads | Keep cool and sell fast |
| Onion | Grow pencil-thick seedlings | Transplant shallow and close | Weed by hand often | Check for thrips and leaf blotch | Harvest when tops fall | Cure in shade, store airy |
| Couve and leafy vegetables | Make rich beds near water | Sow or transplant couve | Water, mulch, feed | Remove aphids and caterpillars | Pick lower leaves often | Keep fresh and sell the same day |

The guide text is a sample until the content team checks it. The photos and videos are drawn stand-ins, clearly stamped MOCK, so nobody mistakes them for field evidence. Each one comes with a shot list, so a film crew knows exactly what the real photo and video must show. Swapping in a real one is like putting a new record in the same slot of the crate. Videos only download when someone taps play, which keeps phone data costs low. [Highly Confident, 85%: from the build notes; real data use on lead farmers' phones not yet measured]

*The 48 stand-in photos: one row per crop and one picture per step. Each step also has a short stand-in video.*

## D. How a training session runs on the demo plot

The lead farmer teaches by doing, not by lecturing. Each of the 5 maize training sessions follows the same 6 steps:

1. **Introduce:** why this practice matters now.
2. **Explain:** what to do, with the picture.
3. **Demonstrate:** the lead farmer does it on the demo plot.
4. **Practice:** farmers do it themselves. A usual group is 8 to 25.
5. **Check:** who can show it back correctly.
6. **Reinforce:** a take-home reminder.

The five maize sessions are preparing for planting, planting correctly, early crop management, crop protection, and harvest and marketing. At the end, the lead farmer taps + and − to count farmers present, women present, and farmers who could demonstrate the practice. That last number is the clearest sign that a training worked. [Moderately Confident, 70%: it is the concept note's main learning indicator, but its link to what farmers do on their own plots is not yet proven; confirm with adoption checks at mid-season] Farmers' questions, and photos or short videos from the plot, go to the technician from the same screen.

## E. What the programme team sees: every training, by place, crop and person

Technicians and managers sign in to a private website and see what is happening in the field, week by week. It is like a coach watching the match from the stand: they spot who is doing well and who needs help. [Virtually Certain, 95%: every view below is seen on the team website, with test data only so far]

- **Overview:** farmers trained, women reached, training sessions, active lead farmers, the share of farmers who could demonstrate, and how far all the lead farmers have got through the 6 steps. Each figure shows its change from the last period.
- **Programme targets:** active lead farmers out of 300, districts reached out of 11, average group size, and the share of trainings with 8 to 25 farmers. A warning shows when groups are too small or too big.
- **Highlights:** the strongest and weakest training session, the busiest district, questions waiting, and photos to review.
- **Trends and map:** any figure split by district, village, lead farmer, crop, role or training session, plus a map of northern Mozambique with every district and demo plot.
- **Field photos and videos:** grouped by demo plot and step. The technician marks each one *Good* or *Needs help*.
- **Partners and people:** agrodealers, technicians and lead farmers, with who reports to whom.
- **Questions inbox:** farmers' questions, waiting for the technician's answer.

## F. Farmers' own languages

One tap switches the kit between English, Portuguese, Emakhuwa, Cinyanja and Ciyao, even with no signal. Where a phrase is not translated yet, that phrase shows in English, so no screen is ever blank. [Virtually Certain, 95%: tested in the kit]

- **Emakhuwa and Cinyanja:** first drafts come from free, public translation tools and are marked "draft" until a native speaker checks them.
- **Ciyao:** no free translation tool exists yet, so native speakers will write it.
- **Crop names are protected.** An early test turned "sesame" into "water soup" and "pigeon pea" into "pigeon fish" in Cinyanja. Now any draft that gets an agreed crop or pest name wrong is thrown out. [Virtually Certain, 95%: seen in the translation test run] A list of 22 farming words in Portuguese is ready for a technician to fill in.

## G. Return on investment

| Lever | What MDF gives | How to judge it | Confidence |
| --- | --- | --- | --- |
| Reach | 300 lead farmers × 8 to 25 farmers per group = 2,400 to 7,500 farmers per training round | Farmers trained, counted automatically, by district | Highly Confident, 90%: arithmetic from programme figures; assumes every lead farmer trains once per round |
| Quality | Every session counts who could demonstrate the practice | Share of farmers who could demonstrate, by lead farmer and crop | Virtually Certain, 95%: counter seen in the kit |
| Inclusion | Women counted at every session | Share of women reached | Highly Confident, 85%: seen on the team website, not checked on the phone |
| Speed | Questions and photos reach the technician the same week | Questions answered, photos marked "Needs help" | Moderately Confident, 70%: depends on signal and on technicians answering; measure in the first month |
| Cost | No running cost for the tools today | Cost per farmer trained = programme spending ÷ farmers trained | Highly Confident, 85%: free tiers today; limits not tested at full scale |
| Yield and income | Not measured yet | Harvest and sales on each demo plot beside a neighbour's plot, this season | Virtually Certain, 99%: no harvest records exist in MDF today |

Where the money goes is people and content, not software: checking the guides, filming the real photos and videos, translation, and phone data for lead farmers. Like a seed bank, the guides are made once and planted again every season.

## H. What has been delivered, and when

| Date | Delivered |
| --- | --- |
| 29 Nov 2026 | Step-by-step guides for 8 crops in English and Portuguese, with stand-in photos and videos (built and tested; live status unconfirmed) |
| 29 Nov 2026 | Crops, roles, season calendar and programme targets in both the kit and the team website |
| 28 Nov 2026 | Trends, map and per-session views for the programme team; local-language drafts with protected crop names |
| 27 Nov 2026 | Team website redesigned around the key figures; colleagues can be added by email |
| 26 Nov 2026 | Both tools live; photos and videos from the field; one-tap language switch |
| 25 Nov 2026 | First version: offline kit with 5 maize sessions, team website with the 8 concept-note indicators |

## I. Before the first season

- [ ] The content team checks the crop guides and the maize sessions (spacing, rates, pest advice)
- [ ] Film the real photos and videos, one crop at a time, starting with the first demo plot crop
- [ ] A native technician fills in the farming word list; native speakers review the languages
- [ ] Choose the 2 or 3 starting districts and their lead farmers
- [ ] Decide how to record demo plot harvests, so yield can be compared at season end
- [ ] Clear the test data before real use

## J. Help shape the roadmap

The roadmap is open. The options below are in no particular order: please rank them from most to least important, add your own, and say why.

| Option | What it would do for farmers |
| --- | --- |
| Voice line | Lessons by phone call for farmers who cannot read |
| Pest and disease check from a photo | Faster advice when fall armyworm, Tuta or blight appears |
| Harvest and sales records | Measures yield and income, the strongest proof of return |
| Input links to agrodealers | Farmers order seed and inputs from the agrodealer who trained them |
| Weather and planting alerts | Timely reminders to plant, spray or harvest |
| Market prices | Better selling decisions for each crop |
| Lead farmer recognition | Certificates or rewards for lead farmers who reach their targets |

Questions to guide your choice:

1. Which crop matters most to your farmers this season?
2. Which result would convince your board or funder: farmers reached, practices adopted, or yield and income?
3. What do your technicians struggle with most in the field today?
4. Who will film the real photos and videos, and when?

*Confidence summary: 14 rated claims, 7 Virtually Certain, 5 Highly Confident and 2 Moderately Confident. Each tag works like a weather forecast: Virtually Certain (95% or more) was checked directly, Highly Confident (80 to 95%) has one small gap, and Moderately Confident (60 to 80%) is a reasonable reading that the first season should confirm. The tag says how to check it.*
$md$, 'https://claude.ai/artifact/WLLsLYkDvMyZf7w9BQ8nHc', 26, 20)
on conflict (slug) do update set title = excluded.title, body_md = excluded.body_md, source_url = excluded.source_url,
  source_rev = excluded.source_rev, sort = excluded.sort, published_at = now();
notify pgrst, 'reload schema';
