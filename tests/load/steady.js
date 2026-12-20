import http from 'k6/http';
import { check } from 'k6';

// Constant-arrival-rate load through ingress-nginx for rollout & rollback evidence.
const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';
const HOST_HEADER = __ENV.HOST_HEADER || 'api.local';
const RATE = Number(__ENV.RATE || '20');
const DURATION = __ENV.DURATION || '120s';

export const options = {
  scenarios: {
    steady: {
      executor: 'constant-arrival-rate',
      rate: RATE,
      timeUnit: '1s',
      duration: DURATION,
      preAllocatedVUs: 20,
      maxVUs: 100,
    },
  },
  thresholds: {
    http_req_duration: ['p(95)<400'],
  },
};

export default function () {
  const res = http.get(`${BASE_URL}/`, {
    headers: { Host: HOST_HEADER },
    timeout: __ENV.TIMEOUT || '5s',
  });
  check(res, { 'status 200': (r) => r.status === 200 });
}
