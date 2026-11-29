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
