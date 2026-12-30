import express from 'express';
import pino from 'pino';
import { createMetrics } from './metrics.js';
import { defaultConfig } from './config.js';
import { verifySignature, eventIdFor, forwardWebhook } from './webhook.js';

const ALLOWED_SOURCES = new Set(['shopify', 'magento', 'generic']);

export function createApp(
  configInput,
  logger,
  deps = {},
) {
  const config = { ...defaultConfig, ...configInput };
  const log = logger ?? pino({ level: config.logLevel });
  const app = express();
  const metrics = createMetrics();

  app.disable('x-powered-by');

  // Keep the raw body: HMAC verification must run over the exact
  // bytes the sender signed, not a re-serialised JSON object.
  app.use(
    express.json({
      limit: '256kb',
      verify: (req, res, buf) => {
        req.rawBody = buf;
      },
    }),
  );

  // Record metrics and one structured JSON log line per request.
  // /metrics is excluded so Prometheus scrapes do not pollute the
  // application request rate.
  app.use((req, res, next) => {
    const startedAt = process.hrtime.bigint();

    res.on('finish', () => {
      if (req.path === '/metrics') return;

      const durationMs = Number(process.hrtime.bigint() - startedAt) / 1e6;
      // Use the route template (e.g. /health), never the raw URL,
      // to keep label cardinality low.
      const route = req.route?.path ?? 'not_found';
      const labels = {
        method: req.method,
        route,
        status_code: String(res.statusCode),
      };

      metrics.httpRequestsTotal.inc(labels);
      metrics.httpRequestDurationSeconds.observe(labels, durationMs / 1000);
      if (res.statusCode >= 500) {
        metrics.httpErrorsTotal.inc(labels);
      }

      const entry = {
        event: 'http_request',
        method: req.method,
        path: req.path,
        route,
        status_code: res.statusCode,
        duration_ms: Math.round(durationMs * 100) / 100,
        environment: config.environment,
        version: config.version,
      };

      if (res.statusCode >= 500) log.error(entry, 'request failed');
      else if (res.statusCode >= 400) log.warn(entry, 'request completed');
      else log.info(entry, 'request completed');
    });

    next();
  });

  app.get('/', (req, res) => {
    res.json({
      message: 'Hello from DevOps Task!',
      status: 'running',
      version: config.version,
    });
  });

  app.get('/health', (req, res) => {
    res.json({
      status: 'ok',
      service: 'RelayBeacon',
      version: config.version,
      environment: config.environment,
      uptime_seconds: Math.round(process.uptime()),
    });
  });

  app.get('/metrics', async (req, res, next) => {
    try {
      res.set('Content-Type', metrics.registry.contentType);
      res.send(await metrics.registry.metrics());
    } catch (error) {
      next(error);
    }
  });

  app.post('/webhooks/:source', async (req, res, next) => {
    const source = req.params.source;
    const topic =
      req.get('x-shopify-topic') ??
      req.get('x-webhook-topic') ??
      req.body?.topic ??
      'unknown';
    const record = (result) =>
      metrics.webhookReceivedTotal.inc({
        source: ALLOWED_SOURCES.has(source) ? source : 'unknown',
        topic: config.webhookTopics.includes(topic) ? topic : 'unknown',
        result,
      });

    try {
      if (!ALLOWED_SOURCES.has(source)) {
        record('rejected_source');
        return res.status(400).json({ error: 'unsupported_source', source });
      }

      if (!config.webhookSecret) {
        record('not_configured');
        return res.status(503).json({ error: 'webhook_not_configured' });
      }

      if (!verifySignature(req.rawBody, config.webhookSecret, req.headers)) {
        record('rejected_signature');
        log.warn(
          { event: 'webhook_rejected', source, topic, reason: 'invalid_signature' },
          'webhook rejected',
        );
        return res.status(401).json({ error: 'invalid_signature' });
      }

      if (!config.webhookTopics.includes(topic)) {
        record('rejected_topic');
        return res.status(400).json({ error: 'unsupported_topic', topic });
      }

      const eventId = eventIdFor(req.rawBody, req.headers, req.body);

      // Accept-only mode: no downstream configured (local demo).
      if (!config.downstreamUrl) {
        record('accepted');
        log.info(
          { event: 'webhook_accepted', source, topic, event_id: eventId },
          'webhook accepted (no downstream configured)',
        );
        return res.status(202).json({
          status: 'accepted',
          event_id: eventId,
          source,
          topic,
        });
      }

      const result = await forwardWebhook({
        config,
        rawBody: req.rawBody,
        source,
        topic,
        eventId,
        fetchImpl: deps.fetchImpl,
        sleep: deps.sleep,
        onRetry: () =>
          metrics.webhookRetriesTotal.inc({ source, topic }),
      });

      if (result.durationMs !== undefined) {
        metrics.webhookForwardDurationSeconds.observe(
          { source, topic },
          result.durationMs / 1000,
        );
      }

      if (result.ok) {
        record('forwarded');
        log.info(
          {
            event: 'webhook_forwarded',
            source,
            topic,
            event_id: eventId,
            attempts: result.attempts,
            downstream_status: result.downstreamStatus,
          },
          'webhook forwarded',
        );
        return res.status(202).json({
          status: 'forwarded',
          event_id: eventId,
          source,
          topic,
          attempts: result.attempts,
          downstream_status: result.downstreamStatus,
        });
      }

      record('failed');
      log.error(
        {
          event: 'webhook_failed',
          source,
          topic,
          event_id: eventId,
          attempts: result.attempts,
          downstream_status: result.downstreamStatus,
          reason: result.reason,
        },
        'webhook forward failed',
      );
      return res.status(502).json({
        error: result.reason,
        event_id: eventId,
        attempts: result.attempts,
        downstream_status: result.downstreamStatus,
      });
    } catch (error) {
      return next(error);
    }
  });

  app.use((req, res) => {
    res.status(404).json({ error: 'not_found', path: req.path });
  });

  // eslint-disable-next-line no-unused-vars
  app.use((error, req, res, next) => {
    if (error.type === 'entity.too.large') {
      return res.status(413).json({ error: 'payload_too_large' });
    }
    if (error instanceof SyntaxError && error.status === 400) {
      return res.status(400).json({ error: 'invalid_json' });
    }
    log.error({ err: error, path: req.path }, 'unhandled error');
    return res.status(500).json({ error: 'internal_server_error' });
  });

  return app;
}
