# آمار استفاده دوباره قابل روشن‌شدن از پنل مدیریت؛ فقط وقتی روشن است یک خط در «حریم خصوصی» دیده می‌شود.
import sys, os, re
src = sys.argv[1]
f = os.path.join(src, 'app/src/main/assets/index.html')
s = open(f, encoding='utf-8').read()
OLD = r"""
// آمار استفاده خاموش و برداشته شده
try{localStorage.setItem('rs_use_off','1');localStorage.removeItem('rs_use')}catch(e){}
(function(){const RX=/آمار[\s\u200c\u0650]*ناشناس|آمار[\s\u200c]*استفاده[\s\u200c]*از[\s\u200c]*بخش/;
 const kill=()=>{const u=document.getElementById('useOn');if(u){const c=u.closest('.card')||u.closest('label');if(c)c.remove();else u.remove()}
  document.querySelectorAll('p,li,small,.sub,label').forEach(e=>{if(!e.isConnected||e.querySelector('input,button,select,textarea,h1,h2,h3'))return;const t=e.textContent||'';if(RX.test(t)&&t.length<600)e.remove()})};
 try{new MutationObserver(()=>{clearTimeout(kill.t);kill.t=setTimeout(kill,30)}).observe(document.documentElement,{childList:true,subtree:true})}catch(e){}
 if(document.readyState!=='loading')kill();else document.addEventListener('DOMContentLoaded',kill)})();
"""
if s.count(OLD) != 1: sys.exit('old block not found')
NEW = r"""
// آمار استفاده: روشن/خاموش و مدت از پنل مدیریت؛ فقط وقتی روشن است در «حریم خصوصی» گفته می‌شود
(function(){const K='rs_usecfg';let c={};try{c=JSON.parse(localStorage.getItem(K)||'{}')||{}}catch(e){}
 const live=()=>!!(c.on&&(!c.until||Date.now()/1000<c.until));
 const apply=()=>{try{if(live())localStorage.removeItem('rs_use_off');else{localStorage.setItem('rs_use_off','1');localStorage.removeItem('rs_use')}}catch(e){}};apply();
 const LINE='برای بهبود برنامه، تعداد دفعات استفاده از بخش‌ها به‌صورت ناشناس شمرده می‌شود؛ هیچ مبلغ، نام، شماره یا اطلاعات حساب فرستاده نمی‌شود.';
 const RX=/آمار[\s\u200c\u0650]*ناشناس|آمار[\s\u200c]*استفاده[\s\u200c]*از[\s\u200c]*بخش/;
 const fix=()=>{const u=document.getElementById('useOn');if(u){const x=u.closest('.card')||u.closest('label');(x||u).remove()}
  document.querySelectorAll('p,li,small,.sub,label').forEach(e=>{if(!e.isConnected||e.hasAttribute('data-uline')||e.querySelector('input,button,select,textarea,h1,h2,h3'))return;const t=e.textContent||'';if(RX.test(t)&&t.length<600)e.remove()});
  const L=[...document.querySelectorAll('[data-uline]')];if(!live()){L.forEach(e=>e.remove());return}if(L.length)return;
  const h=[...document.querySelectorAll('h1,h2,h3,h4,h5,summary,b,strong')].find(e=>/حریم[\s\u200c]*خصوصی/.test(e.textContent||'')&&(e.textContent||'').length<60&&!e.closest('nav,.side,button,a,.it'));
  if(!h)return;const p=document.createElement('p');p.setAttribute('data-uline','1');p.className='sub';p.textContent=LINE;
  const an=(h.tagName==='B'||h.tagName==='STRONG')&&h.parentElement&&h.parentElement.tagName==='P'?h.parentElement:h;an.insertAdjacentElement('afterend',p)};
 try{new MutationObserver(()=>{clearTimeout(fix.t);fix.t=setTimeout(fix,40)}).observe(document.documentElement,{childList:true,subtree:true})}catch(e){}
 if(document.readyState!=='loading')fix();else document.addEventListener('DOMContentLoaded',fix);
 const load=()=>{try{if(!window.RSApi||(c.at&&Date.now()-c.at<36e5))return;RSApi('GET','/v1/pub/usage-cfg').then(r=>{if(r&&r.st===200&&r.j){c={on:!!r.j.on,until:+r.j.until||0,at:Date.now()};try{localStorage.setItem(K,JSON.stringify(c))}catch(e){}apply();fix()}}).catch(()=>{})}catch(e){}};
 setTimeout(load,5000);setInterval(load,36e5);
})();
"""
s = s.replace(OLD, NEW)
if s.count('/v1/app/x-off') < 1: sys.exit('x-off missing')
s = s.replace('/v1/app/x-off', '/v1/app/usage')
open(f, 'w', encoding='utf-8').write(s)
print('ok')
