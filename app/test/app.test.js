import { describe, expect, it } from 'vitest';
import request from 'supertest';
import pino from 'pino';
import { createApp } from '../src/app.js';

const config = {
  port: 8080,
  logLevel: 'silent',
  environment: 'test',
  version: '1.0.0-test',
};

const app = createApp(config, pino({ level: 'silent' }));

describe('GET /', () => {
  it('returns the greeting, status and version', async () => {
    const response = await request(app).get('/');

    expect(response.status).toBe(200);
    expect(response.body).toEqual({
      message: 'Hello from DevOps Task!',
      status: 'running',
      version: '1.0.0-test',
    });
  });
});

describe('GET /health', () => {
  it('reports ok with version and environment', async () => {
    const response = await request(app).get('/health');

    expect(response.status).toBe(200);
    expect(response.body.status).toBe('ok');
    expect(response.body.version).toBe('1.0.0-test');
    expect(response.body.environment).toBe('test');
  });
});

describe('GET /metrics', () => {
  it('exposes Prometheus metrics including request, error and latency series', async () => {
    await request(app).get('/');

    const response = await request(app).get('/metrics');

    expect(response.status).toBe(200);
    expect(response.headers['content-type']).toContain('text/plain');
    expect(response.text).toContain('http_requests_total');
    expect(response.text).toContain('http_errors_total');
    expect(response.text).toContain('http_request_duration_seconds_bucket');
  });
});

describe('unknown routes', () => {
  it('returns a JSON 404', async () => {
    const response = await request(app).get('/does-not-exist');

    expect(response.status).toBe(404);
    expect(response.body.error).toBe('not_found');
  });
});
