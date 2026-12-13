# THE INSTINCT // ROUND 1 — EVENT DAY RUNBOOK (HOST)

## Timeline

| Time | Action |
| :--- | :--- |
| **T - 60 min** | Open `/admin` on host laptop, sign in, open **HEALTH CHECK** tab, confirm all checks show `PASS` (including Database Schema v15). |
| **T - 45 min** | Open `/screen` on the hall projector laptop in full-screen (`F11`). Confirm the join URL and `UNITS ONLINE: 0` are visible. |
| **T - 30 min** | Brief volunteers with `docs/VOLUNTEER_GUIDE.md`. Hand out printed A4 team code cards. |
| **T - 15 min** | Instruct teams to connect to venue Wi-Fi, open the join URL, and enter their 6-character code. Watch `UNITS ONLINE` climb on `/admin` and `/screen`. |
| **T - 05 min** | Announce rules: 15 scenarios, 60s each, tap option then **LOCK ANSWER** (not auto-submitted unless enabled), 500–1000 pts per correct answer (faster locks earn more), 0 for wrong/unanswered, bottom 10 eliminated. |
| **T - 00 min** | Click **START ROUND** on `/admin` → **CONTROL**. In **Self-Paced** mode (default), teams tap **BEGIN MISSION** and progress through 15 randomized scenarios within the 20-minute round window. |

---

## Self-Paced Round Flow (Default)

1. Confirm **FLOW MODE = `self_paced`** and **SCORING MODE = `speed` (500–1000 pts)** before starting.
2. Click **START ROUND** once.
3. Watch `/screen` (**MISSION BOARD**) and `/admin` (`UNITS FINISHED` progress bar).
4. Use **PAUSE FLOW** / **RESUME FLOW** if a venue-wide pause is needed (all teams' timers extend by the pause duration).
5. Use **+15 s (ALL)** / **+30 s (ALL)** for global extensions, or **TEAMS → +30s** for a single team's technical issue (requires a logged reason).
6. When all active teams finish (or the 20-minute window ends, or you click **END ROUND NOW**), click **OPEN RESULTS TO TEAMS** and **REVEAL ELIMINATIONS**.

### If the Auto-Flow Stalls or Needs Intervention
1. Click **PAUSE FLOW** (big amber button) to freeze the countdown on all phones and the projector.
2. Click **SKIP TO NEXT** (confirm dialog) to advance past a stuck phase.
3. To switch to **manual mode** mid-event, uncheck **AUTO-ADVANCE FLOW** in **AUTO-FLOW & OPTIONS** — the **MANUAL NEXT: OPEN Qn** button will appear.

### Finishing & Eliminations
1. After Q15 closes, click **CSV: BOARD** and **CSV: ANSWERS** on `/admin` as an immediate local backup.
2. Click **FINISH QUIZ (LOCK FINAL RANKS)** → type `END` → **CONFIRM**.
3. If a **BOUNDARY TIE DETECTED** red banner appears, follow the tie-break rule (manual override button) and confirm.
4. Click **REVEAL ELIMINATIONS** → **CONFIRM** to trigger the bottom-up reveal on `/screen` and the `SAFE` / `ELIMINATED` screens on team phones.

---

## Failure Playbook

| Incident | Immediate Action |
| :--- | :--- |
| **Team's phone dies / battery out** | Tell them to open the URL on a teammate's phone and enter the same 6-char code. If inactive >45s, it logs in immediately; if <45s, tap **YES, TAKE OVER**. |
| **Team shows OFFLINE on `/admin`** | They are still in the quiz; their score is safe. Tell them to check Wi-Fi or refresh the page. If stuck on "already playing", click **RELEASE SESSION** next to their name in **TEAMS**. |
| **College Wi-Fi is slow / blip** | Click **+15 s** or **+30 s** on `/admin` while the question is open. Teams' clients automatically retry locks with exponential backoff up to `grace_ms` (1.5s). |
| **Site loads slowly for new joiners** | Have teams turn off mobile data if it's fighting captive portal Wi-Fi, or vice versa. Never ask everyone to refresh at once during an open question. |
| **Team claims their answer didn't lock** | Check `/admin` → **TEAMS** (`ANSWERED` column) or export **CSV: ANSWERS** / **CSV: LOG** to verify server-side truth. Server `answers` table is final. |
| **Two teams tie at elimination boundary** | A red **BOUNDARY TIE DETECTED** panel appears on `/admin` after Q15. Pick the advancing team using the override buttons (logged to `event_log`). |
| **Admin accidentally ends a question early** | Cannot reopen a closed question without resetting. Log the incident, keep playing, and award manual adjustment post-round if needed using exported CSVs. |
| **Whole site / Supabase goes down** | Switch immediately to the offline backup quiz form/slides, and use your most recent **CSV: BOARD** and **CSV: ANSWERS** backup exports for scores up to that point. |
