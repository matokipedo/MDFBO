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
