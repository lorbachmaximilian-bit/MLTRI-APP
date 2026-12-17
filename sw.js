// ENTWURF für die Supabase-Version: Lader + Supabase-Bibliothek offline verfügbar, Supabase-Anfragen nie cachen.
const C="tri-v8";
const F=["./","index.html","app.html","manifest.webmanifest","icon-192.png","icon-512.png","icon-180.png","install.html","coaching.html",
  "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2"];
self.addEventListener("install",e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>Promise.all(F.map(u=>c.add(u).catch(()=>{})))))});
self.addEventListener("activate",e=>e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==C).map(x=>caches.delete(x)))).then(()=>self.clients.claim())));
self.addEventListener("fetch",e=>{
  const u=new URL(e.request.url);
  if(e.request.method!=="GET"||u.hostname.endsWith(".supabase.co"))return; // Daten/Login immer live
  e.respondWith(fetch(e.request).then(r=>{const cp=r.clone();caches.open(C).then(c=>c.put(e.request,cp)).catch(()=>{});return r}).catch(()=>caches.match(e.request)));
});
