import type { AuthConfig } from "convex/server";

declare const process: { env: Record<string, string | undefined> };

const issuer =
  process.env.ICARUS_AUTH_ISSUER?.trim() ||
  "https://gjdirtrtgnawqoruavqn.supabase.co/auth/v1";
const jwks =
  process.env.ICARUS_AUTH_JWKS_URL?.trim() ||
  "https://gjdirtrtgnawqoruavqn.supabase.co/auth/v1/.well-known/jwks.json";

export default {
  providers: [
    {
      type: "customJwt",
      applicationID: "authenticated",
      issuer,
      jwks,
      algorithm: "ES256",
    },
  ],
} satisfies AuthConfig;
