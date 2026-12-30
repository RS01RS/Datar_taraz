# صفحهٔ «استفاده از امکانات» بدون پارامتر d هشدار PHP می‌داد
import sys, os, re
f = os.path.join(sys.argv[1], 'app/admin.php')
s = open(f, encoding='utf-8').read()
pat = re.compile(r"\$_(GET|POST|REQUEST)\[(['\"])d\2\](?!\s*\?\?)(?!\s*=[^=])")
s2, n = pat.subn(lambda m: "($_%s['d'] ?? '')" % m.group(1), s)
if n: open(f, 'w', encoding='utf-8').write(s2)
print('ok', n)
