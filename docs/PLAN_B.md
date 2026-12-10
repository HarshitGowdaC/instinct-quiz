# THE INSTINCT // ROUND 1 — PLAN B (FAILURE CONTINGENCY)

## 1. Venue Wi-Fi Drops or Saturates
- Keep **2 dedicated 5G mobile hotspots** at the host desk and stage (one for the host laptop + projector, one for emergency volunteer/team reconnections).
- Teams on cellular data can continue seamlessly; state is stored on Supabase and resumes automatically on reconnect.
- If a widespread Wi-Fi blip occurs, press **PAUSE FLOW** in `/admin` immediately, announce on the mic, wait for connectivity to stabilize, then press **RESUME FLOW** (all timers extend automatically by the pause duration).

## 2. Supabase Outage or Heavy Latency
- Press **PAUSE FLOW** and announce a 2-minute technical hold.
- Click **JSON: BACKUP** or **CSV: BOARD** in `/admin` to save the latest standings locally.
- If Supabase remains unreachable for >10 minutes:
  1. Switch to the offline paper/PDF copy of the 15 crisis scenarios read aloud by the host (60 seconds per question).
  2. Collect team answer sheets or Google Form responses.
  3. Once Supabase recovers, use `/admin` → **INTEGRITY // ADJUST PTS** (manual score adjustment) or import final scores to compute Round 2 advancement.

## 3. Vercel Hosting Outage
- Run the production bundle locally from the host laptop (`npx vite preview --port 4173 --host`) and connect the projector directly, or share a local tunnel if needed.
- Meanwhile, pause the round so no team loses time.

## 4. Single Team Phone Dies
- Do **not** reset the team's code unless stolen.
- Volunteer opens `/admin` → **TEAMS**, finds the team, and clicks **RELEASE SESSION** (or the team uses **Take Over** on a teammate's phone).
- The team logs in with the same 6-character code and resumes at their exact server-side question and remaining time.
