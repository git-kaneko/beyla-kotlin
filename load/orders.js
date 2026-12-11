// README 6 手順 3 用の負荷スクリプト。
//
//   docker compose --profile load run --rm k6
//
// 単発リクエストだと carrier の載せ替えが起きにくく OFF / ON の差が出ない、
// という README 6 の注記を踏まえて、同時実行数を上げて叩く。

import http from 'k6/http';
import { check, sleep } from 'k6';

const TARGET = __ENV.TARGET || 'http://localhost:8080';
const SKUS = ['SKU-001', 'SKU-002', 'SKU-003'];

export const options = {
  scenarios: {
    orders: {
      executor: 'constant-vus',
      vus: Number(__ENV.K6_VUS || 50),
      duration: __ENV.K6_DURATION || '60s',
      gracefulStop: '10s',
    },
  },
  // 失敗で止めたいわけではないので閾値は緩めに。数字は結果を見るためのもの。
  thresholds: {
    http_req_failed: ['rate<0.5'],
  },
};

export default function () {
  const sku = SKUS[Math.floor(Math.random() * SKUS.length)];
  const headers = { 'Content-Type': 'application/json' };
  const calls = __ENV.K6_CALLS || '';
  if (calls === 'mix') headers['X-Calls'] = Math.random() < 0.5 ? 'par' : 'seq';
  else if (calls) headers['X-Calls'] = calls;
  const res = http.post(
    `${TARGET}/orders`,
    JSON.stringify({ sku, quantity: 1 }),
    { headers, tags: { name: 'POST /orders' } },
  );
  check(res, { 'created': (r) => r.status === 201 });
  const pause = Number(__ENV.K6_SLEEP || 0);
  if (pause > 0) sleep(pause);
}
