import http from 'k6/http';
import { check } from 'k6';

// Scaled 15x peak test for laptop kind (default RATE=10 -> peak 150 req/s).
// Production design target is 150 -> 2,250 req/s (same 15x multiplier).
const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';
const HOST_HEADER = __ENV.HOST_HEADER || 'api.local';
const RATE = Number(__ENV.RATE || '10');
const PEAK = RATE * 15;

export const options = {
  scenarios: {
    burst_15x: {
      executor: 'ramping-arrival-rate',
      startRate: RATE,
      timeUnit: '1s',
      preAllocatedVUs: 30,
      maxVUs: 250,
      stages: [
        { target: RATE, duration: '20s' },   // baseline
        { target: PEAK, duration: '40s' },   // ramp 15x
        { target: PEAK, duration: '60s' },   // hold peak
        { target: RATE, duration: '30s' },   // ramp down
        { target: RATE, duration: '20s' },   // settle
      ],
    },
  },
  thresholds: {
    http_req_duration: ['p(95)<400'],
    http_req_failed: ['rate<0.01'],
  },
};

export default function () {
  const res = http.get(`${BASE_URL}/`, {
    headers: { Host: HOST_HEADER },
    timeout: '3s',
  });
  check(res, { 'status 200': (r) => r.status === 200 });
}
