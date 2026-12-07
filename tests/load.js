import http from 'k6/http';
import { check } from 'k6';

const rate = Number(__ENV.RATE || '40');
const duration = __ENV.DURATION || '10m';
const path = __ENV.LOAD_PATH || '/api/items';
if (!__ENV.BASE_URL) throw new Error('Set BASE_URL to the project ALB URL.');

export const options = {
  insecureSkipTLSVerify: __ENV.SELF_SIGNED_TLS === 'true',
  scenarios: {
    steady: {
      executor: 'constant-arrival-rate',
      rate,
      timeUnit: '1s',
      duration,
      preAllocatedVUs: Number(__ENV.PREALLOCATED_VUS || '25'),
      maxVUs: Number(__ENV.MAX_VUS || '100'),
    },
  },
  thresholds: {
    checks: ['rate>0.99'],
    http_req_failed: ['rate<0.01'],
    dropped_iterations: ['count<10'],
  },
};

export default function () {
  const response = http.get(__ENV.BASE_URL + path, { timeout: '8s' });
  check(response, { 'HTTP 200': (result) => result.status === 200 });
}
