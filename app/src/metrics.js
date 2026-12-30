import client from 'prom-client';

export function createMetrics() {
  const registry = new client.Registry();

  client.collectDefaultMetrics({ register: registry });

  const httpRequestsTotal = new client.Counter({
    name: 'http_requests_total',
    help: 'Total number of HTTP requests',
    labelNames: ['method', 'route', 'status_code'],
    registers: [registry],
  });

  const httpErrorsTotal = new client.Counter({
    name: 'http_errors_total',
    help: 'Total number of HTTP 5xx responses',
    labelNames: ['method', 'route', 'status_code'],
    registers: [registry],
  });

  const httpRequestDurationSeconds = new client.Histogram({
    name: 'http_request_duration_seconds',
    help: 'HTTP request duration in seconds',
    labelNames: ['method', 'route', 'status_code'],
    buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
    registers: [registry],
  });

  // Webhook business metrics. Label values are bounded by the source
  // and topic allowlists, so cardinality stays low.
  const webhookReceivedTotal = new client.Counter({
    name: 'webhook_received_total',
    help: 'Total webhooks received by source, topic and result',
    labelNames: ['source', 'topic', 'result'],
    registers: [registry],
  });

  const webhookRetriesTotal = new client.Counter({
    name: 'webhook_retries_total',
    help: 'Total downstream forward retries by source and topic',
    labelNames: ['source', 'topic'],
    registers: [registry],
  });

  const webhookForwardDurationSeconds = new client.Histogram({
    name: 'webhook_forward_duration_seconds',
    help: 'Downstream forward duration in seconds',
    labelNames: ['source', 'topic'],
    buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
    registers: [registry],
  });

  // Create the series up front so /metrics shows the error counter
  // even before the first 5xx response happens.
  httpErrorsTotal.inc({ method: 'GET', route: '/', status_code: '500' }, 0);

  return {
    registry,
    httpRequestsTotal,
    httpErrorsTotal,
    httpRequestDurationSeconds,
    webhookReceivedTotal,
    webhookRetriesTotal,
    webhookForwardDurationSeconds,
  };
}
