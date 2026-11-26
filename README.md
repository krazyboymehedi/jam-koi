# Jam Koi — Dhaka te ekhon jam koi?

Live: https://jamkoi.netlify.app/
GitHub: https://github.com/krazyboymehedi/jam-koi

People-powered, anonymous traffic alert for Dhaka. No login, no name, no phone, no photo, no GPS tracking.

## What it does
- 54 areas in Dhaka, 6 categories: Jam, Accident, Road Closed, Waterlogging, Construction, Protest
- Report in 10 seconds, see in 10 seconds
- Top 5 worst areas, Search (Bangla + English), My Route (favourites, max 5, local only), Nearby (location calculated only on your phone), Rain Mode, Corridor map, Daily Snapshot PNG, Voice search, New area proposal
- Community verification: Unverified / Verified / Highly Verified. Dispute "road is clear now" pushes bad reports down.
- Safety: No police reporting. No comments, no photos, no links, no personal data. Reports are unverified crowd reports, not official info. Don't report while driving. Emergency: call 999.

## Tech
- Single `index.html` + PWA (`manifest.webmanifest`, `sw.js`, `icon.svg`, `_redirects`)
- Supabase (Postgres + RPC only, RLS locked, no direct table access)
- Frontend calls only 4 RPCs: `submit_report`, `confirm_report`, `dispute_report`, `recent_reports`

## Setup
1. Supabase > SQL Editor > New query > paste `supabase-setup.sql` > Run
2. In `index.html`, set `SUPABASE_URL` and `SUPABASE_KEY` (publishable key only, never secret key)
3. Deploy the files to Netlify (drag zip to Netlify Drop) or any static host

## Admin
- Hide one report: Table Editor > reports > hidden = true
- Stop all reporting: Table Editor > jk_config > reporting_enabled = false
- Announcements: Table Editor > jk_announcements

## Contact for correction / takedown
mhsiddique672@gmail.com

## Arohon — Build for Bangladesh
Submitted to Arohon Build for Bangladesh challenge.
