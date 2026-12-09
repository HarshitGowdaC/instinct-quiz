# THE INSTINCT // ROUND 1 — PRE-EVENT CHECKLIST

Complete every item at least **24 hours before** the event:

- [ ] **Supabase Plan & Limits:** Confirm your Supabase project is on a plan supporting **at least 200 concurrent Realtime connections** (Pro plan or higher recommended for 80 teams + projector + admin).
- [ ] **Migrations Applied:** Confirm `0001_schema_and_functions.sql`, `0002_seed_questions.sql`, and `0003_public_option_counts.sql` have all been run in the Supabase SQL Editor.
- [ ] **Admin Account Security:** Confirm the host admin account in Supabase Auth has a strong unique password and its UUID is in `public.admin_users`.
- [ ] **Import Teams:** Upload the final teams CSV in `/admin` → **TEAMS**.
- [ ] **Print Team Codes:** Print and cut A4 cards from `/admin` → **PRINT CODES** (keep a spare master list at the host desk).
- [ ] **Rehearsal Run:** Open `/admin` → **REHEARSAL**, spawn 20+ test teams, run through questions + simulate answers + finish + reveal, then click **DELETE TEST DATA** and **RESET EVENT** (`RESET`).
- [ ] **Pre-Event Health Check:** Confirm all 5 checks on `/admin` → **HEALTH CHECK** are green (`PASS`).
- [ ] **Live Verification Script:** Run `node scripts/verify-live.mjs` with test codes in `scripts/codes.txt` and confirm all security, session, load, and scoring checks pass.
- [ ] **Export Baseline Backup:** Export **CSV: BOARD** before starting to confirm downloads work on the host laptop.
- [ ] **Venue Wi-Fi Test:** Test login, question open, lock, and reveal on **3 real phones** connected to the actual venue Wi-Fi.
