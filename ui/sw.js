// دفتر تراز — Service Worker نسخهٔ وب (نصب روی آیفون و اندروید از مرورگر، کار بدون اینترنت)
// صفحه: اول اینترنت، اگر نبود نسخهٔ ذخیره‌شده. فایل‌های ثابت: نسخهٔ ذخیره‌شده و به‌روزرسانی پشت صحنه. /v1/ (اطلاعات) هرگز ذخیره نمی‌شود.
const C='tt-web-v1';
self.addEventListener('install',e=>{e.waitUntil(caches.open(C).then(c=>c.addAll(['./','./index.html']).catch(()=>{})));self.skipWaiting()});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x.startsWith('tt-web-')&&x!==C).map(x=>caches.delete(x)))).then(()=>self.clients.claim()))});
self.addEventListener('fetch',e=>{const r=e.request;if(r.method!=='GET')return;let u;try{u=new URL(r.url)}catch(x){return}
  if(u.origin!==location.origin||!u.pathname.startsWith('/app/')||u.pathname.endsWith('/sw.js'))return;
  if(r.mode==='navigate'||/\.html?$/.test(u.pathname)||u.pathname.endsWith('/')){
    e.respondWith((async()=>{const c=await caches.open(C);try{const ctl=new AbortController();const t=setTimeout(()=>ctl.abort(),6000);const n=await fetch(r,{signal:ctl.signal});clearTimeout(t);if(n.ok)c.put(r.mode==='navigate'?'./index.html':r,n.clone());return n}
      catch(x){return (await c.match(r,{ignoreSearch:true}))||(await c.match('./index.html'))||new Response('اتصال برقرار نیست',{status:503,headers:{'Content-Type':'text/plain; charset=utf-8'}})}})());return}
  e.respondWith((async()=>{const c=await caches.open(C);const h=await c.match(r);const n=fetch(r).then(x=>{if(x.ok&&x.type==='basic')c.put(r,x.clone());return x}).catch(()=>h);return h||n})())});
