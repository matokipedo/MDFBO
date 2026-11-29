-- MDF 1.5.0 / kit 1.4.0: who sent each row, from the organogram (agrodealer -> technician -> lead farmer -> farmer).
-- The kit's "My role" drop-down (after the name under Me) fills reporter_role. Idempotent; paste into the SQL editor and Run.
do $$ declare t text;
begin
  foreach t in array array['training_sessions','feedback','step_media'] loop
    execute format('alter table public.%I add column if not exists reporter_role text', t);
    execute format('alter table public.%I drop constraint if exists %I', t, t || '_reporter_role_chk');
    execute format('alter table public.%I add constraint %I check (reporter_role is null or reporter_role in (''agrodealer'',''technician'',''lead_farmer'',''farmer''))', t, t || '_reporter_role_chk');
  end loop;
end $$;
-- New crop ids used by the kit and back office (no constraint change needed; crop columns already accept [a-z_]{2,20}):
-- maize, sesame, pigeonpea, groundnut, tomato, cabbage, onion, leafy
notify pgrst, 'reload schema';
