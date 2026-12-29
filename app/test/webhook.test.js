import crypto from 'node:crypto';
import { describe, expect, it, vi } from 'vitest';
import request from 'supertest';
import pino from 'pino';
import { createApp } from '../src/app.js';

const SECRET = 'test-secret';

function baseConfig(overrides = {}) {
  return {
    port: 8080,
    logLevel: 'silent',
    environment: 'test',
    version: '1.0.0-test',
    webhookSecret: SECRET,
    webhookTopics: ['orders/create', 'products/update'],
    downstreamUrl: 'http://erp.internal/events',
    downstreamTimeoutMs: 1000,
    downstreamMaxAttempts: 3,
    retryBaseDelayMs: 1,
    ...overrides,
  };
}

function sign(body) {
  return crypto.createHmac('sha256', SECRET).update(body).digest('hex');
}

function sendWebhook(app, { topic = 'orders/create', body, signature } = {}) {
  const payload = body ?? JSON.stringify({ id: 1001, total_price: '49.99' });
  return request(app)
    .post('/webhooks/shopify')
    .set('content-type', 'application/json')
    .set('x-shopify-topic', topic)
    .set('x-shopify-webhook-id', 'evt-1001')
    .set('x-relaybeacon-signature', `sha256=${signature ?? sign(payload)}`)
    .send(payload);
}

const silent = pino({ level: 'silent' });
const noSleep = () => Promise.resolve();

describe('POST /webhooks/:source', () => {
  it('forwards a correctly signed webhook with an idempotency key', async () => {
    const fetchImpl = vi.fn(async () => ({ status: 200 }));
    const app = createApp(baseConfig(), silent, { fetchImpl, sleep: noSleep });

    const response = await sendWebhook(app);

    expect(response.status).toBe(202);
    expect(response.body.status).toBe('forwarded');
    expect(response.body.attempts).toBe(1);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    const [, options] = fetchImpl.mock.calls[0];
    expect(options.headers['x-idempotency-key']).toBe('evt-1001');
    expect(options.headers['x-relaybeacon-topic']).toBe('orders/create');
  });

  it('rejects an invalid signature without forwarding', async () => {
    const fetchImpl = vi.fn(async () => ({ status: 200 }));
    const app = createApp(baseConfig(), silent, { fetchImpl, sleep: noSleep });

    const response = await sendWebhook(app, { signature: 'deadbeef' });

    expect(response.status).toBe(401);
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it('rejects a topic that is not on the allowlist', async () => {
    const fetchImpl = vi.fn(async () => ({ status: 200 }));
    const app = createApp(baseConfig(), silent, { fetchImpl, sleep: noSleep });

    const response = await sendWebhook(app, { topic: 'customers/delete' });

    expect(response.status).toBe(400);
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it('retries on downstream 5xx and succeeds', async () => {
    const statuses = [503, 503, 200];
    const fetchImpl = vi.fn(async () => ({ status: statuses.shift() }));
    const app = createApp(baseConfig(), silent, { fetchImpl, sleep: noSleep });

    const response = await sendWebhook(app);

    expect(response.status).toBe(202);
    expect(response.body.attempts).toBe(3);
    expect(fetchImpl).toHaveBeenCalledTimes(3);
  });

  it('does not retry on downstream 4xx', async () => {
    const fetchImpl = vi.fn(async () => ({ status: 422 }));
    const app = createApp(baseConfig(), silent, { fetchImpl, sleep: noSleep });

    const response = await sendWebhook(app);

    expect(response.status).toBe(502);
    expect(response.body.error).toBe('downstream_rejected');
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it('gives up after the maximum attempts on network errors', async () => {
    const fetchImpl = vi.fn(async () => {
      throw new Error('connection refused');
    });
    const app = createApp(baseConfig(), silent, { fetchImpl, sleep: noSleep });

    const response = await sendWebhook(app);

    expect(response.status).toBe(502);
    expect(response.body.error).toBe('downstream_unavailable');
    expect(response.body.attempts).toBe(3);
    expect(fetchImpl).toHaveBeenCalledTimes(3);
  });

  it('accepts without forwarding when no downstream is configured', async () => {
    const app = createApp(baseConfig({ downstreamUrl: '' }), silent, {
      sleep: noSleep,
    });

    const response = await sendWebhook(app);

    expect(response.status).toBe(202);
    expect(response.body.status).toBe('accepted');
  });

  it('exposes webhook metrics after a forward', async () => {
    const fetchImpl = vi.fn(async () => ({ status: 200 }));
    const app = createApp(baseConfig(), silent, { fetchImpl, sleep: noSleep });

    await sendWebhook(app);
    const response = await request(app).get('/metrics');

    expect(response.text).toContain(
      'webhook_received_total{source="shopify",topic="orders/create",result="forwarded"} 1',
    );
    expect(response.text).toContain('webhook_forward_duration_seconds_bucket');
  });
});
