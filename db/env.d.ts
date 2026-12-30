declare namespace Cloudflare {
  interface Env {
    DB: D1Database;
    FT_MEMBERSHIP_ENABLED?: string;
    FT_TESTFLIGHT_MEMBERSHIPS?: string;
    FT_APP_STORE_ENVIRONMENT?: string;
    FT_SUPABASE_URL?: string;
    FT_SUPABASE_SECRET_KEY?: string;
  }
}
