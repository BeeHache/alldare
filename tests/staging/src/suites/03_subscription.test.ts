import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';
import { ApiClient } from '../client/apiClient';
import { generateRunId } from '../fixtures/testData';

describe('Suite 03: Subscription & Billing Lifecycle', () => {
  const config = loadConfig();
  let clientA: ApiClient;
  let anonymousClient: ApiClient;

  const runId = generateRunId();
  const mockCustomerId = `cus_staging_${runId}`;
  const mockSubscriptionId = `sub_staging_${runId}`;
  let userAId: string | undefined;

  beforeAll(async () => {
    const auth = await resolveAuthClients(config);
    clientA = auth.clientA;
    anonymousClient = new ApiClient(config.baseUrl);

    // Extract User A's ID from existing subscription endpoint
    const subRes = await clientA.get('/api/v1/billing/subscription/me');
    if (subRes.status === 200 && subRes.data?.userId) {
      userAId = subRes.data.userId;
    }
  });

  afterAll(async () => {
    // Soft teardown: Emit cancellation webhook to reset User A's subscription state to FREE
    if (userAId) {
      try {
        const cancelPayload = {
          id: `evt_staging_cancel_${runId}`,
          type: 'customer.subscription.deleted',
          data: {
            object: {
              id: mockSubscriptionId,
              customer: mockCustomerId,
              metadata: {
                user_id: userAId,
                userId: userAId,
                tier: 'FREE',
              },
              status: 'canceled',
            },
          },
        };
        const resetRes = await anonymousClient.post('/api/v1/billing/webhook', cancelPayload);
        if (resetRes.status !== 200) {
          console.warn(`[WARN] Teardown: Reset webhook returned HTTP ${resetRes.status}`);
        }
      } catch (err: any) {
        console.warn(`[WARN] Teardown: Exception in subscription reset webhook: ${err?.message}`);
      }
    }
  });

  it('Creator A creates a Stripe Checkout session for CREATOR_PRO tier', async () => {
    const res = await clientA.post('/api/v1/billing/checkout', {
      tier: 'CREATOR_PRO',
      successUrl: `${config.baseUrl}/publisher?session_id={CHECKOUT_SESSION_ID}`,
      cancelUrl: `${config.baseUrl}/publisher`,
    });

    expect(res.status).toBe(200);
    expect(res.data.checkoutUrl).toBeTruthy();
  });

  it('Creator A creates a Stripe Customer Portal session', async () => {
    const res = await clientA.post('/api/v1/billing/portal', {
      returnUrl: `${config.baseUrl}/publisher`,
    });

    expect(res.status).toBe(200);
    expect(res.data.portalUrl).toBeTruthy();
  });

  it('Simulated Stripe checkout.session.completed webhook promotes entitlement tier', async () => {
    // Ensure we have a valid target User ID
    const initialSub = await clientA.get('/api/v1/billing/subscription/me');
    expect(initialSub.status).toBe(200);
    const targetUserId = userAId || initialSub.data.userId;
    expect(targetUserId).toBeTruthy();

    const checkoutWebhookPayload = {
      id: `evt_staging_checkout_${runId}`,
      type: 'checkout.session.completed',
      data: {
        object: {
          id: `cs_staging_${runId}`,
          customer: mockCustomerId,
          subscription: mockSubscriptionId,
          metadata: {
            user_id: targetUserId,
            userId: targetUserId,
            tier: 'CREATOR_PRO',
          },
          status: 'complete',
        },
      },
    };

    const webhookRes = await anonymousClient.post('/api/v1/billing/webhook', checkoutWebhookPayload);
    expect(webhookRes.status).toBe(200);

    // Verify entitlement updated on Creator A's subscription profile
    let updatedTier = '';
    for (let i = 0; i < 10; i++) {
      const subCheck = await clientA.get('/api/v1/billing/subscription/me');
      if (subCheck.status === 200 && subCheck.data?.tier === 'CREATOR_PRO') {
        updatedTier = subCheck.data.tier;
        break;
      }
      await new Promise((r) => setTimeout(r, 500));
    }

    expect(updatedTier).toBe('CREATOR_PRO');
  });
});
