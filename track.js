/* Anonyme Klick- und Ablauf-Statistik (siehe datenschutz.html, Abschnitt „Nutzungsstatistik“).
   Gespeichert wird nur: Seite, Art (gesehen/geklickt/Schritt/Bildschirm), Name des Buttons, Quelle,
   eine zufällige Besuchs-Kennung, die nur im Arbeitsspeicher dieses einen Seitenaufrufs lebt.
   Keine Cookies, nichts auf dem Gerät, keine Nutzer-ID, keine IP in der Statistik, keine Eingaben aus Formularen.
   Abschalten: datenschutz.html → „Nutzungsstatistik auf diesem Gerät aus“ (oder Browser-Signal „Global Privacy Control“). */
(function(){
  if(window.triTrack)return;
  const SB_URL="https://ugfeawsptsrtthjevkha.supabase.co";
  const SB_KEY="sb_publishable_VLHosoZ6CBAq7hq_WnjLTg_8CDWBrqk";
  const optedOut=()=>{try{if(localStorage.getItem("trisys:notrack")==="1")return true}catch(e){}return navigator.globalPrivacyControl===true};
  const rnd=()=>{const a=new Uint8Array(8);(crypto||window.msCrypto).getRandomValues(a);return Array.from(a,b=>b.toString(16).padStart(2,"0")).join("")};
  let bound=false,page=null,sid=rnd(),src="",q=[],once=new Set(),timer=null,off=false,token=null,screenFn=null;
  const srcOf=()=>{const p=new URLSearchParams(location.search);let s=p.get("src")||p.get("utm_source")||(p.get("ref")?"empfehlung":"");
    if(!s&&document.referrer){try{const h=new URL(document.referrer).hostname;s=h===location.hostname?"intern":h.replace(/^www\./,"")}catch(e){}}return s};
  const dead=()=>off||!page||optedOut();

  function flush(){
    clearTimeout(timer);timer=null;if(!q.length||dead()){q=[];return}
    const evs=q.splice(0,60);
    const h={"Content-Type":"application/json",apikey:SB_KEY};if(token)h.Authorization="Bearer "+token;
    try{fetch(SB_URL+"/rest/v1/rpc/track_ui",{method:"POST",keepalive:true,headers:h,body:JSON.stringify({pg:page,sid,sr:src,evs})}).catch(()=>{})}catch(e){}
    if(q.length)timer=setTimeout(flush,500);
  }
  function add(k,e){
    if(dead()||!e)return;e=String(e).slice(0,60);
    if(k!=="click"){const key=k+"|"+e;if(once.has(key))return;once.add(key)}
    q.push({k,e});if(q.length>=40)flush();else if(!timer)timer=setTimeout(flush,4000);
  }

  /* Name eines Buttons: festes data-track, sonst Funktion (data-v/-a/-cx/…), sonst id, sonst kurzer Text ohne Zahlen. */
  const SEL='[data-track],button,a[href],summary,[role=button],[data-a],[data-v],[data-cx],input[type=checkbox],input[type=radio],select';
  function keyOf(t){
    const d=t.dataset||{};
    if(d.track)return d.track;
    if(d.v)return"nav:"+d.v;
    if(d.cx)return"cx:"+d.cx+(d.t?":"+d.t:"");
    if(d.a)return"a:"+d.a;
    if(d.tab)return"tab:"+d.tab;
    if(d.open)return"open:"+d.open;
    if(t.matches("input,select"))return"feld:"+(t.name||t.id||t.type)+(t.type==="radio"?"="+t.value:"");
    if(t.id)return"#"+t.id;
    let s=(t.getAttribute("aria-label")||t.textContent||"").replace(/\s+/g," ").trim().replace(/\d+([.,:]\d+)*/g,"#").slice(0,36);
    if(!s&&t.tagName==="A"){try{s="link:"+new URL(t.href).pathname.split("/").pop()}catch(e){}}
    return s?(t.tagName==="A"?"link:":"btn:")+s.replace(/^link:link:/,"link:"):"";
  }
  function where(t){
    const sh=t.closest&&t.closest("#sheetRoot .sheet");
    if(sh){const h=sh.querySelector("h2");return"sheet "+(h?h.textContent.replace(/\d+/g,"#").trim().slice(0,20):"")}
    return screenFn?screenFn():"";
  }
  const full=t=>{const k=keyOf(t);if(!k)return"";const w=where(t);return(w?w+"/":"")+k};

  function bind(doc){
    doc.addEventListener("click",e=>{const t=e.target.closest&&e.target.closest(SEL);if(!t||t.closest("[data-notrack]"))return;add("click",full(t))},true);
    // „gesehen“: sichtbare Buttons einmal pro Besuch melden, damit man sieht, was nie geklickt wird
    let pend=null;const scan=()=>{pend=null;if(dead())return;
      const sc=screenFn&&screenFn();if(sc)add("screen",sc);
      doc.querySelectorAll(SEL).forEach(t=>{if(t.closest("[data-notrack]")||!(t.offsetParent||t.getClientRects().length))return;const k=full(t);if(k)add("seen",k)})};
    const later=()=>{if(!pend)pend=setTimeout(scan,900)};
    try{new MutationObserver(later).observe(doc.body||doc.documentElement,{childList:true,subtree:true})}catch(e){}
    later();
    addEventListener("pagehide",flush);
    doc.addEventListener("visibilitychange",()=>{if(doc.hidden)flush()});
  }

  window.triTrack={
    /* pg: coaching | login | app | install */
    start(pg,o){o=o||{};page=pg;src=srcOf();if(o.screen)screenFn=o.screen;if(o.token!==undefined)token=o.token;if(!bound){bound=true;bind(document)}},
    rebind(o){o=o||{};if(o.screen)screenFn=o.screen;if(!src)src=srcOf();bound=true;bind(document)}, // nach document.write (Lader → App)
    step(name){add("step",name)},
    click(name){add("click",name)},
    token(t){t=t||null;if(t!==token){flush();token=t}}, // vorher Gesammeltes noch mit der alten Rolle senden
    page(p){flush();page=p;sid=rnd();once.clear()},
    off(){off=true;q=[]},
    on(){off=false},
    optedOut,
    setOptOut(v){try{v?localStorage.setItem("trisys:notrack","1"):localStorage.removeItem("trisys:notrack")}catch(e){}if(v)q=[]},
    flush
  };
})();
