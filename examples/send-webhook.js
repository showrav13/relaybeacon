// Send a signed sample Shopify-style webhook to RelayBeacon.
// Usage: node examples/send-webhook.js [topic]
import crypto from 'node:crypto';

const topic = process.argv[2] ?? 'orders/create';
const secret = process.env.WEBHOOK_SECRET ?? 'dev-secret-change-me';
const url =
  process.env.RELAYBEACON_URL ?? 'http://localhost:8080/webhooks/shopify';

const payload = JSON.stringify({
  id: 1001,
  order_number: 1001,
  total_price: '49.99',
  currency: 'EUR',
  line_items: [{ sku: 'DEMO-001', quantity: 1, price: '49.99' }],
});

const signature = crypto
  .createHmac('sha256', secret)
  .update(payload)
  .digest('hex');

const response = await fetch(url, {
  method: 'POST',
  headers: {
    'content-type': 'application/json',
    'x-shopify-topic': topic,
    'x-shopify-webhook-id': `evt-${Date.now()}`,
    'x-relaybeacon-signature': `sha256=${signature}`,
  },
  body: payload,
});

console.log(response.status, await response.text());
