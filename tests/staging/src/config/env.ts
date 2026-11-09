export interface StagingEnvironmentConfig {
  baseUrl: string;
  adminUrl?: string;
  authTokenA?: string;
  authTokenB?: string;
  userAEmail?: string;
  userAPassword?: string;
  userBEmail?: string;
  userBPassword?: string;
  stripeWebhookSecret?: string;
}

export function loadConfig(): StagingEnvironmentConfig {
  const rawBaseUrl = process.env.STAGING_API_URL || 'https://api-staging.alldare.online';
  // Strip trailing slashes
  const baseUrl = rawBaseUrl.replace(/\/+$/, '');
  const rawAdminUrl = process.env.STAGING_ADMIN_URL;
  const adminUrl = rawAdminUrl ? rawAdminUrl.replace(/\/+$/, '') : undefined;

  return {
    baseUrl,
    adminUrl,
    authTokenA: process.env.STAGING_AUTH_TOKEN_A,
    authTokenB: process.env.STAGING_AUTH_TOKEN_B,
    userAEmail: process.env.STAGING_USER_A_EMAIL,
    userAPassword: process.env.STAGING_USER_A_PASSWORD,
    userBEmail: process.env.STAGING_USER_B_EMAIL,
    userBPassword: process.env.STAGING_USER_B_PASSWORD,
    stripeWebhookSecret: process.env.STRIPE_WEBHOOK_SECRET,
  };
}
