\set ON_ERROR_STOP 1
-- MDF 1.6.0 RBAC / IAM / PAM test, Postgres 16 with the auth + storage stubs.
-- Run from supabase/tests on an empty database:  psql -f auth_stub.sql -f storage_stub.sql -f rbac_test.sql
-- schema_1.5.0.sql = supabase/schema.sql as it was in 1.5.0 (git show 5b0075a:supabase/schema.sql > schema_1.5.0.sql)

-- ---------- 1. Upgrade path: the 1.5.0 database (owner / viewer) becomes the 1.6.0 roles ----------
\i schema_1.5.0.sql
insert into auth.users(id,email) values
 ('11111111-1111-4111-8111-111111111111','ed@example.org'),('22222222-2222-4222-8222-222222222222','pm@example.org'),
 ('33333333-3333-4333-8333-333333333333','dealer@example.org'),('44444444-4444-4444-8444-444444444444','tech@example.org'),
 ('55555555-5555-4555-8555-555555555555','donor@example.org'),('66666666-6666-4666-8666-666666666666','auditor@example.org'),
 ('77777777-7777-4777-8777-777777777777','admin@example.org'),('88888888-8888-4888-8888-888888888888','admin2@example.org'),
 ('99999999-9999-4999-8999-999999999999','ed2@example.org'),('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','ceo@example.org'),
 ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','lf@example.org'),('cccccccc-cccc-4ccc-8ccc-cccccccccccc','farmer@example.org');
insert into admin_roles(user_id, role) values ('11111111-1111-4111-8111-111111111111','owner'),('22222222-2222-4222-8222-222222222222','viewer');
insert into admin_audit_log(action) values ('legacy_row');
\i ../migrations/20261130000000_rbac_iam_pam.sql
\i ../migrations/20261130000000_rbac_iam_pam.sql
\i ../migrations/20261130010000_board_reports.sql
\i ../migrations/20261130010000_board_reports.sql
do $$ begin if (select role from admin_roles where user_id='11111111-1111-4111-8111-111111111111') <> 'super_admin'
   or (select role from admin_roles where user_id='22222222-2222-4222-8222-222222222222') <> 'programme_officer' then raise exception 'mapping'; end if;
   raise notice 'PASS owner -> super_admin, viewer -> programme_officer'; end $$;
\i ../schema.sql
do $$ begin if exists(select 1 from pg_policies where policyname in ('adm_read','adm_write','adm_edit','adm_del','self_read','owner_read')) then raise exception 'old policy back'; end if;
   if exists(select 1 from pg_proc where proname in ('admin_grant','set_admin_role','admin_team')) then raise exception 'old function back'; end if;
   raise notice 'PASS migration runs twice and a full schema.sql re-run leaves only RBAC policies'; end $$;

-- Field data: sample agrodealers ...01 Lichinga and ...02 Cuamba come from schema.sql
insert into technicians(id, agrodealer_id, name) values ('00000000-0000-4000-8000-0000000000a1','00000000-0000-4000-8000-000000000002','Tecnico Cuamba');
insert into lead_farmers(id, agrodealer_id, technician_id, name, district) values
 ('00000000-0000-4000-8000-0000000000b1','00000000-0000-4000-8000-000000000001',null,'Ana Lichinga','Lichinga'),
 ('00000000-0000-4000-8000-0000000000b2','00000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-0000000000a1','Bento Cuamba','Cuamba'),
 ('00000000-0000-4000-8000-0000000000b3',null,null,'Carla Montepuez','Montepuez');
insert into demo_plots(id, lead_farmer_id, crop) values ('00000000-0000-4000-8000-0000000000c1','00000000-0000-4000-8000-0000000000b1','maize'),
 ('00000000-0000-4000-8000-0000000000c2','00000000-0000-4000-8000-0000000000b2','sesame');
set role anon; select set_config('request.jwt.role','anon',false), set_config('request.jwt.sub','',false), set_config('request.jwt.aal','',false);
insert into training_sessions(device_id,district,crop,module_id,steps_completed,farmers_present,women_present,could_demonstrate) values
 ('dev-lich-01','Lichinga','maize','m1',6,20,12,15),('dev-lich-01',' lichinga ','maize','m2',5,18,9,10),
 ('dev-cuam-01','Cuamba','sesame','m1',6,12,6,8),('dev-mont-01','Montepuez','maize','m1',6,25,10,20);
