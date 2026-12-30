# حذف کامل آمار استفاده: هیچ چیزی فرستاده نمی‌شود، کارت تنظیمات و متن‌های مربوط در «درباره / قوانین / حریم خصوصی» برداشته می‌شوند.
import sys, os
src = sys.argv[1]
f = os.path.join(src, 'app/src/main/assets/index.html')
s = open(f, encoding='utf-8').read()
if s.count('/v1/app/usage') < 1: sys.exit('marker usage endpoint missing')
s = s.replace('/v1/app/usage', '/v1/app/x-off')
tag = '<script type="text/x-rs"'
i = s.find(tag)
if i < 0: sys.exit('no x-rs block')
j = s.find('>', i) + 1
inj = r"""
// آمار استفاده خاموش و برداشته شده
try{localStorage.setItem('rs_use_off','1');localStorage.removeItem('rs_use')}catch(e){}
(function(){const RX=/آمار[\s\u200c\u0650]*ناشناس|آمار[\s\u200c]*استفاده[\s\u200c]*از[\s\u200c]*بخش/;
 const kill=()=>{const u=document.getElementById('useOn');if(u){const c=u.closest('.card')||u.closest('label');if(c)c.remove();else u.remove()}
  document.querySelectorAll('p,li,small,.sub,label').forEach(e=>{if(!e.isConnected||e.querySelector('input,button,select,textarea,h1,h2,h3'))return;const t=e.textContent||'';if(RX.test(t)&&t.length<600)e.remove()})};
 try{new MutationObserver(()=>{clearTimeout(kill.t);kill.t=setTimeout(kill,30)}).observe(document.documentElement,{childList:true,subtree:true})}catch(e){}
 if(document.readyState!=='loading')kill();else document.addEventListener('DOMContentLoaded',kill)})();
"""
s = s[:j] + inj + s[j:]
open(f, 'w', encoding='utf-8').write(s)
t = os.path.join(src, 'tools/usage-test.js')
if os.path.exists(t): os.remove(t)
print('ok')
