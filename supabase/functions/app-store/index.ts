// Created by Cory McCabe
import { handle } from "./handler.ts";

const secrets = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}");
const keys = [
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),
  ...Object.values(secrets),
]
  .filter((key): key is string =>
    typeof key === "string" && /^(sb_secret_|eyJ)/.test(key)
  );

Deno.serve((request) =>
  handle(request, { url: Deno.env.get("SUPABASE_URL") || "", keys })
);