insert into feedback(device_id,district,message) values ('dev-lich-01','Lichinga','Folhas amarelas'),('dev-cuam-01','Cuamba','Pragas no gergelim');
insert into storage.objects(bucket_id,name) values ('step-media','dev-lich-01/20261130/m1-practice-01.jpg'),('step-media','dev-cuam-01/20261130/m1-practice-02.jpg');
insert into step_media(device_id,storage_path,kind,mime,bytes,module_id,step_id,district) values
 ('dev-lich-01','dev-lich-01/20261130/m1-practice-01.jpg','photo','image/jpeg',1000,'m1','practice','Lichinga'),
 ('dev-cuam-01','dev-cuam-01/20261130/m1-practice-02.jpg','photo','image/jpeg',1000,'m1','practice','Cuamba');
do $$ begin perform public.access_grant('pm@example.org','programme_manager',null,null,'{}',null,'test reason'); raise exception 'anon granted';
   exception when insufficient_privilege then raise notice 'PASS anon cannot call access functions'; end $$;
reset role;

-- ---------- 2. MFA: privileged roles get nothing until two-step verified ----------
set role authenticated; select set_config('request.jwt.role','authenticated',false), set_config('request.jwt.sub','11111111-1111-4111-8111-111111111111',false), set_config('request.jwt.aal','aal1',false);
do $$ begin if (select count(*) from training_sessions) <> 0 or (my_access()->>'mfa_ok')::boolean then raise exception 'aal1 super admin saw data'; end if;
   raise notice 'PASS super admin without MFA sees 0 rows and is asked for two-step'; end $$;
do $$ begin perform access_grant('pm@example.org','programme_manager',null,null,'{}',null,'needs edit'); raise exception 'aal1 granted';
   exception when insufficient_privilege then raise notice 'PASS no grants without MFA'; end $$;
select set_config('request.jwt.aal','aal2',false);
do $$ begin if (select count(*) from training_sessions) <> 4 then raise exception 'aal2 super admin count'; end if; raise notice 'PASS super admin with MFA sees all 4 sessions'; end $$;

-- ---------- 3. Granting: reason, no self-grant, scope rules, time boxes, non-grantable farmer ----------
do $$ begin perform access_grant('pm@example.org','programme_manager',null,null,'{}',null,''); raise exception 'no reason accepted';
   exception when invalid_parameter_value then raise notice 'PASS a reason is required'; end $$;
do $$ begin perform access_grant('ed@example.org','programme_officer',null,null,'{}',null,'demote myself'); raise exception 'self grant';
   exception when insufficient_privilege then raise notice 'PASS nobody changes their own access'; end $$;
do $$ begin perform access_grant('farmer@example.org','farmer',null,null,'{}',null,'kit user'); raise exception 'farmer granted';
   exception when invalid_parameter_value then raise notice 'PASS farmer role is kit-only (not grantable)'; end $$;
do $$ begin perform access_grant('dealer@example.org','agrodealer',null,null,'{}',null,'pilot agrodealer'); raise exception 'dealer without scope';
   exception when invalid_parameter_value then raise notice 'PASS agrodealer must be tied to an agrodealer'; end $$;
do $$ begin perform access_grant('lf@example.org','lead_farmer',null,null,'{}',null,'district report'); raise exception 'lf without district';
   exception when invalid_parameter_value then raise notice 'PASS lead farmer needs a district'; end $$;
do $$ begin perform access_grant('donor@example.org','stakeholder',null,null,'{}',now()+interval '400 days','donor dashboard'); raise exception 'too long';
   exception when invalid_parameter_value then raise notice 'PASS stakeholder access capped at 365 days'; end $$;
select access_grant('nobody@example.org','stakeholder',null,null,'{}',null,'test unknown') = 'no_account' as pass_unknown_email;
select access_grant('PM@example.org ','programme_manager',null,null,'{}',null,'runs the programme');
select access_grant('dealer@example.org','agrodealer','00000000-0000-4000-8000-000000000001',null,'{}',null,'Lichinga agrodealer owner');
select access_grant('tech@example.org','technician',null,'00000000-0000-4000-8000-0000000000a1','{}',null,'Cuamba technician');
select access_grant('donor@example.org','stakeholder',null,null,'{}',null,'donor quarterly reporting');
select access_grant('lf@example.org','lead_farmer',null,null,array['Montepuez'],null,'lead farmer report');
select access_grant('auditor@example.org','auditor',null,null,'{}',now()+interval '30 days','ISO 27001 internal audit');
select access_grant('ceo@example.org','executive',null,null,'{}',null,'CEO oversight');
do $$ begin if (select expires_at from admin_roles where user_id='55555555-5555-4555-8555-555555555555') not between now()+interval '364 days' and now()+interval '366 days'
   then raise exception 'default expiry'; end if; raise notice 'PASS stakeholder gets a 365-day end date by default'; end $$;
