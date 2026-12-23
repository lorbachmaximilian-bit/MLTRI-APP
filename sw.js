// ENTWURF für die Supabase-Version: Lader + Supabase-Bibliothek offline verfügbar, Supabase-Anfragen nie cachen.
const C="tri-v34";
const F=["./","index.html","app.html","manifest.webmanifest","icon-192.png","icon-512.png","icon-180.png","install.html","coaching.html","coach.jpg","track.js","agb.html","datenschutz.html","impressum.html","widerruf.html","kuendigen.html","fonts/inter-latin.woff2","fonts/poppins-600-latin.woff2","fonts/poppins-700-latin.woff2",
  "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.120.1/dist/umd/supabase.js"];
self.addEventListener("install",e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>Promise.all(F.map(u=>c.add(u).catch(()=>{})))))});
self.addEventListener("activate",e=>e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==C).map(x=>caches.delete(x)))).then(()=>self.clients.claim())));
self.addEventListener("fetch",e=>{
  const u=new URL(e.request.url);
  if(e.request.method!=="GET"||u.hostname.endsWith(".supabase.co"))return; // Daten/Login immer live
  e.respondWith(fetch(e.request).then(r=>{const cp=r.clone();caches.open(C).then(c=>c.put(e.request,cp)).catch(()=>{});return r}).catch(()=>caches.match(e.request)));
});

// Push-Benachrichtigungen
self.addEventListener("push",e=>{let d={};try{d=e.data?e.data.json():{}}catch(_){d={body:e.data&&e.data.text()}}
  e.waitUntil(self.registration.showNotification(d.title||"ML Tri Training",{body:d.body||"",icon:"icon-192.png",badge:"icon-192.png",data:{url:d.url||"./"}}))});
self.addEventListener("notificationclick",e=>{e.notification.close();const url=new URL((e.notification.data&&e.notification.data.url)||"./",self.registration.scope).href;
  e.waitUntil(clients.matchAll({type:"window",includeUncontrolled:true}).then(l=>{for(const c of l){if(c.url.startsWith(self.registration.scope)&&"focus"in c)return c.focus()}return clients.openWindow(url)}))});
