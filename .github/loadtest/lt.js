// تست بار دفتر تراز: هر کاربر مجازی = یک مشتری پرکار که فاکتور می‌سازد و همگام می‌کند.
import http from 'k6/http';
import crypto from 'k6/crypto';
import { sleep, check } from 'k6';
import { Trend, Rate, Counter } from 'k6/metrics';

const SCALE = +__ENV.SCALE || 1, BASE = __ENV.BASE, KEY = __ENV.DEPLOY_KEY, SHARD = +__ENV.SHARD || 0, PER = +__ENV.PER || 100, MIN = +__ENV.MIN || 30;
const ST = [[4, .1], [4, .25], [4, .5], [4, .75], [4, 1], [5, 1]];   // دقیقه، سهم از بیشترین
export const options = {
  scenarios: { u: { executor: 'ramping-vus', startVUs: 0, stages: ST.map(([m, f]) => ({ duration: Math.round(m * 60 * SCALE) + 's', target: Math.max(1, Math.round(PER * f)) })).concat([{ duration: '30s', target: 0 }]), gracefulRampDown: '20s' } },
  thresholds: {
    real_err: [{ threshold: 'rate<0.05', abortOnFail: true, delayAbortEval: '90s' }],
    'http_req_duration{kind:sync}': [{ threshold: 'p(95)<5000', abortOnFail: true, delayAbortEval: '90s' }],
  },
  summaryTrendStats: ['avg', 'med', 'p(90)', 'p(95)', 'max'],
  discardResponseBodies: false,
};
const realErr = new Rate('real_err'), rl = new Counter('ratelimited'), SC = {};
['0', '4xx', '404', '500', '502', '503', '504', '5xx'].forEach(k => { SC[k] = new Counter('st_' + k); });
const stageLat = ST.map((_, i) => new Trend('lat_s' + (i + 1), true)), stageErr = ST.map((_, i) => new Rate('err_s' + (i + 1)));
const t0 = Date.now();
function stage() { let m = (Date.now() - t0) / 60000 / SCALE, a = 0; for (let i = 0; i < ST.length; i++) { a += ST[i][0]; if (m < a) return i; } return ST.length - 1; }
const H = { 'Content-Type': 'application/json', 'X-TT-Client': 'web/L2', 'Accept': 'application/json' };
function rec(r, kind) {
  const s = stage(), isRL = r.status === 503 && String(r.body || '').indexOf('Temporarily') >= 0;
  if (isRL) { rl.add(1); return; }
  const k = String(r.status); if (r.status === 0 || (r.status >= 400 && r.status !== 200)) (SC[k] || (r.status >= 500 ? SC['5xx'] : SC['4xx'])).add(1);
  const bad = r.status === 0 || r.status >= 500;
  realErr.add(bad); stageErr[s].add(bad); if (!bad) stageLat[s].add(r.timings.duration);
}
function sig(msg) { const ts = Math.floor(Date.now() / 1000); return { ts, sig: crypto.hmac('sha256', KEY, msg + '|' + ts, 'hex') }; }
let tok = null, ws = 0, rev = 0, n = 0;
function inv() {
  n++; const items = []; for (let i = 0; i < 4; i++) items.push({ name: 'کالای آزمایشی ' + i, qty: 1 + (i % 3), price: 125000 * (i + 1), unit: 'عدد' });
  return { id: 'lt' + __VU + '_' + n + '_' + Math.random().toString(36).slice(2, 8), type: 'sale', number: n, date: Date.now(), party: { name: 'مشتری آزمایشی ' + (n % 20) }, items, total: items.reduce((a, x) => a + x.qty * x.price, 0), note: 'تست بار', updatedAt: Date.now() };
}
export default function () {
  if (!tok) {
    const num = SHARD * 1000 + __VU, s = sig('lt|' + num + '|' + MIN);
    const r = http.post(BASE + '/v1/lt/login', JSON.stringify({ n: num, min: MIN, ts: s.ts, sig: s.sig }), { headers: H, tags: { kind: 'login' } }); rec(r, 'login');
    if (r.status !== 200) { sleep(5); return; }
    tok = r.json('token'); H.Authorization = 'Bearer ' + tok;
    const o = http.post(BASE + '/v1/sync/open', '{}', { headers: Object.assign({}, H, { Authorization: 'Bearer ' + tok }), tags: { kind: 'sync' } }); rec(o, 'sync');
    if (o.status !== 200) { tok = null; sleep(5); return; }
    ws = +(o.json('own.ws') || 0); if (!ws) { tok = null; sleep(5); return; }
  }
  const hh = Object.assign({}, H, { Authorization: 'Bearer ' + tok });
  const ch = [0, 1, 2].map(() => { const d = inv(); return { c: 'invoices', i: d.id, d }; });
  const p = http.post(BASE + '/v1/sync/push', JSON.stringify({ ws, ch }), { headers: hh, tags: { kind: 'sync' } }); rec(p, 'sync');
  check(p, { 'push ok': (r) => r.status === 200 });
  const g = http.get(BASE + '/v1/sync/pull?ws=' + ws + '&since=' + rev, { headers: hh, tags: { kind: 'sync' } }); rec(g, 'sync');
  if (g.status === 200) { try { rev = g.json('rev') || rev; } catch (e) { } }
  sleep((12 + Math.random() * 8) * Math.min(1, SCALE * 4));
}
export function handleSummary(d) {
  const m = d.metrics, v = (k, s) => (m[k] && m[k].values ? m[k].values[s] : null), o = { shard: SHARD, per: PER, stages: [] };
  ST.forEach((_, i) => o.stages.push({ f: ST[i][1], p50: v('lat_s' + (i + 1), 'med'), p95: v('lat_s' + (i + 1), 'p(95)'), err: v('err_s' + (i + 1), 'rate'), n: v('lat_s' + (i + 1), 'count') }));
  o.reqs = v('http_reqs', 'count'); o.rps = v('http_reqs', 'rate'); o.p50 = v('http_req_duration', 'med'); o.p95 = v('http_req_duration', 'p(95)');
  o.err = v('real_err', 'rate'); o.rl = v('ratelimited', 'count') || 0; o.vus_max = v('vus_max', 'max'); o.aborted = !!(d.state && d.state.testRunDurationMs < (ST.reduce((a, x) => a + x[0], 0) * 60000 * SCALE * 0.95));
  o.status = {}; ['0', '4xx', '404', '500', '502', '503', '504', '5xx'].forEach(k => { const c = v('st_' + k, 'count'); if (c) o.status[k] = c; });
  o.dur_min = d.state ? Math.round(d.state.testRunDurationMs / 600) / 100 : null;
  return { ['shard-' + SHARD + '.json']: JSON.stringify(o), stdout: JSON.stringify(o) + '\n' };
}
