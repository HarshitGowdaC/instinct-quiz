# THE INSTINCT // ROUND 1 — DEPLOYMENT GUIDE (VERCEL + SUPABASE)

## 1. Database Migration (Supabase)
1. Open your Supabase project dashboard (**the day before the event** so a free-tier project is awake and unpaused).
2. Open **SQL Editor** → **New Query**.
3. Copy and run the entire contents of `supabase/consolidated/run_all.sql`.
4. Confirm it completes with no errors and updates `schema_version` to version `10`.
5. Create staff accounts:
   - In **Authentication → Users**, create the host admin user (email + strong password) and any volunteer accounts.
   - Insert them into `public.staff_users`:
     ```sql
     insert into public.staff_users (user_id, email, role, active)
     values
       ('<HOST_AUTH_UID>', 'host@example.com', 'admin', true),
       ('<VOLUNTEER_AUTH_UID>', 'vol1@example.com', 'volunteer', true)
     on conflict (user_id) do update set role = excluded.role, active = true;
     ```

## 2. Supabase Auth URLs
In **Supabase → Authentication → URL Configuration**:
- **Site URL**: `https://<your-vercel-domain>`
- **Redirect URLs**: `https://<your-vercel-domain>/admin`, `https://<your-vercel-domain>/**`

## 3. Vercel Deployment
1. Push the repository to a **private** GitHub repository (confirm `.env` and `scripts/codes.txt` are NOT tracked).
2. In Vercel, click **Add New → Project** and import the repository.
3. Set Framework Preset: **Vite**, Build Command: `npm run build`, Output Directory: `dist`.
4. Add Environment Variables:
   - `VITE_SUPABASE_URL` = your Supabase Project URL (`https://<ref>.supabase.co`)
   - `VITE_SUPABASE_ANON_KEY` = your Supabase `anon` public key (**never** the `service_role` key)
5. Region advice for **DBIT / Mumbai (India)**: select **Mumbai (`bom1`)** for Vercel Functions/Edge if prompted, and ensure your Supabase project is in **Mumbai (`ap-south-1`)** for minimum venue latency.
6. Click **Deploy**.

## 4. Post-Deploy Smoke Test
Run locally against the live URL:
```bash
node scripts/smoke.mjs https://<your-vercel-domain>
```
Confirm every row reports `PASS`.

## 5. Rollback
If a deployment has a regression, open **Vercel → Deployments**, select the previous healthy deployment, and click **Promote to Production** (instant rollback, zero rebuild).
