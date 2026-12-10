# THE INSTINCT // ROUND 1 — PRE-EVENT CHECKLIST

Complete every item at least **24 hours before** the event:

- [ ] **Wake Supabase Project:** Open the Supabase dashboard 24 hours before the event (free projects pause after inactivity). Confirm region (`ap-south-1` Mumbai recommended) and connection limits.
- [ ] **Consolidated Migration Applied:** Run `supabase/consolidated/run_all.sql` in the Supabase SQL Editor and confirm `/admin` → **HEALTH CHECK** shows Schema Version `13` (green, no out-of-date banner).
- [ ] **Staff & Admin Logins Created:** Create the host `admin` and ~15 `volunteer` accounts in Supabase Auth + `public.staff_users`. Test `/admin/staff`.
- [ ] **Import Teams:** Upload the final teams CSV in `/admin` → **TEAMS** (preview rows before confirming).
- [ ] **Print Team Codes:** Print and cut A4 QR cards (8 per page) from `/admin` → **PRINT CODES** (keep a spare master list at the host desk).
- [ ] **Practice Question Check:** Trigger **START PRACTICE Q0** in `/admin`, confirm teams see the unscored flash-flood practice question, then **STOP PRACTICE Q0**.
- [ ] **Rehearsal Run:** Open `/admin` → **REHEARSAL**, run the accelerated self-paced rehearsal with fake teams, verify scoring + reveal, then click **DELETE TEST DATA** and **RESET EVENT** (`RESET`).
- [ ] **Pre-Event Health Check:** Confirm every check on `/admin` → **HEALTH CHECK** is green (`PASS`) and Client Errors list is empty.
- [ ] **Live Verification Script:** Run `node scripts/verify-live.mjs` with test codes in `scripts/codes.txt` and confirm all security, session, load, and scoring checks pass.
- [ ] **Baseline Backup:** Download **JSON: BACKUP** before starting to confirm downloads work on the host laptop.
- [ ] **Venue Wi-Fi Phone Test:** Test login (via QR fragment), practice question, lock, and reveal on **3 real phones** connected to the actual venue Wi-Fi, with 2 mobile hotspots ready as Plan B.
