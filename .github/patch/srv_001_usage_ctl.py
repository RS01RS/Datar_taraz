# آمار استفاده: روشن/خاموش و مدت از پنل مدیریت (صفحهٔ «استفاده از امکانات») + نشانی عمومی وضعیت برای برنامه
import sys, os, re
src = sys.argv[1]
U = os.path.join(src, 'app/lib/usage.php')
A = os.path.join(src, 'app/api.php')
u = open(U, encoding='utf-8').read()
for fn in ('usage_ingest', 'usage_admin_html'):
    if len(re.findall(r'function\s+%s\s*\(' % fn, u)) != 1: sys.exit('fn missing ' + fn)
    u = re.sub(r'function\s+%s\s*\(' % fn, 'function %s_core(' % fn, u)
u = u.rstrip()
if u.endswith('?>'): u = u[:-2].rstrip()
u += r"""

/** آمار استفاده روشن است؟ (از پنل مدیریت؛ با پایان مدت خودکار خاموش می‌شود) */
function usage_live(): bool
{
    if ((string)setting('usage_on', '0') !== '1') return false;
    $t = (int)setting('usage_until', '0');
    return $t === 0 || time() < $t;
}
function usage_cfg(): array
{
    $on = usage_live(); $t = (int)setting('usage_until', '0');
    return ['ok' => true, 'on' => $on, 'until' => $on ? $t : 0];
}
function usage_ingest(...$a)
{
    if (!usage_live()) { header('Content-Type: application/json; charset=utf-8'); header('Cache-Control: no-store'); echo json_encode(['ok' => true, 'off' => 1]); exit; }
    return usage_ingest_core(...$a);
}
function usage_ctl_html(): string
{
    $ck = (string)($_COOKIE['__Host-tzadm'] ?? ''); $cs = '';
    if ($ck !== '') { $r = App::one('SELECT csrf FROM admin_sess WHERE sh=?', [App::hmac('adm|' . $ck)]); $cs = (string)($r['csrf'] ?? ''); }
    $msg = '';
    if (($_SERVER['REQUEST_METHOD'] ?? '') === 'POST' && (string)($_POST['a'] ?? '') === 'usectl') {
        if ($cs === '' || !hash_equals($cs, (string)($_POST['csrf'] ?? ''))) $msg = 'نشست نامعتبر است؛ صفحه را تازه کن.';
        else {
            $on = !empty($_POST['on']) ? '1' : '0'; $d = max(0, min(365, (int)($_POST['days'] ?? 0)));
            setting_set('usage_on', $on); setting_set('usage_until', ($on === '1' && $d > 0) ? (string)(time() + $d * 86400) : '0');
            $msg = $on === '1' ? 'روشن شد.' : 'خاموش شد؛ متن حریم خصوصی هم از برنامه برداشته می‌شود.';
        }
    }
    $live = usage_live(); $t = (int)setting('usage_until', '0'); $left = ($live && $t > 0) ? (int)ceil(($t - time()) / 86400) : 0;
    $e = fn($s) => htmlspecialchars((string)$s, ENT_QUOTES, 'UTF-8');
    $st = $live ? ('🟢 روشن' . ($t > 0 ? ' — ' . $left . ' روز دیگر خودکار خاموش می‌شود' : ' — بدون پایان')) : '⚪ خاموش';
    return '<div id="usectl" style="border:1px solid #d6e0e6;border-radius:12px;padding:14px;margin:0 0 14px;background:#fff">'
        . '<b>ارسال آمار استفاده از برنامه‌ها</b><div style="margin:6px 0">' . $e($st) . '</div>'
        . ($msg !== '' ? '<div style="color:#0f7f78;margin:4px 0">' . $e($msg) . '</div>' : '')
        . '<form method="post" style="display:flex;gap:10px;flex-wrap:wrap;align-items:center">'
        . '<input type="hidden" name="csrf" value="' . $e($cs) . '"><input type="hidden" name="a" value="usectl">'
        . '<label><input type="checkbox" name="on" value="1"' . ($live ? ' checked' : '') . '> روشن</label>'
        . '<label>مدت (روز، ۰ = بدون پایان): <input type="number" name="days" min="0" max="365" value="' . ($live ? $left : 30) . '" style="width:80px"></label>'
        . '<button type="submit">ذخیره</button></form>'
        . '<div style="color:#6b7c88;font-size:12px;margin-top:6px">وقتی روشن است، در بخش «حریم خصوصی» برنامه یک خط دربارهٔ آمار ناشناس دیده می‌شود؛ با خاموش شدن یا پایان مدت، آن خط هم برداشته می‌شود و برنامه دیگر چیزی نمی‌فرستد.</div></div>';
}
function usage_admin_html(...$a)
{
    $c = usage_ctl_html();
    ob_start(); $r = usage_admin_html_core(...$a); $o = (string)ob_get_clean();
    if (is_string($r)) { echo $o; return $c . $r; }
    echo $c . $o; return $r;
}
"""
open(U, 'w', encoding='utf-8').write(u + "\n")
a = open(A, encoding='utf-8').read()
K = "if (str_starts_with($path, '/b/')) { require_once __DIR__ . '/lib/booking.php'; bk_public($method, $path); }"
if a.count(K) != 1: sys.exit('api anchor missing')
a = a.replace(K, K + "\nif ($path === '/v1/pub/usage-cfg') { require_once __DIR__ . '/lib/usage.php'; header('Content-Type: application/json; charset=utf-8'); header('Cache-Control: no-store'); echo json_encode(usage_cfg()); exit; }")
open(A, 'w', encoding='utf-8').write(a)
print('ok')
