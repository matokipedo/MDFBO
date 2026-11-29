# Changelog

## 1.0.0 (2026-11-25)
- First draft of the DFLES Twin Deck pair: offline Lead Farmer Kit (maize, 5 modules, 6-step flow, PT/EN), back office (indicators, sessions, plots, questions, partners, settings), Supabase schema with RLS, rate limit and sample flags.

## 1.2.0 (2026-11-26)
- Photos & videos tab: field uploads grouped by demo plot, module and step, with signed links (1 h), filters, and Good / Needs help / Hide review.
- Migration 20261126020000_step_media.sql: step_media table + private step-media bucket (anon upload-only, admins view). Tested on Postgres 16 with a storage stub.

## 1.3.0 (2026-11-27)
- New look and layout taken from the house back-office template: sticky header with icon, version tag, Auto/Light/Dark + Warm buttons, View kit and Sign out; underlined tab bar with badges (open questions, new photos); version footer.
- Overview rebuilt in the insight-page format: window picker (7 days to season), six key-metric tiles with change vs the previous period and daily sparklines, highlights (strongest and weakest module, busiest district, questions waiting, photos to review), learning by module, still-to-measure indicators, top lead farmers and villages, pipeline health, CSV export.
- Sign-in screen with provider logos, passkeys, reset password; first owner is now claimed with an explicit button instead of automatically.
- Answers and review notes use an in-page box instead of browser pop-ups; toasts replace alerts.
- Settings: Team card (owner adds people by email as viewer, editor or owner), sign-in methods with passkeys, safety checklist.
- Connection settings moved to config.js; supabase-js loads with an integrity hash.
- Version footer on every screen, including sign-in, new password and no-access.
- Migration 20261127000000_team_by_email.sql: admin_grant(email, role) and admin_team(). Tested on Postgres 16 (supabase/tests/team_test.sql).

## 1.4.0 (2026-11-28)
- Closer match to the Triber back office: three new drill-down tabs built the same way as Triber's Trends / Places / Music.
- Trends: pick a measure (farmers trained, women, sessions, active lead farmers, could demonstrate, questions, photos & videos), split it (module, step, district, village, lead farmer, crop, language, question type, demo plot), pick a period; line chart with hover tooltip, this vs previous table, click a row to zoom in (filter chips).
- Places: map of northern Mozambique with district circles and demo-plot squares; click a district to see its villages.
- Lessons: the same drill-down starting from the five modules.
- Overview: key-metric tiles open Trends on that measure; new Top districts section with the map (like Triber's Top cities).

## 1.4.1 (2026-11-28)
- Matokipedo branding footer ("Live infrastructure monitoring by Matokipedo" with the avatar) under the version footer on every screen, from the shared `mk-brand.js` snippet; it takes the footer's own colour in every theme.

## 1.5.0 (2026-11-29)
- Crops: field crops (maize, sesame, pigeon pea, groundnuts) and horticulture (tomato, cabbage, onion, couve / leafy vegetables) in the demo plot form, tables and Trends.
- Organogram on Partners & people: agrodealer → technician → lead farmers (target 300 in 11 districts) → farmers (8–25 per training), with live counts. New Technicians list and form; lead farmers link to a technician.
- Overview: season line (November, or December in some regions, to April/May) and Programme targets tiles: active lead farmers of 300, districts of 11, average group size, share of trainings with 8–25 farmers.
- Period picker: "This season (Nov–May)". Trends: split by Role.
- Database: reporter_role column on sessions, questions and photos (migration 20261129000000_role_organogram.sql).

## 1.6.0 (2026-11-30)
- Role-based access built on the organogram (IAM / PAM, RBAC): 11 roles in 7 tiers. Privileged: super admin, access admin. Leadership: C-suite / executive. Oversight: auditor. Programme: PROMAS programme manager and officer. Field: agrodealer (own shop), technician (own lead farmers), lead farmer (own district totals). External: stakeholder / donor (totals only, time-boxed). Community: farmer (kit only).
- Least privilege in the database (Row Level Security), scoped by agrodealer, technician and district; the screen only shows the tabs a role can use.
- Two-step sign-in (free TOTP apps) required for super admin, admin, C-suite, auditor and programme manager; privileged sessions sign out after 30 idle minutes.
- Separation of duties: nobody changes or reviews their own access; access admins manage people but see no programme data; admin and super admin grants need a second super admin when there is one (logged waiver otherwise); the last super admin cannot be removed from the app.
- Access tab: key figures (missing two-step, reviews due, inactive 90 days, ending soon), approvals, give / change / pause / remove access with a reason, access review (Keep / Remove), who-can-do-what matrix and role map, CSV evidence.
- Audit log tab: every access change, review, approval, back-office edit and delete, and sign-ins; append-only and hash-chained ("Check the chain" proves nothing was changed).
- Reports tab: the executive summary and the full build report as pages, readable only by C-suite, stakeholders and the super admin (RLS); each opening is logged. Live numbers: totals by district, crop, module and month with no names or phones; print or save as PDF with the site footer.
- Old roles carry over: owner → super admin, editor → programme manager, viewer → programme officer.
- Migrations 20261130000000_rbac_iam_pam.sql and 20261130010000_board_reports.sql; tests supabase/tests/rbac_test.sql (49 checks, Postgres 16).
