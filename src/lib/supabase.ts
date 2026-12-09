import { createClient, type SupabaseClient } from '@supabase/supabase-js';

const supabaseUrl = (import.meta.env.VITE_SUPABASE_URL ?? '').trim();
const supabaseAnonKey = (import.meta.env.VITE_SUPABASE_ANON_KEY ?? '').trim();

export const isMockMode =
  import.meta.env.DEV &&
  (import.meta.env.VITE_USE_MOCK === 'true' ||
    (typeof window !== 'undefined' &&
      new URLSearchParams(window.location.search).get('mock') === '1'));

export const isSupabaseConfigured = Boolean(supabaseUrl && supabaseAnonKey) || isMockMode;

export const supabase: SupabaseClient | null =
  supabaseUrl && supabaseAnonKey
    ? createClient(supabaseUrl, supabaseAnonKey, {
        auth: {
          persistSession: true,
          autoRefreshToken: true,
        },
        realtime: {
          params: {
            eventsPerSecond: 10,
          },
        },
      })
    : null;
