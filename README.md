# Staff Hub

Sales incentive and leave hub for the showrooms.

- **Live site:** https://minion-labs.github.io/Staff-Hub/
- **Data and sign-in:** Supabase. Every table is protected by access rules (Row Level Security), so the page only ever receives what the signed-in person's role allows.

## Files

| File | What it is |
| --- | --- |
| `index.html` | The app |
| `cloud.js` | Connects the app to Supabase. Holds the publishable key only, which is designed to be public. |
| `vendor/supabase.js` | Supabase's browser library (v2.120.0), kept here so the site doesn't depend on another server |
| `supabase/setup.sql` | One-time database setup: tables, access rules, sign-in functions, first Administrator |
| `tools/build-online.py` | Turns the claude.ai version of Staff Hub into `index.html` |

## Never put these in this repository

The Supabase secret key, database password, staff backups, sales spreadsheets or screenshots of figures. This repository is public.
