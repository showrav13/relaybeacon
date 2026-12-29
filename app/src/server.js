import pino from 'pino';
import { loadConfig } from './config.js';
import { createApp } from './app.js';

const config = loadConfig();
const logger = pino({ level: config.logLevel });
const app = createApp(config, logger);

const server = app.listen(config.port, () => {
  logger.info(
    {
      event: 'server_started',
      port: config.port,
      environment: config.environment,
      version: config.version,
    },
    'server started',
  );
});

let shuttingDown = false;

function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;

  logger.info({ event: 'shutdown_started', signal }, 'shutting down');

  // Stop accepting new connections, let in-flight requests finish,
  // then exit. Force-exit after 10s so Kubernetes/Docker do not have
  // to SIGKILL us.
  const forceExit = setTimeout(() => {
    logger.error({ event: 'shutdown_timeout' }, 'forcing exit');
    process.exit(1);
  }, 10_000);
  forceExit.unref();

  server.close(() => {
    clearTimeout(forceExit);
    logger.info({ event: 'shutdown_complete' }, 'shutdown complete');
    process.exit(0);
  });
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
