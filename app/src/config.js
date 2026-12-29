const DEFAULT_TOPICS = [
  'orders/create',
  'orders/updated',
  'products/create',
  'products/update',
  'inventory/update',
];

function parsePositiveInt(value, fallback, name) {
  if (value === undefined || value === '') return fallback;
  const parsed = Number.parseInt(value, 10);
  if (!Number.isInteger(parsed) || parsed < 1) {
    throw new Error(`Invalid ${name}: ${value}`);
  }
  return parsed;
}

export function loadConfig(env = process.env) {
  const port = parsePositiveInt(env.PORT, 8080, 'PORT');
  if (port > 65535) {
    throw new Error(`Invalid PORT: ${env.PORT}`);
  }

  const topics = env.WEBHOOK_TOPICS
    ? env.WEBHOOK_TOPICS.split(',').map((topic) => topic.trim()).filter(Boolean)
    : DEFAULT_TOPICS;

  return {
    port,
    logLevel: env.LOG_LEVEL ?? 'info',
    environment: env.APP_ENV ?? 'development',
    version: env.APP_VERSION ?? '1.0.0',
    webhookSecret: env.WEBHOOK_SECRET ?? '',
    webhookTopics: topics,
    downstreamUrl: env.DOWNSTREAM_URL ?? '',
    downstreamTimeoutMs: parsePositiveInt(
      env.DOWNSTREAM_TIMEOUT_MS,
      3000,
      'DOWNSTREAM_TIMEOUT_MS',
    ),
    downstreamMaxAttempts: parsePositiveInt(
      env.DOWNSTREAM_MAX_ATTEMPTS,
      3,
      'DOWNSTREAM_MAX_ATTEMPTS',
    ),
    retryBaseDelayMs: parsePositiveInt(
      env.RETRY_BASE_DELAY_MS,
      200,
      'RETRY_BASE_DELAY_MS',
    ),
  };
}

export const defaultConfig = {
  port: 8080,
  logLevel: 'info',
  environment: 'development',
  version: '1.0.0',
  webhookSecret: '',
  webhookTopics: DEFAULT_TOPICS,
  downstreamUrl: '',
  downstreamTimeoutMs: 3000,
  downstreamMaxAttempts: 3,
  retryBaseDelayMs: 200,
};
