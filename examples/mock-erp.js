// Tiny mock ERP endpoint for local demos.
// Set MOCK_ERP_FAIL_TIMES=2 to watch RelayBeacon retry: the first two
// requests get a 503, the third succeeds.
import http from 'node:http';

const port = Number.parseInt(process.env.MOCK_ERP_PORT ?? '9090', 10);
const failTimes = Number.parseInt(process.env.MOCK_ERP_FAIL_TIMES ?? '0', 10);
let received = 0;

const server = http.createServer((req, res) => {
  let body = '';
  req.on('data', (chunk) => {
    body += chunk;
  });
  req.on('end', () => {
    received += 1;
    const entry = {
      event: 'mock_erp_received',
      attempt: received,
      topic: req.headers['x-relaybeacon-topic'],
      event_id: req.headers['x-relaybeacon-event-id'],
      idempotency_key: req.headers['x-idempotency-key'],
      bytes: Buffer.byteLength(body),
    };

    if (received <= failTimes) {
      console.log(JSON.stringify({ ...entry, result: 'simulated_failure' }));
      res.writeHead(503, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: 'temporarily_unavailable' }));
      return;
    }

    console.log(JSON.stringify({ ...entry, result: 'stored' }));
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ status: 'stored' }));
  });
});

server.listen(port, () => {
  console.log(
    JSON.stringify({ event: 'mock_erp_started', port, fail_times: failTimes }),
  );
});