select access_grant('admin@example.org','admin',null,null,'{}',null,'access desk');
do $$ begin if not exists(select 1 from admin_audit_log where action='access.granted' and detail->>'sod' like 'single_custodian%') then raise exception 'waiver not logged'; end if;
   raise notice 'PASS single-custodian admin grant is logged as a waiver'; end $$;
select access_grant('ed2@example.org','super_admin',null,null,'{}',null,'second custodian');
do $$ begin if access_grant('admin2@example.org','admin',null,null,'{}',null,'second access admin') <> 'pending_approval' then raise exception 'no 4-eyes'; end if;
   if exists(select 1 from admin_roles where user_id='88888888-8888-4888-8888-888888888888') then raise exception 'applied early'; end if;
   raise notice 'PASS privileged grant waits for a second super admin'; end $$;
do $$ begin perform access_decide((select max(id) from access_requests), true, 'self'); raise exception 'self approve';
   exception when insufficient_privilege then raise notice 'PASS requester cannot approve own request'; end $$;
reset role;

-- ---------- 4. Each role sees only its slice ----------
create or replace function pg_temp.who(u text, aal text default 'aal2') returns void language sql as
$$ select set_config('request.jwt.sub', u, false), set_config('request.jwt.aal', aal, false), set_config('request.jwt.role','authenticated',false) $$;
set role authenticated;
select pg_temp.who('99999999-9999-4999-8999-999999999999');
select access_decide((select max(id) from access_requests), true, 'checked with HR');
do $$ begin if (select role from admin_roles where user_id='88888888-8888-4888-8888-888888888888') <> 'admin' then raise exception 'approve'; end if;
   raise notice 'PASS second super admin approves; grant applied'; end $$;

select pg_temp.who('22222222-2222-4222-8222-222222222222');
do $$ begin if (select count(*) from training_sessions) <> 4 then raise exception 'pm'; end if;
   delete from feedback where district = 'Cuamba'; if (select count(*) from feedback) <> 1 then raise exception 'pm delete'; end if;
   raise notice 'PASS programme manager sees all districts and can delete'; end $$;

select pg_temp.who('33333333-3333-4333-8333-333333333333', 'aal1');
do $$ begin if (select count(*) from training_sessions) <> 2 then raise exception 'dealer sessions %', (select count(*) from training_sessions); end if;
   if (select count(*) from lead_farmers) <> 1 or (select count(*) from demo_plots) <> 1 or (select count(*) from step_media) <> 1 then raise exception 'dealer scope'; end if;
   if (select count(*) from storage.objects) <> 1 then raise exception 'dealer objects'; end if;
   raise notice 'PASS agrodealer sees only Lichinga (2 sessions, own lead farmer, plot, photo file)'; end $$;
insert into lead_farmers(agrodealer_id, name, district) values ('00000000-0000-4000-8000-000000000001','Dina Lichinga','Lichinga');
do $$ begin insert into lead_farmers(agrodealer_id, name, district) values ('00000000-0000-4000-8000-000000000002','Spy','Cuamba'); raise exception 'other dealer insert';
   exception when insufficient_privilege then raise notice 'PASS agrodealer adds lead farmers only for their own shop'; end $$;
do $$ declare n int; begin update feedback set status='answered', answer='x'; get diagnostics n = row_count; if n <> 0 then raise exception 'dealer answered'; end if;
   delete from training_sessions; get diagnostics n = row_count; if n <> 0 then raise exception 'dealer deleted'; end if;
   raise notice 'PASS agrodealer cannot answer questions or delete rows'; end $$;

select pg_temp.who('44444444-4444-4444-8444-444444444444', 'aal1');
do $$ declare n int; begin if (select count(*) from training_sessions) <> 1 or (select count(*) from lead_farmers) <> 1 then raise exception 'tech scope'; end if;
   update step_media set review='good' where district='Cuamba'; get diagnostics n = row_count; if n <> 1 then raise exception 'tech review'; end if;
   update step_media set review='good' where district='Lichinga'; get diagnostics n = row_count; if n <> 0 then raise exception 'tech out of district'; end if;
   insert into plot_observations(plot_id, notes) values ('00000000-0000-4000-8000-0000000000c2','germinated');
   raise notice 'PASS technician: Cuamba only, reviews Cuamba photos, records own plot'; end $$;
