import crypto from 'node:crypto';

function timingSafeEqual(a, b) {
  const bufferA = Buffer.from(a);
  const bufferB = Buffer.from(b);
  if (bufferA.length !== bufferB.length) return false;
  return crypto.timingSafeEqual(bufferA, bufferB);
}

/**
 * Verify an HMAC-SHA256 webhook signature over the raw request body.
 * Supports RelayBeacon's own header (hex, optionally prefixed with
 * "sha256=") and Shopify's header (base64).
 */
export function verifySignature(rawBody, secret, headers) {
  if (!secret || !rawBody) return false;

  const digest = crypto.createHmac('sha256', secret).update(rawBody);

  const shopifySignature = headers['x-shopify-hmac-sha256'];
  if (shopifySignature) {
    return timingSafeEqual(digest.digest('base64'), shopifySignature);
  }

  const signature = headers['x-relaybeacon-signature'];
  if (!signature) return false;

  const provided = signature.startsWith('sha256=')
    ? signature.slice('sha256='.length)
    : signature;
  return timingSafeEqual(digest.digest('hex'), provided);
}

export function eventIdFor(rawBody, headers, body) {
  const fromHeader =
    headers['x-shopify-webhook-id'] ?? headers['x-event-id'];
  if (fromHeader) return String(fromHeader);
  if (body && (body.id !== undefined && body.id !== null)) {
    return String(body.id);
  }
  // Deterministic fallback: the same payload always maps to the same
  // idempotency key, so a sender retry is safe downstream.
  return crypto.createHash('sha256').update(rawBody).digest('hex');
}

const defaultSleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * Forward a verified webhook to the downstream ERP endpoint.
 * Retries only on network errors, timeouts and downstream 5xx —
 * a 4xx means the event itself is unacceptable and retrying the
 * identical payload cannot help.
 */
export async function forwardWebhook({
  config,
  rawBody,
  source,
  topic,
  eventId,
  fetchImpl = fetch,
  sleep = defaultSleep,
  onRetry = () => {},
}) {
  const maxAttempts = config.downstreamMaxAttempts;
  let lastStatus = null;
  let lastError = null;

  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    const startedAt = process.hrtime.bigint();
    try {
      const response = await fetchImpl(config.downstreamUrl, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'user-agent': `RelayBeacon/${config.version}`,
          'x-idempotency-key': eventId,
          'x-relaybeacon-source': source,
          'x-relaybeacon-topic': topic,
          'x-relaybeacon-event-id': eventId,
        },
        body: rawBody,
        signal: AbortSignal.timeout(config.downstreamTimeoutMs),
      });
      const durationMs = Number(process.hrtime.bigint() - startedAt) / 1e6;
      lastStatus = response.status;

      if (response.status >= 200 && response.status < 300) {
        return { ok: true, attempts: attempt, downstreamStatus: lastStatus, durationMs };
      }

      if (response.status < 500) {
        return {
          ok: false,
          reason: 'downstream_rejected',
          attempts: attempt,
          downstreamStatus: lastStatus,
          durationMs,
        };
      }
    } catch (error) {
      lastError = error;
      lastStatus = null;
    }

    if (attempt < maxAttempts) {
      onRetry(attempt);
      const backoff = config.retryBaseDelayMs * 2 ** (attempt - 1);
      const jitter = Math.floor(Math.random() * config.retryBaseDelayMs);
      await sleep(backoff + jitter);
    }
  }

  return {
    ok: false,
    reason: 'downstream_unavailable',
    attempts: maxAttempts,
    downstreamStatus: lastStatus,
    error: lastError,
  };
}
