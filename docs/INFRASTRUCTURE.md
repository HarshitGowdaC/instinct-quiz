# THE INSTINCT // ROUND 1 — INFRASTRUCTURE & LIMITS

## Expected Event Load
- **Target**: 40–50 teams (designed & load-tested for **100 virtual teams** + projector + 15 staff devices = ~120 concurrent clients).
- **Polling cadence**:
  - Team `get_state` / `team_heartbeat`: every 4 s / 10 s with jitter, paused automatically if tab hidden > 60 s.
  - Projector `get_public_state`: every 2 s.
  - Admin dashboard: every 3 s.
- **Peak RPC rate**: ~35–50 req/sec steady state; ~100 req/sec burst when teams lock or advance.

## Supabase Plan Sizing
- **Free Tier**:
  - Pauses after 7 days of inactivity (**open the dashboard 24 hours before the event!**).
  - Lower concurrent Postgres connection pooler limits and Realtime quotas (~200 peak Realtime connections).
  - **Crucial**: Realtime is optional in this app; all screens work on polling alone if Realtime connections saturate.
- **Pro Tier (Recommended for 80–100+ teams)**:
  - No auto-pause, higher Supavisor connection limits, 500+ Realtime concurrent connections, daily backups.
- **Region**: `ap-south-1` (Mumbai) for lowest RTT from DBIT Mumbai.

## Data Retention & Post-Event Purge
- Minimum personal data collected: team name, optional member names, optional college/phone.
- After Round 2 handoff:
  1. Download **JSON: BACKUP**, **CSV: QUALIFIED**, **CSV: BOARD**, and **CSV: ANSWERS**.
  2. Store the backup securely with the AWS SBG Club organizers.
  3. Run **PURGE EVENT DATA** (`PURGE`) in `/admin` → **DANGER ZONE** to wipe answers, progress, snapshots, and logs while keeping questions/templates if desired.
