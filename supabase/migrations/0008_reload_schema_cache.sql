-- THE INSTINCT // ROUND 1 - Migration 0008: Reload PostgREST Schema Cache
-- Run this after 0007_self_paced_and_speed_scoring.sql if PostgREST reports
-- "Could not find the function ... in the schema cache".

notify pgrst, 'reload schema';
