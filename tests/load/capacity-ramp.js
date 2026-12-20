import http from 'k6/http';
import { check } from 'k6';

// Ramps RPS against a single API pod (HPA pinned to 1) to measure real
// sustainable req/s/pod before p95 >= 400 ms or errors appear.
const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';
const HOST_HEADER = __ENV.HOST_HEADER || 'api.local';

export const options = {
  scenarios: {
    ramp: {
      executor: 'ramping-arrival-rate',
      startRate: 20,
      timeUnit: '1s',
      preAllocatedVUs: 40,
      maxVUs: 250,
      stages: [
        { target: 20, duration: '15s' },
        { target: 40, duration: '15s' },
        { target: 60, duration: '15s' },
        { target: 100, duration: '15s' },
        { target: 150, duration: '15s' },
        { target: 200, duration: '15s' },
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
    timeout: '2s',
  });
  check(res, { 'status 200': (r) => r.status === 200 });
}