do $$ begin insert into plot_observations(plot_id, notes) values ('00000000-0000-4000-8000-0000000000c1','not mine'); raise exception 'tech other plot';
   exception when insufficient_privilege then raise notice 'PASS technician cannot write other plots'; end $$;

select pg_temp.who('55555555-5555-4555-8555-555555555555', 'aal1');
do $$ begin if (select count(*) from training_sessions) + (select count(*) from lead_farmers) + (select count(*) from feedback) <> 0 then raise exception 'donor raw'; end if;
   if (select sum(farmers) from report_aggregates()) <> 75 then raise exception 'donor agg %', (select sum(farmers) from report_aggregates()); end if;
   raise notice 'PASS stakeholder: no raw rows or names, aggregate report = 75 farmers'; end $$;
do $$ begin perform access_register(); raise exception 'donor register'; exception when insufficient_privilege then raise notice 'PASS stakeholder cannot see who has access'; end $$;

select pg_temp.who('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'aal1');
do $$ begin if (select sum(farmers) from report_aggregates()) <> 25 then raise exception 'lf agg'; end if; raise notice 'PASS lead farmer report = own district only (25)'; end $$;

select pg_temp.who('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'aal1');
do $$ begin if (select count(*) from training_sessions) <> 0 then raise exception 'ceo no mfa'; end if; raise notice 'PASS executive needs MFA too'; end $$;
select pg_temp.who('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
do $$ begin if (select count(*) from training_sessions) <> 4 or (select count(*) from admin_audit_log) = 0 then raise exception 'ceo'; end if; raise notice 'PASS executive reads all districts and the audit log'; end $$;
do $$ begin insert into agrodealers(name) values ('x'); raise exception 'ceo wrote'; exception when insufficient_privilege then raise notice 'PASS executive is read-only'; end $$;

select pg_temp.who('77777777-7777-4777-8777-777777777777');
do $$ begin if (select count(*) from training_sessions) <> 0 or (select count(*) from agrodealers) <> 2 then raise exception 'admin data'; end if;
   raise notice 'PASS access admin sees the directory but no programme data (separation of duties)'; end $$;
select access_grant('farmer@example.org','programme_officer',null,null,'{}',null,'M&E officer');
do $$ begin perform access_grant('farmer@example.org','executive',null,null,'{}',null,'promote'); raise exception 'admin made exec';
   exception when insufficient_privilege then raise notice 'PASS access admin cannot grant privileged / C-suite roles'; end $$;
do $$ begin perform access_revoke('11111111-1111-4111-8111-111111111111','remove the boss'); raise exception 'admin removed SA';
   exception when insufficient_privilege then raise notice 'PASS access admin cannot remove a super admin'; end $$;
do $$ begin update admin_roles set role='super_admin' where user_id = auth.uid(); raise exception 'direct write';
   exception when insufficient_privilege then raise notice 'PASS nobody writes the roles table directly from the browser'; end $$;
select access_review('22222222-2222-4222-8222-222222222222', true, 'Q4 review: still runs the programme');
do $$ begin perform access_review(auth.uid(), true, 'me'); raise exception 'self review'; exception when insufficient_privilege then raise notice 'PASS no self-review'; end $$;
select access_suspend('33333333-3333-4333-8333-333333333333', true, 'left the shop');

select pg_temp.who('33333333-3333-4333-8333-333333333333', 'aal1');
do $$ begin if (select count(*) from training_sessions) <> 0 then raise exception 'suspended'; end if; raise notice 'PASS suspended agrodealer sees nothing'; end $$;

select pg_temp.who('66666666-6666-4666-8666-666666666666');
do $$ declare v record; begin select * into v from audit_verify(); if not v.ok then raise exception 'chain broken at %', v.first_bad_seq; end if;
   if (select count(*) from training_sessions) <> 0 then raise exception 'auditor data'; end if;
   if (select count(*) from access_register()) < 10 then raise exception 'register'; end if;
   if not (select review_due is false from access_register() where email='pm@example.org') then raise exception 'review flag'; end if;
   raise notice 'PASS auditor: audit chain verifies (% rows), register lists everyone, no programme data', v.rows_checked; end $$;
do $$ begin perform access_grant('farmer@example.org','stakeholder',null,null,'{}',null,'try'); raise exception 'auditor granted';
   exception when insufficient_privilege then raise notice 'PASS auditor cannot grant'; end $$;
reset role;

-- ---------- 4b. Board reports: C-suite, stakeholders and super admin only ----------
set role authenticated;
select pg_temp.who('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
do $$ begin if (select count(*) from board_reports_list()) <> 2 or (select length(body_md) from board_report('full-report')) < 5000 then raise exception 'ceo reports'; end if;
   raise notice 'PASS C-suite opens both board reports'; end $$;
select pg_temp.who('55555555-5555-4555-8555-555555555555', 'aal1');
do $$ begin if (select count(*) from board_reports) <> 2 then raise exception 'donor reports'; end if; raise notice 'PASS stakeholder opens both board reports'; end $$;
select pg_temp.who('11111111-1111-4111-8111-111111111111', 'aal1');
do $$ begin if (select count(*) from board_reports) <> 0 then raise exception 'sa no mfa'; end if; raise notice 'PASS super admin without two-step cannot read board reports'; end $$;
do $$ declare u text; begin
  foreach u in array array['22222222-2222-4222-8222-222222222222','77777777-7777-4777-8777-777777777777','66666666-6666-4666-8666-666666666666','44444444-4444-4444-8444-444444444444','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'] loop
    perform pg_temp.who(u);
    if (select count(*) from board_reports) <> 0 then raise exception 'leak to %', u; end if;
    begin perform board_report('full-report'); raise exception 'rpc leak to %', u; exception when insufficient_privilege then null; end;
  end loop;
  raise notice 'PASS programme manager, access admin, auditor, technician and lead farmer cannot read board reports (RLS and function)'; end $$;
do $$ begin update board_reports set title = 'x'; raise exception 'edit'; exception when insufficient_privilege then raise notice 'PASS nobody edits board reports from the browser'; end $$;
reset role;
do $$ begin if (select count(*) from admin_audit_log where action = 'report.viewed') < 1 then raise exception 'views not logged'; end if; raise notice 'PASS every report opening is logged'; end $$;

-- ---------- 5. Audit log: who did what, append-only, tamper-evident ----------
do $$ begin if not exists(select 1 from admin_audit_log where action='access.granted' and detail->>'via'='access_grant' and detail->>'reason'='Cuamba technician' and actor_email='ed@example.org') then raise exception 'grant log'; end if;
   if not exists(select 1 from admin_audit_log where action='data.delete' and detail->>'table'='feedback') then raise exception 'delete log'; end if;
   if not exists(select 1 from admin_audit_log where action='access.reviewed_keep') then raise exception 'review log'; end if;
   raise notice 'PASS role changes, reviews and deletes are logged with who, why and how'; end $$;
do $$ begin update admin_audit_log set detail='{}' where seq=1; raise exception 'audit edited'; exception when insufficient_privilege then raise notice 'PASS audit log is append-only (even for the database owner)'; end $$;
do $$ begin delete from admin_audit_log; raise exception 'audit deleted'; exception when insufficient_privilege then raise notice 'PASS audit rows cannot be deleted'; end $$;
-- Someone with full database control disables the guard and rewrites history: the chain catches it
alter table admin_audit_log disable trigger audit_append_only; update admin_audit_log set detail = '{"reason":"nothing to see"}' where seq = 3; alter table admin_audit_log enable trigger audit_append_only;
set role authenticated; select pg_temp.who('66666666-6666-4666-8666-666666666666');
do $$ declare v record; begin select * into v from audit_verify(); if v.ok or v.first_bad_seq <> 3 then raise exception 'tamper not caught'; end if; raise notice 'PASS tampering detected at row %', v.first_bad_seq; end $$;
reset role;
select set_config('request.jwt.sub','99999999-9999-4999-8999-999999999999',false);
delete from admin_roles where user_id = '11111111-1111-4111-8111-111111111111';
do $$ begin delete from admin_roles where user_id = '99999999-9999-4999-8999-999999999999'; raise exception 'last SA removed';
   exception when insufficient_privilege then raise notice 'PASS the last super admin cannot be removed from the app'; end $$;
select set_config('request.jwt.sub','',false);
\echo ALL RBAC TESTS PASSED
