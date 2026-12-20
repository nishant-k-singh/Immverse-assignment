import http from 'k6/http';
import { check } from 'k6';

// Steady load against /api/orders-demo for expand/contract migration evidence.
const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';
const HOST_HEADER = __ENV.HOST_HEADER || 'api.local';
const RATE = Number(__ENV.RATE || '15');
const DURATION = __ENV.DURATION || '35s';

export const options = {
  scenarios: {
    orders: {
      executor: 'constant-arrival-rate',
      rate: RATE,
      timeUnit: '1s',
      duration: DURATION,
      preAllocatedVUs: 15,
      maxVUs: 60,
    },
  },
};

export default function () {
  const res = http.get(`${BASE_URL}/api/orders-demo`, {
    headers: { Host: HOST_HEADER },
    timeout: '5s',
  });
  check(res, { 'status 200': (r) => r.status === 200 });
}
