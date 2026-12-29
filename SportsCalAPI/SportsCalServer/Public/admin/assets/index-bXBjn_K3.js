var He=Object.defineProperty;var ze=(n,e,t)=>e in n?He(n,e,{enumerable:!0,configurable:!0,writable:!0,value:t}):n[e]=t;var f=(n,e,t)=>ze(n,typeof e!="symbol"?e+"":e,t);(function(){const e=document.createElement("link").relList;if(e&&e.supports&&e.supports("modulepreload"))return;for(const r of document.querySelectorAll('link[rel="modulepreload"]'))s(r);new MutationObserver(r=>{for(const a of r)if(a.type==="childList")for(const i of a.addedNodes)i.tagName==="LINK"&&i.rel==="modulepreload"&&s(i)}).observe(document,{childList:!0,subtree:!0});function t(r){const a={};return r.integrity&&(a.integrity=r.integrity),r.referrerPolicy&&(a.referrerPolicy=r.referrerPolicy),r.crossOrigin==="use-credentials"?a.credentials="include":r.crossOrigin==="anonymous"?a.credentials="omit":a.credentials="same-origin",a}function s(r){if(r.ep)return;r.ep=!0;const a=t(r);fetch(r.href,a)}})();class Oe{constructor(e=""){f(this,"baseUrl");this.baseUrl=e}async fetch(e,t){const s=await fetch(`${this.baseUrl}${e}`,{...t,headers:{"Content-Type":"application/json",...t==null?void 0:t.headers}});if(!s.ok)throw new Error(`API error: ${s.statusText}`);return s.json()}async getHealth(){return this.fetch("/api/admin/health")}async getTelemetry(e=14){return this.fetch(`/api/admin/telemetry?days=${e}`)}async getRedisKeys(){return this.fetch("/api/admin/redis/keys")}async getRedisKey(e){return this.fetch(`/api/admin/redis/key/${encodeURIComponent(e)}`)}async getDataGaps(){return this.fetch("/api/admin/data-gaps")}async getLeagueStats(e){return this.fetch(`/api/admin/leagues/${e}/stats`)}async getSchedules(){return this.fetch("/v2025/schedules")}async getTeams(){return this.fetch("/v2025/teams")}async getLiveGames(){return this.fetch("/v2025/all-live-games?cfb=1")}async invalidateKey(e){return this.fetch(`/api/admin/redis/invalidate/${encodeURIComponent(e)}`,{method:"POST"})}async refreshSchedules(){return this.fetch("/api/admin/redis/refresh",{method:"POST"})}async forceRefresh(){return this.fetch("/api/admin/force-refresh",{method:"POST"})}async triggerJob(e){return this.fetch(`/api/admin/jobs/trigger/${e}`,{method:"POST"})}async clearAllCache(){return this.fetch("/api/admin/cache/all",{method:"DELETE"})}async getPushToStartRegistrations(){return this.fetch("/api/admin/push-to-start/registrations")}async getPushToStartDiagnostics(){return this.fetch("/api/admin/push-to-start/diagnostics")}async triggerDebugPushToStart(e,t,s){return this.fetch("/v2025/debug/trigger-push-to-start",{method:"POST",body:JSON.stringify({eventID:e,homeTeam:t,awayTeam:s})})}}const D=new Oe;class We{constructor(e="ws://localhost:8080/ws?cfb=1"){f(this,"ws",null);f(this,"reconnectTimer",null);f(this,"reconnectDelay",5e3);f(this,"url");f(this,"onMessageCallback",null);f(this,"onStatusChange",null);this.url=e}connect(e,t){var s;this.onMessageCallback=e,this.onStatusChange=t||null;try{const r=window.location.protocol==="https:"?this.url.replace("ws://","wss://"):this.url;this.ws=new WebSocket(r),this.ws.onopen=()=>{var a;console.log("WebSocket connected"),(a=this.onStatusChange)==null||a.call(this,!0),this.reconnectTimer&&(clearTimeout(this.reconnectTimer),this.reconnectTimer=null)},this.ws.onmessage=a=>{var i;try{const o=JSON.parse(a.data);(i=this.onMessageCallback)==null||i.call(this,o)}catch(o){console.error("Failed to parse WebSocket message:",o)}},this.ws.onerror=a=>{var i;console.error("WebSocket error:",a),(i=this.onStatusChange)==null||i.call(this,!1)},this.ws.onclose=()=>{var a;console.log("WebSocket disconnected"),(a=this.onStatusChange)==null||a.call(this,!1),this.scheduleReconnect()}}catch(r){console.error("Failed to connect WebSocket:",r),(s=this.onStatusChange)==null||s.call(this,!1),this.scheduleReconnect()}}scheduleReconnect(){this.reconnectTimer||(this.reconnectTimer=setTimeout(()=>{console.log("Attempting to reconnect WebSocket..."),this.onMessageCallback&&this.connect(this.onMessageCallback,this.onStatusChange||void 0)},this.reconnectDelay))}disconnect(){this.reconnectTimer&&(clearTimeout(this.reconnectTimer),this.reconnectTimer=null),this.ws&&(this.ws.close(),this.ws=null)}isConnected(){var e;return((e=this.ws)==null?void 0:e.readyState)===WebSocket.OPEN}}function P(n){const e=Object.prototype.toString.call(n);return n instanceof Date||typeof n=="object"&&e==="[object Date]"?new n.constructor(+n):typeof n=="number"||e==="[object Number]"||typeof n=="string"||e==="[object String]"?new Date(n):new Date(NaN)}function j(n,e){return n instanceof Date?new n.constructor(e):new Date(e)}const Ce=6048e5,je=864e5,V=43200,ge=1440;let Ne={};function X(){return Ne}function K(n,e){var o,l,c,d;const t=X(),s=(e==null?void 0:e.weekStartsOn)??((l=(o=e==null?void 0:e.locale)==null?void 0:o.options)==null?void 0:l.weekStartsOn)??t.weekStartsOn??((d=(c=t.locale)==null?void 0:c.options)==null?void 0:d.weekStartsOn)??0,r=P(n),a=r.getDay(),i=(a<s?7:0)+a-s;return r.setDate(r.getDate()-i),r.setHours(0,0,0,0),r}function te(n){return K(n,{weekStartsOn:1})}function Ee(n){const e=P(n),t=e.getFullYear(),s=j(n,0);s.setFullYear(t+1,0,4),s.setHours(0,0,0,0);const r=te(s),a=j(n,0);a.setFullYear(t,0,4),a.setHours(0,0,0,0);const i=te(a);return e.getTime()>=r.getTime()?t+1:e.getTime()>=i.getTime()?t:t-1}function pe(n){const e=P(n);return e.setHours(0,0,0,0),e}function se(n){const e=P(n),t=new Date(Date.UTC(e.getFullYear(),e.getMonth(),e.getDate(),e.getHours(),e.getMinutes(),e.getSeconds(),e.getMilliseconds()));return t.setUTCFullYear(e.getFullYear()),+n-+t}function Ie(n,e){const t=pe(n),s=pe(e),r=+t-se(t),a=+s-se(s);return Math.round((r-a)/je)}function Be(n){const e=Ee(n),t=j(n,0);return t.setFullYear(e,0,4),t.setHours(0,0,0,0),te(t)}function ee(n,e){const t=P(n),s=P(e),r=t.getTime()-s.getTime();return r<0?-1:r>0?1:r}function qe(n){return j(n,Date.now())}function Ge(n){return n instanceof Date||typeof n=="object"&&Object.prototype.toString.call(n)==="[object Date]"}function Ue(n){if(!Ge(n)&&typeof n!="number")return!1;const e=P(n);return!isNaN(Number(e))}function Ye(n,e){const t=P(n),s=P(e),r=t.getFullYear()-s.getFullYear(),a=t.getMonth()-s.getMonth();return r*12+a}function Ke(n){return e=>{const s=(n?Math[n]:Math.trunc)(e);return s===0?0:s}}function Xe(n,e){return+P(n)-+P(e)}function Je(n){const e=P(n);return e.setHours(23,59,59,999),e}function Ve(n){const e=P(n),t=e.getMonth();return e.setFullYear(e.getFullYear(),t+1,0),e.setHours(23,59,59,999),e}function Qe(n){const e=P(n);return+Je(e)==+Ve(e)}function Ze(n,e){const t=P(n),s=P(e),r=ee(t,s),a=Math.abs(Ye(t,s));let i;if(a<1)i=0;else{t.getMonth()===1&&t.getDate()>27&&t.setDate(30),t.setMonth(t.getMonth()-r*a);let o=ee(t,s)===-r;Qe(P(n))&&a===1&&ee(n,s)===1&&(o=!1),i=r*(a-Number(o))}return i===0?0:i}function et(n,e,t){const s=Xe(n,e)/1e3;return Ke(t==null?void 0:t.roundingMethod)(s)}function tt(n){const e=P(n),t=j(n,0);return t.setFullYear(e.getFullYear(),0,1),t.setHours(0,0,0,0),t}const st={lessThanXSeconds:{one:"less than a second",other:"less than {{count}} seconds"},xSeconds:{one:"1 second",other:"{{count}} seconds"},halfAMinute:"half a minute",lessThanXMinutes:{one:"less than a minute",other:"less than {{count}} minutes"},xMinutes:{one:"1 minute",other:"{{count}} minutes"},aboutXHours:{one:"about 1 hour",other:"about {{count}} hours"},xHours:{one:"1 hour",other:"{{count}} hours"},xDays:{one:"1 day",other:"{{count}} days"},aboutXWeeks:{one:"about 1 week",other:"about {{count}} weeks"},xWeeks:{one:"1 week",other:"{{count}} weeks"},aboutXMonths:{one:"about 1 month",other:"about {{count}} months"},xMonths:{one:"1 month",other:"{{count}} months"},aboutXYears:{one:"about 1 year",other:"about {{count}} years"},xYears:{one:"1 year",other:"{{count}} years"},overXYears:{one:"over 1 year",other:"over {{count}} years"},almostXYears:{one:"almost 1 year",other:"almost {{count}} years"}},rt=(n,e,t)=>{let s;const r=st[n];return typeof r=="string"?s=r:e===1?s=r.one:s=r.other.replace("{{count}}",e.toString()),t!=null&&t.addSuffix?t.comparison&&t.comparison>0?"in "+s:s+" ago":s};function ae(n){return(e={})=>{const t=e.width?String(e.width):n.defaultWidth;return n.formats[t]||n.formats[n.defaultWidth]}}const nt={full:"EEEE, MMMM do, y",long:"MMMM do, y",medium:"MMM d, y",short:"MM/dd/yyyy"},at={full:"h:mm:ss a zzzz",long:"h:mm:ss a z",medium:"h:mm:ss a",short:"h:mm a"},it={full:"{{date}} 'at' {{time}}",long:"{{date}} 'at' {{time}}",medium:"{{date}}, {{time}}",short:"{{date}}, {{time}}"},ot={date:ae({formats:nt,defaultWidth:"full"}),time:ae({formats:at,defaultWidth:"full"}),dateTime:ae({formats:it,defaultWidth:"full"})},lt={lastWeek:"'last' eeee 'at' p",yesterday:"'yesterday at' p",today:"'today at' p",tomorrow:"'tomorrow at' p",nextWeek:"eeee 'at' p",other:"P"},ct=(n,e,t,s)=>lt[n];function G(n){return(e,t)=>{const s=t!=null&&t.context?String(t.context):"standalone";let r;if(s==="formatting"&&n.formattingValues){const i=n.defaultFormattingWidth||n.defaultWidth,o=t!=null&&t.width?String(t.width):i;r=n.formattingValues[o]||n.formattingValues[i]}else{const i=n.defaultWidth,o=t!=null&&t.width?String(t.width):n.defaultWidth;r=n.values[o]||n.values[i]}const a=n.argumentCallback?n.argumentCallback(e):e;return r[a]}}const dt={narrow:["B","A"],abbreviated:["BC","AD"],wide:["Before Christ","Anno Domini"]},ht={narrow:["1","2","3","4"],abbreviated:["Q1","Q2","Q3","Q4"],wide:["1st quarter","2nd quarter","3rd quarter","4th quarter"]},mt={narrow:["J","F","M","A","M","J","J","A","S","O","N","D"],abbreviated:["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"],wide:["January","February","March","April","May","June","July","August","September","October","November","December"]},ut={narrow:["S","M","T","W","T","F","S"],short:["Su","Mo","Tu","We","Th","Fr","Sa"],abbreviated:["Sun","Mon","Tue","Wed","Thu","Fri","Sat"],wide:["Sunday","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday"]},gt={narrow:{am:"a",pm:"p",midnight:"mi",noon:"n",morning:"morning",afternoon:"afternoon",evening:"evening",night:"night"},abbreviated:{am:"AM",pm:"PM",midnight:"midnight",noon:"noon",morning:"morning",afternoon:"afternoon",evening:"evening",night:"night"},wide:{am:"a.m.",pm:"p.m.",midnight:"midnight",noon:"noon",morning:"morning",afternoon:"afternoon",evening:"evening",night:"night"}},pt={narrow:{am:"a",pm:"p",midnight:"mi",noon:"n",morning:"in the morning",afternoon:"in the afternoon",evening:"in the evening",night:"at night"},abbreviated:{am:"AM",pm:"PM",midnight:"midnight",noon:"noon",morning:"in the morning",afternoon:"in the afternoon",evening:"in the evening",night:"at night"},wide:{am:"a.m.",pm:"p.m.",midnight:"midnight",noon:"noon",morning:"in the morning",afternoon:"in the afternoon",evening:"in the evening",night:"at night"}},ft=(n,e)=>{const t=Number(n),s=t%100;if(s>20||s<10)switch(s%10){case 1:return t+"st";case 2:return t+"nd";case 3:return t+"rd"}return t+"th"},yt={ordinalNumber:ft,era:G({values:dt,defaultWidth:"wide"}),quarter:G({values:ht,defaultWidth:"wide",argumentCallback:n=>n-1}),month:G({values:mt,defaultWidth:"wide"}),day:G({values:ut,defaultWidth:"wide"}),dayPeriod:G({values:gt,defaultWidth:"wide",formattingValues:pt,defaultFormattingWidth:"wide"})};function U(n){return(e,t={})=>{const s=t.width,r=s&&n.matchPatterns[s]||n.matchPatterns[n.defaultMatchWidth],a=e.match(r);if(!a)return null;const i=a[0],o=s&&n.parsePatterns[s]||n.parsePatterns[n.defaultParseWidth],l=Array.isArray(o)?bt(o,p=>p.test(i)):vt(o,p=>p.test(i));let c;c=n.valueCallback?n.valueCallback(l):l,c=t.valueCallback?t.valueCallback(c):c;const d=e.slice(i.length);return{value:c,rest:d}}}function vt(n,e){for(const t in n)if(Object.prototype.hasOwnProperty.call(n,t)&&e(n[t]))return t}function bt(n,e){for(let t=0;t<n.length;t++)if(e(n[t]))return t}function wt(n){return(e,t={})=>{const s=e.match(n.matchPattern);if(!s)return null;const r=s[0],a=e.match(n.parsePattern);if(!a)return null;let i=n.valueCallback?n.valueCallback(a[0]):a[0];i=t.valueCallback?t.valueCallback(i):i;const o=e.slice(r.length);return{value:i,rest:o}}}const $t=/^(\d+)(th|st|nd|rd)?/i,xt=/\d+/i,St={narrow:/^(b|a)/i,abbreviated:/^(b\.?\s?c\.?|b\.?\s?c\.?\s?e\.?|a\.?\s?d\.?|c\.?\s?e\.?)/i,wide:/^(before christ|before common era|anno domini|common era)/i},Tt={any:[/^b/i,/^(a|c)/i]},kt={narrow:/^[1234]/i,abbreviated:/^q[1234]/i,wide:/^[1234](th|st|nd|rd)? quarter/i},Lt={any:[/1/i,/2/i,/3/i,/4/i]},Ct={narrow:/^[jfmasond]/i,abbreviated:/^(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)/i,wide:/^(january|february|march|april|may|june|july|august|september|october|november|december)/i},Et={narrow:[/^j/i,/^f/i,/^m/i,/^a/i,/^m/i,/^j/i,/^j/i,/^a/i,/^s/i,/^o/i,/^n/i,/^d/i],any:[/^ja/i,/^f/i,/^mar/i,/^ap/i,/^may/i,/^jun/i,/^jul/i,/^au/i,/^s/i,/^o/i,/^n/i,/^d/i]},Pt={narrow:/^[smtwf]/i,short:/^(su|mo|tu|we|th|fr|sa)/i,abbreviated:/^(sun|mon|tue|wed|thu|fri|sat)/i,wide:/^(sunday|monday|tuesday|wednesday|thursday|friday|saturday)/i},Mt={narrow:[/^s/i,/^m/i,/^t/i,/^w/i,/^t/i,/^f/i,/^s/i],any:[/^su/i,/^m/i,/^tu/i,/^w/i,/^th/i,/^f/i,/^sa/i]},At={narrow:/^(a|p|mi|n|(in the|at) (morning|afternoon|evening|night))/i,any:/^([ap]\.?\s?m\.?|midnight|noon|(in the|at) (morning|afternoon|evening|night))/i},_t={any:{am:/^a/i,pm:/^p/i,midnight:/^mi/i,noon:/^no/i,morning:/morning/i,afternoon:/afternoon/i,evening:/evening/i,night:/night/i}},Dt={ordinalNumber:wt({matchPattern:$t,parsePattern:xt,valueCallback:n=>parseInt(n,10)}),era:U({matchPatterns:St,defaultMatchWidth:"wide",parsePatterns:Tt,defaultParseWidth:"any"}),quarter:U({matchPatterns:kt,defaultMatchWidth:"wide",parsePatterns:Lt,defaultParseWidth:"any",valueCallback:n=>n+1}),month:U({matchPatterns:Ct,defaultMatchWidth:"wide",parsePatterns:Et,defaultParseWidth:"any"}),day:U({matchPatterns:Pt,defaultMatchWidth:"wide",parsePatterns:Mt,defaultParseWidth:"any"}),dayPeriod:U({matchPatterns:At,defaultMatchWidth:"any",parsePatterns:_t,defaultParseWidth:"any"})},Pe={code:"en-US",formatDistance:rt,formatLong:ot,formatRelative:ct,localize:yt,match:Dt,options:{weekStartsOn:0,firstWeekContainsDate:1}};function Ft(n){const e=P(n);return Ie(e,tt(e))+1}function Rt(n){const e=P(n),t=+te(e)-+Be(e);return Math.round(t/Ce)+1}function Me(n,e){var d,p,m,u;const t=P(n),s=t.getFullYear(),r=X(),a=(e==null?void 0:e.firstWeekContainsDate)??((p=(d=e==null?void 0:e.locale)==null?void 0:d.options)==null?void 0:p.firstWeekContainsDate)??r.firstWeekContainsDate??((u=(m=r.locale)==null?void 0:m.options)==null?void 0:u.firstWeekContainsDate)??1,i=j(n,0);i.setFullYear(s+1,0,a),i.setHours(0,0,0,0);const o=K(i,e),l=j(n,0);l.setFullYear(s,0,a),l.setHours(0,0,0,0);const c=K(l,e);return t.getTime()>=o.getTime()?s+1:t.getTime()>=c.getTime()?s:s-1}function Ht(n,e){var o,l,c,d;const t=X(),s=(e==null?void 0:e.firstWeekContainsDate)??((l=(o=e==null?void 0:e.locale)==null?void 0:o.options)==null?void 0:l.firstWeekContainsDate)??t.firstWeekContainsDate??((d=(c=t.locale)==null?void 0:c.options)==null?void 0:d.firstWeekContainsDate)??1,r=Me(n,e),a=j(n,0);return a.setFullYear(r,0,s),a.setHours(0,0,0,0),K(a,e)}function zt(n,e){const t=P(n),s=+K(t,e)-+Ht(t,e);return Math.round(s/Ce)+1}function C(n,e){const t=n<0?"-":"",s=Math.abs(n).toString().padStart(e,"0");return t+s}const W={y(n,e){const t=n.getFullYear(),s=t>0?t:1-t;return C(e==="yy"?s%100:s,e.length)},M(n,e){const t=n.getMonth();return e==="M"?String(t+1):C(t+1,2)},d(n,e){return C(n.getDate(),e.length)},a(n,e){const t=n.getHours()/12>=1?"pm":"am";switch(e){case"a":case"aa":return t.toUpperCase();case"aaa":return t;case"aaaaa":return t[0];case"aaaa":default:return t==="am"?"a.m.":"p.m."}},h(n,e){return C(n.getHours()%12||12,e.length)},H(n,e){return C(n.getHours(),e.length)},m(n,e){return C(n.getMinutes(),e.length)},s(n,e){return C(n.getSeconds(),e.length)},S(n,e){const t=e.length,s=n.getMilliseconds(),r=Math.trunc(s*Math.pow(10,t-3));return C(r,e.length)}},q={midnight:"midnight",noon:"noon",morning:"morning",afternoon:"afternoon",evening:"evening",night:"night"},fe={G:function(n,e,t){const s=n.getFullYear()>0?1:0;switch(e){case"G":case"GG":case"GGG":return t.era(s,{width:"abbreviated"});case"GGGGG":return t.era(s,{width:"narrow"});case"GGGG":default:return t.era(s,{width:"wide"})}},y:function(n,e,t){if(e==="yo"){const s=n.getFullYear(),r=s>0?s:1-s;return t.ordinalNumber(r,{unit:"year"})}return W.y(n,e)},Y:function(n,e,t,s){const r=Me(n,s),a=r>0?r:1-r;if(e==="YY"){const i=a%100;return C(i,2)}return e==="Yo"?t.ordinalNumber(a,{unit:"year"}):C(a,e.length)},R:function(n,e){const t=Ee(n);return C(t,e.length)},u:function(n,e){const t=n.getFullYear();return C(t,e.length)},Q:function(n,e,t){const s=Math.ceil((n.getMonth()+1)/3);switch(e){case"Q":return String(s);case"QQ":return C(s,2);case"Qo":return t.ordinalNumber(s,{unit:"quarter"});case"QQQ":return t.quarter(s,{width:"abbreviated",context:"formatting"});case"QQQQQ":return t.quarter(s,{width:"narrow",context:"formatting"});case"QQQQ":default:return t.quarter(s,{width:"wide",context:"formatting"})}},q:function(n,e,t){const s=Math.ceil((n.getMonth()+1)/3);switch(e){case"q":return String(s);case"qq":return C(s,2);case"qo":return t.ordinalNumber(s,{unit:"quarter"});case"qqq":return t.quarter(s,{width:"abbreviated",context:"standalone"});case"qqqqq":return t.quarter(s,{width:"narrow",context:"standalone"});case"qqqq":default:return t.quarter(s,{width:"wide",context:"standalone"})}},M:function(n,e,t){const s=n.getMonth();switch(e){case"M":case"MM":return W.M(n,e);case"Mo":return t.ordinalNumber(s+1,{unit:"month"});case"MMM":return t.month(s,{width:"abbreviated",context:"formatting"});case"MMMMM":return t.month(s,{width:"narrow",context:"formatting"});case"MMMM":default:return t.month(s,{width:"wide",context:"formatting"})}},L:function(n,e,t){const s=n.getMonth();switch(e){case"L":return String(s+1);case"LL":return C(s+1,2);case"Lo":return t.ordinalNumber(s+1,{unit:"month"});case"LLL":return t.month(s,{width:"abbreviated",context:"standalone"});case"LLLLL":return t.month(s,{width:"narrow",context:"standalone"});case"LLLL":default:return t.month(s,{width:"wide",context:"standalone"})}},w:function(n,e,t,s){const r=zt(n,s);return e==="wo"?t.ordinalNumber(r,{unit:"week"}):C(r,e.length)},I:function(n,e,t){const s=Rt(n);return e==="Io"?t.ordinalNumber(s,{unit:"week"}):C(s,e.length)},d:function(n,e,t){return e==="do"?t.ordinalNumber(n.getDate(),{unit:"date"}):W.d(n,e)},D:function(n,e,t){const s=Ft(n);return e==="Do"?t.ordinalNumber(s,{unit:"dayOfYear"}):C(s,e.length)},E:function(n,e,t){const s=n.getDay();switch(e){case"E":case"EE":case"EEE":return t.day(s,{width:"abbreviated",context:"formatting"});case"EEEEE":return t.day(s,{width:"narrow",context:"formatting"});case"EEEEEE":return t.day(s,{width:"short",context:"formatting"});case"EEEE":default:return t.day(s,{width:"wide",context:"formatting"})}},e:function(n,e,t,s){const r=n.getDay(),a=(r-s.weekStartsOn+8)%7||7;switch(e){case"e":return String(a);case"ee":return C(a,2);case"eo":return t.ordinalNumber(a,{unit:"day"});case"eee":return t.day(r,{width:"abbreviated",context:"formatting"});case"eeeee":return t.day(r,{width:"narrow",context:"formatting"});case"eeeeee":return t.day(r,{width:"short",context:"formatting"});case"eeee":default:return t.day(r,{width:"wide",context:"formatting"})}},c:function(n,e,t,s){const r=n.getDay(),a=(r-s.weekStartsOn+8)%7||7;switch(e){case"c":return String(a);case"cc":return C(a,e.length);case"co":return t.ordinalNumber(a,{unit:"day"});case"ccc":return t.day(r,{width:"abbreviated",context:"standalone"});case"ccccc":return t.day(r,{width:"narrow",context:"standalone"});case"cccccc":return t.day(r,{width:"short",context:"standalone"});case"cccc":default:return t.day(r,{width:"wide",context:"standalone"})}},i:function(n,e,t){const s=n.getDay(),r=s===0?7:s;switch(e){case"i":return String(r);case"ii":return C(r,e.length);case"io":return t.ordinalNumber(r,{unit:"day"});case"iii":return t.day(s,{width:"abbreviated",context:"formatting"});case"iiiii":return t.day(s,{width:"narrow",context:"formatting"});case"iiiiii":return t.day(s,{width:"short",context:"formatting"});case"iiii":default:return t.day(s,{width:"wide",context:"formatting"})}},a:function(n,e,t){const r=n.getHours()/12>=1?"pm":"am";switch(e){case"a":case"aa":return t.dayPeriod(r,{width:"abbreviated",context:"formatting"});case"aaa":return t.dayPeriod(r,{width:"abbreviated",context:"formatting"}).toLowerCase();case"aaaaa":return t.dayPeriod(r,{width:"narrow",context:"formatting"});case"aaaa":default:return t.dayPeriod(r,{width:"wide",context:"formatting"})}},b:function(n,e,t){const s=n.getHours();let r;switch(s===12?r=q.noon:s===0?r=q.midnight:r=s/12>=1?"pm":"am",e){case"b":case"bb":return t.dayPeriod(r,{width:"abbreviated",context:"formatting"});case"bbb":return t.dayPeriod(r,{width:"abbreviated",context:"formatting"}).toLowerCase();case"bbbbb":return t.dayPeriod(r,{width:"narrow",context:"formatting"});case"bbbb":default:return t.dayPeriod(r,{width:"wide",context:"formatting"})}},B:function(n,e,t){const s=n.getHours();let r;switch(s>=17?r=q.evening:s>=12?r=q.afternoon:s>=4?r=q.morning:r=q.night,e){case"B":case"BB":case"BBB":return t.dayPeriod(r,{width:"abbreviated",context:"formatting"});case"BBBBB":return t.dayPeriod(r,{width:"narrow",context:"formatting"});case"BBBB":default:return t.dayPeriod(r,{width:"wide",context:"formatting"})}},h:function(n,e,t){if(e==="ho"){let s=n.getHours()%12;return s===0&&(s=12),t.ordinalNumber(s,{unit:"hour"})}return W.h(n,e)},H:function(n,e,t){return e==="Ho"?t.ordinalNumber(n.getHours(),{unit:"hour"}):W.H(n,e)},K:function(n,e,t){const s=n.getHours()%12;return e==="Ko"?t.ordinalNumber(s,{unit:"hour"}):C(s,e.length)},k:function(n,e,t){let s=n.getHours();return s===0&&(s=24),e==="ko"?t.ordinalNumber(s,{unit:"hour"}):C(s,e.length)},m:function(n,e,t){return e==="mo"?t.ordinalNumber(n.getMinutes(),{unit:"minute"}):W.m(n,e)},s:function(n,e,t){return e==="so"?t.ordinalNumber(n.getSeconds(),{unit:"second"}):W.s(n,e)},S:function(n,e){return W.S(n,e)},X:function(n,e,t){const s=n.getTimezoneOffset();if(s===0)return"Z";switch(e){case"X":return ve(s);case"XXXX":case"XX":return I(s);case"XXXXX":case"XXX":default:return I(s,":")}},x:function(n,e,t){const s=n.getTimezoneOffset();switch(e){case"x":return ve(s);case"xxxx":case"xx":return I(s);case"xxxxx":case"xxx":default:return I(s,":")}},O:function(n,e,t){const s=n.getTimezoneOffset();switch(e){case"O":case"OO":case"OOO":return"GMT"+ye(s,":");case"OOOO":default:return"GMT"+I(s,":")}},z:function(n,e,t){const s=n.getTimezoneOffset();switch(e){case"z":case"zz":case"zzz":return"GMT"+ye(s,":");case"zzzz":default:return"GMT"+I(s,":")}},t:function(n,e,t){const s=Math.trunc(n.getTime()/1e3);return C(s,e.length)},T:function(n,e,t){const s=n.getTime();return C(s,e.length)}};function ye(n,e=""){const t=n>0?"-":"+",s=Math.abs(n),r=Math.trunc(s/60),a=s%60;return a===0?t+String(r):t+String(r)+e+C(a,2)}function ve(n,e){return n%60===0?(n>0?"-":"+")+C(Math.abs(n)/60,2):I(n,e)}function I(n,e=""){const t=n>0?"-":"+",s=Math.abs(n),r=C(Math.trunc(s/60),2),a=C(s%60,2);return t+r+e+a}const be=(n,e)=>{switch(n){case"P":return e.date({width:"short"});case"PP":return e.date({width:"medium"});case"PPP":return e.date({width:"long"});case"PPPP":default:return e.date({width:"full"})}},Ae=(n,e)=>{switch(n){case"p":return e.time({width:"short"});case"pp":return e.time({width:"medium"});case"ppp":return e.time({width:"long"});case"pppp":default:return e.time({width:"full"})}},Ot=(n,e)=>{const t=n.match(/(P+)(p+)?/)||[],s=t[1],r=t[2];if(!r)return be(n,e);let a;switch(s){case"P":a=e.dateTime({width:"short"});break;case"PP":a=e.dateTime({width:"medium"});break;case"PPP":a=e.dateTime({width:"long"});break;case"PPPP":default:a=e.dateTime({width:"full"});break}return a.replace("{{date}}",be(s,e)).replace("{{time}}",Ae(r,e))},Wt={p:Ae,P:Ot},jt=/^D+$/,Nt=/^Y+$/,It=["D","DD","YY","YYYY"];function Bt(n){return jt.test(n)}function qt(n){return Nt.test(n)}function Gt(n,e,t){const s=Ut(n,e,t);if(console.warn(s),It.includes(n))throw new RangeError(s)}function Ut(n,e,t){const s=n[0]==="Y"?"years":"days of the month";return`Use \`${n.toLowerCase()}\` instead of \`${n}\` (in \`${e}\`) for formatting ${s} to the input \`${t}\`; see: https://github.com/date-fns/date-fns/blob/master/docs/unicodeTokens.md`}const Yt=/[yYQqMLwIdDecihHKkms]o|(\w)\1*|''|'(''|[^'])+('|$)|./g,Kt=/P+p+|P+|p+|''|'(''|[^'])+('|$)|./g,Xt=/^'([^]*?)'?$/,Jt=/''/g,Vt=/[a-zA-Z]/;function Qt(n,e,t){var d,p,m,u;const s=X(),r=s.locale??Pe,a=s.firstWeekContainsDate??((p=(d=s.locale)==null?void 0:d.options)==null?void 0:p.firstWeekContainsDate)??1,i=s.weekStartsOn??((u=(m=s.locale)==null?void 0:m.options)==null?void 0:u.weekStartsOn)??0,o=P(n);if(!Ue(o))throw new RangeError("Invalid time value");let l=e.match(Kt).map(h=>{const g=h[0];if(g==="p"||g==="P"){const v=Wt[g];return v(h,r.formatLong)}return h}).join("").match(Yt).map(h=>{if(h==="''")return{isToken:!1,value:"'"};const g=h[0];if(g==="'")return{isToken:!1,value:Zt(h)};if(fe[g])return{isToken:!0,value:h};if(g.match(Vt))throw new RangeError("Format string contains an unescaped latin alphabet character `"+g+"`");return{isToken:!1,value:h}});r.localize.preprocessor&&(l=r.localize.preprocessor(o,l));const c={firstWeekContainsDate:a,weekStartsOn:i,locale:r};return l.map(h=>{if(!h.isToken)return h.value;const g=h.value;(qt(g)||Bt(g))&&Gt(g,e,String(n));const v=fe[g[0]];return v(o,g,r.localize,c)}).join("")}function Zt(n){const e=n.match(Xt);return e?e[1].replace(Jt,"'"):n}function es(n,e,t){const s=X(),r=(t==null?void 0:t.locale)??s.locale??Pe,a=2520,i=ee(n,e);if(isNaN(i))throw new RangeError("Invalid time value");const o=Object.assign({},t,{addSuffix:t==null?void 0:t.addSuffix,comparison:i});let l,c;i>0?(l=P(e),c=P(n)):(l=P(n),c=P(e));const d=et(c,l),p=(se(c)-se(l))/1e3,m=Math.round((d-p)/60);let u;if(m<2)return t!=null&&t.includeSeconds?d<5?r.formatDistance("lessThanXSeconds",5,o):d<10?r.formatDistance("lessThanXSeconds",10,o):d<20?r.formatDistance("lessThanXSeconds",20,o):d<40?r.formatDistance("halfAMinute",0,o):d<60?r.formatDistance("lessThanXMinutes",1,o):r.formatDistance("xMinutes",1,o):m===0?r.formatDistance("lessThanXMinutes",1,o):r.formatDistance("xMinutes",m,o);if(m<45)return r.formatDistance("xMinutes",m,o);if(m<90)return r.formatDistance("aboutXHours",1,o);if(m<ge){const h=Math.round(m/60);return r.formatDistance("aboutXHours",h,o)}else{if(m<a)return r.formatDistance("xDays",1,o);if(m<V){const h=Math.round(m/ge);return r.formatDistance("xDays",h,o)}else if(m<V*2)return u=Math.round(m/V),r.formatDistance("aboutXMonths",u,o)}if(u=Ze(c,l),u<12){const h=Math.round(m/V);return r.formatDistance("xMonths",h,o)}else{const h=u%12,g=Math.trunc(u/12);return h<3?r.formatDistance("aboutXYears",g,o):h<9?r.formatDistance("overXYears",g,o):r.formatDistance("almostXYears",g+1,o)}}function ts(n,e){return es(n,qe(n),e)}function we(n){if(!n)return"N/A";const e=["B","KB","MB","GB"];let t=n,s=0;for(;t>=1024&&s<e.length-1;)t/=1024,s++;return`${t.toFixed(2)} ${e[s]}`}function ie(n){if(!n)return"Never";try{const e=new Date(n);return ts(e,{addSuffix:!0})}catch{return"Invalid date"}}function Q(n){if(!n)return"N/A";try{const e=new Date(n);return Qt(e,"MMM d, yyyy HH:mm:ss")}catch{return"Invalid date"}}function $e(n){if(n==null||n<0)return"No expiration";const e=Math.floor(n/3600),t=Math.floor(n%3600/60),s=n%60;return e>0?`${e}h ${t}m ${s}s`:t>0?`${t}m ${s}s`:`${s}s`}function xe(n){return`${(n*100).toFixed(1)}%`}function B(n){if(!n)return{text:"Unknown",class:"badge"};const e=n.toLowerCase();return["ft","aot","final","post","completed","finished","match finished"].some(t=>e.includes(t))?{text:"Final",class:"badge info"}:["ns","pre","scheduled","not started"].some(t=>e.includes(t))?{text:"Upcoming",class:"badge warning"}:["live","active","in progress","in play"].some(t=>e.includes(t))||/^\d/.test(e)?{text:"Live",class:"badge success"}:{text:n,class:"badge"}}function x(n,e="success"){const t=document.createElement("div");t.className=`toast ${e}`,t.textContent=n,document.body.appendChild(t),setTimeout(()=>{t.remove()},5e3)}function ss(n){try{const e=JSON.parse(n);return oe(e,0)}catch{return n.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;")}}function oe(n,e){const t="  ".repeat(e),s="  ".repeat(e+1);if(n===null)return'<span class="json-null">null</span>';if(typeof n=="boolean")return`<span class="json-boolean">${n}</span>`;if(typeof n=="number")return`<span class="json-number">${n}</span>`;if(typeof n=="string")return`<span class="json-string">"${n.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;")}"</span>`;if(Array.isArray(n)){if(n.length===0)return'<span class="json-punctuation">[]</span>';const r=`collapse-${Math.random().toString(36).substr(2,9)}`,a=n.length===1?"1 item":`${n.length} items`;let i='<span class="json-punctuation">[</span>';return i+=`<span class="json-collapse-btn" data-target="${r}" style="cursor: pointer; color: var(--text-secondary); font-size: 0.75rem; margin-left: 0.5rem;">▼ ${a}</span>`,i+=`
<div id="${r}" class="json-collapsible">`,n.forEach((o,l)=>{i+=s,i+=oe(o,e+1),l<n.length-1&&(i+='<span class="json-punctuation">,</span>'),i+=`
`}),i+=`</div>${t}<span class="json-punctuation">]</span>`,i}if(typeof n=="object"){const r=Object.keys(n);if(r.length===0)return'<span class="json-punctuation">{}</span>';const a=`collapse-${Math.random().toString(36).substr(2,9)}`,i=r.length===1?"1 property":`${r.length} properties`;let o='<span class="json-punctuation">{</span>';return o+=`<span class="json-collapse-btn" data-target="${a}" style="cursor: pointer; color: var(--text-secondary); font-size: 0.75rem; margin-left: 0.5rem;">▼ ${i}</span>`,o+=`
<div id="${a}" class="json-collapsible">`,r.forEach((l,c)=>{const d=l.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;");o+=s,o+=`<span class="json-key">"${d}"</span><span class="json-punctuation">: </span>`,o+=oe(n[l],e+1),c<r.length-1&&(o+='<span class="json-punctuation">,</span>'),o+=`
`}),o+=`</div>${t}<span class="json-punctuation">}</span>`,o}return String(n)}class rs{constructor(){f(this,"logContainer",null);f(this,"logs",[]);f(this,"maxLogs",50);this.createLogContainer()}createLogContainer(){var t,s;const e=document.createElement("div");e.id="connection-log",e.style.cssText=`
      position: fixed;
      bottom: 1rem;
      right: 1rem;
      width: 400px;
      max-height: 300px;
      background: var(--surface-color);
      border: 1px solid var(--border-color);
      border-radius: 0.5rem;
      box-shadow: var(--shadow-lg);
      z-index: 1000;
      display: none;
      flex-direction: column;
    `,e.innerHTML=`
      <div style="display: flex; justify-content: space-between; align-items: center; padding: 0.75rem; border-bottom: 1px solid var(--border-color);">
        <span style="font-weight: 600; font-size: 0.875rem;">Connection Log</span>
        <div>
          <button id="clear-log" style="padding: 0.25rem 0.5rem; font-size: 0.75rem; margin-right: 0.5rem; border: 1px solid var(--border-color); background: var(--surface-color); border-radius: 0.25rem; cursor: pointer;">Clear</button>
          <button id="close-log" style="padding: 0.25rem 0.5rem; font-size: 0.75rem; border: 1px solid var(--border-color); background: var(--surface-color); border-radius: 0.25rem; cursor: pointer;">Close</button>
        </div>
      </div>
      <div id="log-content" style="padding: 0.75rem; overflow-y: auto; flex: 1; font-family: monospace; font-size: 0.75rem;"></div>
    `,document.body.appendChild(e),this.logContainer=e,(t=document.getElementById("clear-log"))==null||t.addEventListener("click",()=>this.clear()),(s=document.getElementById("close-log"))==null||s.addEventListener("click",()=>this.hide()),this.addToggleButton()}addToggleButton(){const e=document.querySelector(".header");if(e){const t=document.createElement("button");t.textContent="📋 Log",t.style.cssText=`
        padding: 0.5rem 1rem;
        border: 1px solid var(--border-color);
        background: var(--surface-color);
        border-radius: 0.375rem;
        cursor: pointer;
        font-size: 0.875rem;
      `,t.addEventListener("click",()=>this.toggle()),e.appendChild(t)}}log(e,t="info"){const s=new Date().toLocaleTimeString(),r={info:"var(--text-secondary)",success:"var(--success-color)",error:"var(--danger-color)",warning:"var(--warning-color)"}[t],a=`[${s}] ${e}`;this.logs.push(a),this.logs.length>this.maxLogs&&this.logs.shift();const i=document.getElementById("log-content");if(i){const o=document.createElement("div");o.style.color=r,o.textContent=a,i.appendChild(o),i.scrollTop=i.scrollHeight}console.log(`[ConnectionLog] ${a}`)}clear(){this.logs=[];const e=document.getElementById("log-content");e&&(e.innerHTML="")}show(){this.logContainer&&(this.logContainer.style.display="flex")}hide(){this.logContainer&&(this.logContainer.style.display="none")}toggle(){this.logContainer&&(this.logContainer.style.display==="flex"?this.hide():this.show())}}const S=new rs;class ns{constructor(){f(this,"container",null);f(this,"intervalId",null);f(this,"lastFetchTime",null)}render(e){this.container=e,this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">System Health</h2>
          <button class="btn btn-primary" id="refresh-health" style="padding: 0.5rem 1rem; font-size: 0.875rem;">🔄 Refresh</button>
        </div>
        <div id="health-content" class="loading">Loading health status...</div>
      </div>
    `;const t=this.container.querySelector("#refresh-health");t==null||t.addEventListener("click",()=>this.manualRefresh()),S.log("Health Monitor initialized","info"),this.fetchHealthWithTimeout(),this.intervalId=setInterval(()=>this.fetchHealthWithTimeout(),1e4)}manualRefresh(){S.log("Manual refresh triggered","info"),x("Refreshing health status...","success"),this.fetchHealthWithTimeout()}stop(){this.intervalId&&(clearInterval(this.intervalId),this.intervalId=null)}async fetchHealthWithTimeout(){var t,s;const e=Date.now();S.log("Fetching health status from /api/admin/health...","info");try{const r=new Promise((l,c)=>setTimeout(()=>c(new Error("Request timeout after 5s")),5e3)),a=D.getHealth(),i=await Promise.race([a,r]),o=Date.now()-e;S.log(`Health status received in ${o}ms`,"success"),this.lastFetchTime=new Date,this.displayHealth(i)}catch(r){const a=Date.now()-e,i=r instanceof Error?r.message:"Unknown error";S.log(`Health fetch failed after ${a}ms: ${i}`,"error"),console.error("Failed to fetch health:",r);const o=(t=this.container)==null?void 0:t.querySelector("#health-content");o&&(o.innerHTML=`
          <div style="text-align: center; padding: 3rem; color: var(--danger-color);">
            <div style="font-size: 3rem; margin-bottom: 1rem;">⚠️</div>
            <div style="font-weight: 600; font-size: 1.125rem;">Failed to connect to API</div>
            <div style="color: var(--text-secondary); margin-top: 0.5rem; margin-bottom: 1rem;">
              Make sure the Vapor server is running on port 8080<br/>
              Error: ${i}
            </div>
            <button class="btn btn-primary" id="retry-health">🔄 Retry</button>
          </div>
        `,(s=o.querySelector("#retry-health"))==null||s.addEventListener("click",()=>this.manualRefresh())),x("Failed to fetch health status","error")}}displayHealth(e){var l;const t=(l=this.container)==null?void 0:l.querySelector("#health-content");if(!t)return;const s=e.status==="healthy",r=this.lastFetchTime?ie(this.lastFetchTime.toISOString()):"just now";t.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">System Health</h2>
          <span class="badge ${s?"success":"danger"}">
            ${e.status.toUpperCase()}
          </span>
        </div>
        <div class="grid grid-3">
          <div class="stat-card">
            <div class="stat-value">${e.redis.keyCount??"N/A"}</div>
            <div class="stat-label">Redis Keys</div>
          </div>
          <div class="stat-card">
            <div class="stat-value">${e.redis.memory??"N/A"}</div>
            <div class="stat-label">Memory Used</div>
          </div>
          <div class="stat-card">
            <div class="stat-value ${e.redis.connected?"success":"danger"}">${e.redis.connected?"Connected":"Disconnected"}</div>
            <div class="stat-label">Redis Status</div>
          </div>
        </div>
      </div>

      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Background Jobs</h2>
        </div>
        <table>
          <thead>
            <tr>
              <th>Job Name</th>
              <th>Schedule</th>
              <th>Last Run</th>
              <th>Status</th>
              <th>Actions</th>
            </tr>
          </thead>
          <tbody>
            ${e.jobs.map(c=>{const d=["ESPNTeamFetchJob","ScheduleUpdateJob","ESPNFetchJob","ESPNCricketJob"].includes(c.name);return`
              <tr>
                <td>${c.name}</td>
                <td>${c.schedule}</td>
                <td>${ie(c.lastRun)}</td>
                <td><span class="badge ${c.status==="ok"?"success":c.status==="stale"?"danger":"warning"}">${c.status}</span></td>
                <td>${d?`<button class="btn btn-primary trigger-job-btn" data-job="${c.name}" style="padding: 0.25rem 0.75rem; font-size: 0.8rem;">Run Now</button>`:""}</td>
              </tr>`}).join("")}
          </tbody>
        </table>
      </div>

      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Actions</h2>
        </div>
        <div style="display: flex; gap: 1rem; flex-wrap: wrap;">
          <button class="btn btn-primary" id="force-refresh">Force Refresh All Schedules</button>
          <button class="btn btn-primary" id="refresh-schedules">Clear Schedule Cache</button>
          <button class="btn btn-danger" id="clear-cache">Clear All Cache</button>
        </div>
      </div>

      <div style="display: flex; justify-content: space-between; align-items: center; padding: 1rem; background: var(--bg-color); border-radius: 0.375rem; font-size: 0.875rem; color: var(--text-secondary);">
        <span>Last updated: ${r}</span>
        <span>Server time: ${ie(e.timestamp)}</span>
      </div>
    `;const a=t.querySelector("#force-refresh");a==null||a.addEventListener("click",()=>this.forceRefresh(a));const i=t.querySelector("#refresh-schedules");i==null||i.addEventListener("click",()=>this.refreshSchedules());const o=t.querySelector("#clear-cache");o==null||o.addEventListener("click",()=>this.clearCache()),t.querySelectorAll(".trigger-job-btn").forEach(c=>{c.addEventListener("click",d=>{const p=d.target.dataset.job;p&&this.triggerJob(p,d.target)})})}async forceRefresh(e){const t=e.textContent;e.disabled=!0,e.textContent="Refreshing...";try{const s=await D.forceRefresh(),r=Object.entries(s.gamesLoaded).filter(([,a])=>a>0).map(([a,i])=>`${a}: ${i}`).join(", ");x(`${s.message}${r?` (${r})`:""}`,"success"),this.fetchHealthWithTimeout()}catch{x("Failed to force refresh schedules","error")}finally{e.disabled=!1,e.textContent=t}}async refreshSchedules(){try{const e=await D.refreshSchedules();x(e.message,"success"),this.fetchHealthWithTimeout()}catch{x("Failed to refresh schedules","error")}}async triggerJob(e,t){const s=t.textContent;t.disabled=!0,t.textContent="Running...";try{const r=await D.triggerJob(e);x(r.message,r.success?"success":"error"),this.fetchHealthWithTimeout()}catch{x(`Failed to trigger ${e}`,"error")}finally{t.disabled=!1,t.textContent=s}}async clearCache(){if(confirm("Are you sure you want to clear ALL cache? This will delete all Redis keys."))try{const e=await D.clearAllCache();x(e.message,"success"),this.fetchHealthWithTimeout()}catch{x("Failed to clear cache","error")}}}class as{constructor(){f(this,"container",null);f(this,"wsManager");f(this,"connectionStatus",null);f(this,"useWebSocket",!0);f(this,"refreshInterval",null);this.wsManager=new We,this.connectionStatus=document.getElementById("connection-status")}render(e){var t,s;this.container=e,S.log("Live Games initialized","info"),this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Live Games</h2>
          <div style="display: flex; gap: 0.5rem; align-items: center;">
            <button class="btn btn-primary" id="refresh-live" style="padding: 0.5rem 1rem; font-size: 0.875rem;">Refresh</button>
            <button class="btn btn-secondary" id="toggle-mode" style="padding: 0.5rem 1rem; font-size: 0.875rem;">Mode</button>
            <span class="badge info" id="ws-status">Loading...</span>
          </div>
        </div>
        <div id="live-games-content" style="text-align: center; padding: 3rem; color: var(--text-secondary);">
          <div class="loading">Loading live games...</div>
        </div>
      </div>
    `,(t=this.container.querySelector("#refresh-live"))==null||t.addEventListener("click",()=>this.manualRefresh()),(s=this.container.querySelector("#toggle-mode"))==null||s.addEventListener("click",()=>this.toggleMode()),this.fetchLiveGames(),this.refreshInterval=setInterval(()=>this.fetchLiveGames(),1e4)}toggleMode(){this.useWebSocket=!this.useWebSocket,this.useWebSocket?(S.log("Switching to WebSocket mode","info"),x("Using WebSocket for live updates","success"),this.refreshInterval&&(clearInterval(this.refreshInterval),this.refreshInterval=null),this.wsManager.connect(e=>this.handleLiveData(e),e=>this.updateConnectionStatus(e))):(S.log("Switching to polling mode","info"),x("Using API polling (10s refresh)","success"),this.wsManager.disconnect(),this.refreshInterval||(this.refreshInterval=setInterval(()=>this.fetchLiveGames(),1e4)),this.fetchLiveGames())}async manualRefresh(){S.log("Manual refresh triggered","info"),x("Refreshing live games...","success"),await this.fetchLiveGames()}async fetchLiveGames(){var t,s;S.log("Fetching live games...","info");const e=Date.now();try{const r=new Promise((d,p)=>setTimeout(()=>p(new Error("Request timed out after 10s")),1e4)),a=fetch("/api/admin/live-espn").then(async d=>{if(!d.ok)throw new Error(`HTTP ${d.status}`);return d.json()}),i=await Promise.race([a,r]),o=Date.now()-e;S.log(`All games fetched in ${o}ms`,"success");const l=(d=[])=>d.filter(p=>{const m=p.strStatus||"";return m==="in"||/^(Q[1-4]|OT|Half|P[1-3])/.test(m)}),c={nba:i.nba?{events:l(i.nba.events)}:void 0,nfl:i.nfl?{events:l(i.nfl.events)}:void 0,nhl:i.nhl?{events:l(i.nhl.events)}:void 0,mlb:i.mlb?{events:l(i.mlb.events)}:void 0,soccer:i.soccer?{events:l(i.soccer.events)}:void 0,golf:i.golf?{events:l(i.golf.events)}:void 0,tennis:i.tennis?{events:l(i.tennis.events)}:void 0,racing:i.racing?{events:l(i.racing.events)}:void 0,motorsport:i.motorsport?{events:l(i.motorsport.events)}:void 0,cricket:i.cricket?{events:l(i.cricket.events)}:void 0};this.handleLiveData(c,i)}catch(r){const a=Date.now()-e,i=r instanceof Error?r.message:"Unknown error";S.log(`Failed to fetch live games after ${a}ms: ${i}`,"error");const o=(t=this.container)==null?void 0:t.querySelector("#live-games-content");o&&(o.innerHTML=`
          <div style="text-align: center; padding: 3rem;">
            <div style="font-size: 2rem; margin-bottom: 1rem; color: var(--danger-color);">Failed to load</div>
            <div style="color: var(--text-secondary); margin-bottom: 1rem;">${i}</div>
            <button class="btn btn-primary" id="retry-live">Retry</button>
          </div>
        `,(s=o.querySelector("#retry-live"))==null||s.addEventListener("click",()=>this.manualRefresh()))}}stop(){this.wsManager.disconnect(),this.updateConnectionStatus(!1),this.refreshInterval&&(clearInterval(this.refreshInterval),this.refreshInterval=null)}updateConnectionStatus(e){var s;this.connectionStatus&&(this.connectionStatus.className=`status-indicator ${e?"connected":"disconnected"}`);const t=(s=this.container)==null?void 0:s.querySelector("#ws-status");t&&(t.className=e?"badge success":"badge warning",t.textContent=e?"Connected":"Disconnected")}handleLiveData(e,t){var l,c;if(!this.container)return;const s=[{name:"NBA",data:e.nba,allData:t==null?void 0:t.nba,color:"#1d428a"},{name:"NFL",data:e.nfl,allData:t==null?void 0:t.nfl,color:"#013369"},{name:"NHL",data:e.nhl,allData:t==null?void 0:t.nhl,color:"#000000"},{name:"MLB",data:e.mlb,allData:t==null?void 0:t.mlb,color:"#002d72"},{name:"Soccer",data:e.soccer,allData:t==null?void 0:t.soccer,color:"#00a650"},{name:"Golf",data:e.golf,allData:t==null?void 0:t.golf,color:"#2ca58d"},{name:"Tennis",data:e.tennis,allData:t==null?void 0:t.tennis,color:"#c8b900"},{name:"Formula 1",data:e.racing,allData:t==null?void 0:t.racing,color:"#e10600"},{name:"NASCAR / IndyCar / IMSA / WEC",data:e.motorsport,allData:t==null?void 0:t.motorsport,color:"#ffd659"},{name:"Cricket",data:e.cricket,allData:t==null?void 0:t.cricket,color:"#1b7a3e"}],r=s.reduce((d,p)=>{var m,u;return d+(((u=(m=p.data)==null?void 0:m.events)==null?void 0:u.length)||0)},0),a=s.reduce((d,p)=>{var m,u;return d+(((u=(m=p.allData)==null?void 0:m.events)==null?void 0:u.length)||0)},0);S.log(`Displaying ${r} live games (${a} total)`,r>0?"success":"info");const i=(l=this.container)==null?void 0:l.querySelector("#live-games-content"),o=(c=this.container)==null?void 0:c.querySelector("#ws-status");if(o&&(o.className=`badge ${r>0?"success":"info"}`,o.textContent=`${r} Live${a>0?` / ${a} Total`:""}`),i){const d=s.filter(m=>{var u,h,g,v;return(((h=(u=m.allData)==null?void 0:u.events)==null?void 0:h.length)||0)>0||(((v=(g=m.data)==null?void 0:g.events)==null?void 0:v.length)||0)>0}).map(m=>{var g,v,E,T;const u=((v=(g=m.data)==null?void 0:g.events)==null?void 0:v.length)||0,h=((T=(E=m.allData)==null?void 0:E.events)==null?void 0:T.length)||0;return`<div style="display: flex; justify-content: space-between; align-items: center; padding: 0.5rem 0; border-bottom: 1px solid var(--border-color);">
            <div style="display: flex; align-items: center; gap: 0.5rem;">
              <span style="width: 4px; height: 24px; background: ${m.color}; border-radius: 2px;"></span>
              <span style="font-weight: 500;">${m.name}</span>
            </div>
            <div style="display: flex; gap: 0.5rem;">
              ${u>0?`<span class="badge success">${u} Live</span>`:""}
              <span class="badge info">${h} Games</span>
            </div>
          </div>`}).join(""),p=r>0?s.map(m=>this.renderSportSection(m.name,m.data,m.color)).join(""):"";i.innerHTML=`
        ${d?`
          <div style="margin-bottom: 1.5rem;">
            <h3 style="font-size: 1rem; font-weight: 600; margin-bottom: 0.75rem; color: var(--text-secondary);">Live Scoreboard Summary</h3>
            ${d}
          </div>
        `:""}

        ${p||`
          <div style="text-align: center; padding: 2rem; color: var(--text-secondary);">
            <div style="font-weight: 600; margin-bottom: 0.5rem;">No live games at the moment</div>
            <div style="font-size: 0.875rem;">Auto-refreshing every 10 seconds</div>
          </div>
        `}
      `,i.querySelectorAll("[data-tournament-id]").forEach(m=>{m.addEventListener("click",u=>{if(u.target.closest("button, a"))return;const h=m.querySelector(".tournament-collapsed"),g=m.querySelector(".tournament-expanded");h&&g&&(h.classList.toggle("hidden"),g.classList.toggle("hidden"))})})}}renderSportSection(e,t,s){return!t||!t.events||t.events.length===0?"":`
      <div class="card">
        <div class="card-header" style="border-left: 4px solid ${s};">
          <h3 class="card-title">${e}</h3>
          <span class="badge info">${t.events.length} Games</span>
        </div>
        <div style="display: grid; gap: 1rem;">
          ${t.events.map(r=>this.renderGame(r,e)).join("")}
        </div>
      </div>
    `}renderGame(e,t){return t==="Golf"||t==="Tennis"||t==="Formula 1"||t.startsWith("NASCAR")?this.renderTournamentGame(e):this.renderTeamGame(e,t==="Cricket")}renderTeamGame(e,t=!1){const s=B(e.strStatus),r=t?"–":"0",a=e.intHomeScore||r,i=e.intAwayScore||r,o=t?"0.95rem":"1.25rem";return`
      <div style="border: 1px solid var(--border-color); border-radius: 0.375rem; padding: 1rem;">
        <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 0.5rem;">
          <span class="${s.class}">${s.text}</span>
          <span style="font-size: 0.875rem; color: var(--text-secondary);">${e.strProgress||""}</span>
        </div>

        <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 0.5rem;">
          <div style="display: flex; align-items: center; gap: 0.5rem; flex: 1;">
            ${e.strHomeTeamBadge?`<img src="${e.strHomeTeamBadge}" alt="${e.strHomeTeam}" style="width: 24px; height: 24px;">`:""}
            <span style="font-weight: 500;">${e.strHomeTeam}</span>
          </div>
          <span style="font-size: ${o}; font-weight: 700;">${a}</span>
        </div>

        <div style="display: flex; justify-content: space-between; align-items: center;">
          <div style="display: flex; align-items: center; gap: 0.5rem; flex: 1;">
            ${e.strAwayTeamBadge?`<img src="${e.strAwayTeamBadge}" alt="${e.strAwayTeam}" style="width: 24px; height: 24px;">`:""}
            <span style="font-weight: 500;">${e.strAwayTeam}</span>
          </div>
          <span style="font-size: ${o}; font-weight: 700;">${i}</span>
        </div>
        ${e.aggregateScore||e.legDisplay?`
        <div style="margin-top: 0.5rem; font-size: 0.75rem; color: var(--text-secondary);">
          ${[e.legDisplay,e.aggregateScore].filter(Boolean).join(" · ")}
        </div>`:""}
        ${t&&e.lastPlay?`
        <div style="margin-top: 0.5rem; font-size: 0.75rem; color: var(--text-secondary);">${e.lastPlay}</div>`:""}
      </div>
    `}renderTournamentGame(e){const t=B(e.strStatus),s=e.idEvent||Math.random().toString(36).slice(2),r=(e.lastPlay||"").split(`
`).filter(p=>p.includes("|")).map((p,m)=>{const u=p.split("|"),h=u[0]||"TBD",g=u[1]||"--",v=u[2]?u[2].split(","):[];return{position:m+1,name:h,score:g,rounds:v}}),a=r.some(p=>p.rounds.length>0),i=Math.max(0,...r.map(p=>p.rounds.length)),o=r.length>0?r.slice(0,5).map(p=>`
          <div style="display: flex; justify-content: space-between; align-items: center; padding: 0.25rem 0; ${p.position===1?"font-weight: 600;":"color: var(--text-secondary);"}">
            <div style="display: flex; align-items: center; gap: 0.5rem;">
              <span style="width: 1.5rem; text-align: right; font-size: 0.8rem; color: var(--text-secondary);">${p.position}</span>
              <span>${p.name}</span>
            </div>
            <span style="font-weight: 500;">${p.score}</span>
          </div>
        `).join(""):`<div style="display: flex; justify-content: space-between; align-items: center; padding: 0.25rem 0;">
            <span>${e.strAwayTeam}</span>
            <span style="font-weight: 600;">${e.intAwayScore||"--"}</span>
         </div>`,l=a?Array.from({length:i},(p,m)=>`<span style="width: 2.5rem; text-align: right; font-size: 0.75rem;">R${m+1}</span>`).join(""):"",c=r.map(p=>{const m=a?Array.from({length:i},(u,h)=>`<span style="width: 2.5rem; text-align: right; font-size: 0.8rem; color: var(--text-secondary);">${p.rounds[h]||"-"}</span>`).join(""):"";return`
        <div style="display: flex; align-items: center; gap: 0.5rem; padding: 0.25rem 0; ${p.position===1?"font-weight: 600;":"color: var(--text-secondary);"}">
          <span style="width: 1.5rem; text-align: right; font-size: 0.8rem; color: var(--text-secondary);">${p.position}</span>
          <span style="flex: 1;">${p.name}</span>
          <span style="width: 3rem; text-align: right; font-weight: 500;">${p.score}</span>
          ${m}
        </div>
      `}).join(""),d=r.length>5;return`
      <div style="border: 1px solid var(--border-color); border-radius: 0.375rem; padding: 1rem; cursor: ${d?"pointer":"default"};" data-tournament-id="${s}">
        <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 0.5rem;">
          <span style="font-weight: 600; font-size: 1rem;">${e.strHomeTeam}</span>
          <div style="display: flex; align-items: center; gap: 0.5rem;">
            ${d?'<span style="font-size: 0.75rem; color: var(--text-secondary);">Click to expand</span>':""}
            <span class="${t.class}">${t.text}</span>
          </div>
        </div>
        ${e.strProgress?`<div style="font-size: 0.8rem; color: var(--text-secondary); margin-bottom: 0.5rem;">${e.strProgress}</div>`:""}
        <div class="tournament-collapsed" style="border-top: 1px solid var(--border-color); padding-top: 0.5rem;">
          ${o}
        </div>
        <div class="tournament-expanded hidden" style="border-top: 1px solid var(--border-color); padding-top: 0.5rem;">
          ${a?`
            <div style="display: flex; align-items: center; gap: 0.5rem; padding: 0.25rem 0; font-size: 0.75rem; color: var(--text-secondary); border-bottom: 1px solid var(--border-color); margin-bottom: 0.25rem;">
              <span style="width: 1.5rem; text-align: right;">Pos</span>
              <span style="flex: 1;">Player</span>
              <span style="width: 3rem; text-align: right;">Score</span>
              ${l}
            </div>
          `:""}
          ${c}
        </div>
      </div>
    `}}const is=["espn","fifa","mlb-statsapi","nhl-apiweb","nba-cdn"];class os{constructor(){f(this,"container",null);f(this,"refreshInterval",null);f(this,"liveGames",[])}render(e){var t,s;this.container=e,this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Live Sources</h2>
          <div style="display: flex; gap: 0.5rem; align-items: center;">
            <button class="btn btn-secondary" id="ls-reset" style="padding: 0.5rem 1rem; font-size: 0.875rem;">Reset Stats</button>
            <button class="btn btn-primary" id="ls-refresh" style="padding: 0.5rem 1rem; font-size: 0.875rem;">Refresh</button>
          </div>
        </div>
        <p style="color: var(--text-secondary); margin-bottom: 1rem;">
          Every source configured for a league is polled each tick; the copy furthest along in game time wins.
          A <em>win</em> is a score change a source reported before any other; <em>lag</em> is how long a source took to catch up
          to one it didn't report first (resolution is the tick interval).
        </p>
        <div id="ls-content"><div class="loading">Loading...</div></div>
      </div>
    `,(t=this.container.querySelector("#ls-refresh"))==null||t.addEventListener("click",()=>this.load()),(s=this.container.querySelector("#ls-reset"))==null||s.addEventListener("click",()=>this.resetStats()),this.load(),this.refreshInterval=setInterval(()=>this.load(),1e4)}stop(){this.refreshInterval&&(clearInterval(this.refreshInterval),this.refreshInterval=null)}async load(){var e;try{const[t,s]=await Promise.all([this.request("/api/admin/live-sources"),this.request("/api/admin/live-espn")]);this.liveGames=Object.values(s).flatMap(r=>(r==null?void 0:r.events)??[]).filter(r=>r.strStatus==="in"&&!!r.idEvent),this.renderContent(t)}catch(t){const s=(e=this.container)==null?void 0:e.querySelector("#ls-content");s&&(s.innerHTML=`<div class="badge error">${this.escapeHtml(t instanceof Error?t.message:"Failed to load")}</div>`)}}renderContent(e){var m,u;const t=(m=this.container)==null?void 0:m.querySelector("#ls-content");if(!t)return;const s=h=>{const g=this.liveGames.find(v=>v.idEvent===h);return g?`${g.strAwayTeam} @ ${g.strHomeTeam}`:h},r=h=>`${h.toFixed(1)}s`,a=e.sources.length?e.sources.map(h=>`
          <tr>
            <td style="font-family: monospace;">${this.escapeHtml(h.name)}</td>
            <td>${h.wins}</td>
            <td>${h.follows}</td>
            <td>${r(h.averageLagSeconds)}</td>
            <td>${r(h.maxLagSeconds)}</td>
            <td>${h.behind}</td>
          </tr>`).join(""):'<tr><td colspan="6" style="color: var(--text-secondary);">No contested score changes yet.</td></tr>',i=Object.entries(e.configured),o=i.length?i.map(([h,g])=>`${this.escapeHtml(h)}: ${g.map(v=>this.escapeHtml(v)).join(" + ")}`).join(" · "):"ESPN only (no LIVE_SOURCE_* overrides set)",l=Object.entries(e.forced).map(([h,g])=>`
        <tr>
          <td>${this.escapeHtml(s(h))} <span style="color: var(--text-secondary); font-family: monospace;">${this.escapeHtml(h)}</span></td>
          <td style="font-family: monospace;">${this.escapeHtml(g)}</td>
          <td><button class="btn btn-secondary ls-unpin" data-event="${this.escapeHtml(h)}" style="padding: 0.25rem 0.75rem; font-size: 0.8rem;">Unpin</button></td>
        </tr>`).join(""),c=this.liveGames.map(h=>`<option value="${this.escapeHtml(h.idEvent??"")}">${this.escapeHtml(`${h.strAwayTeam} @ ${h.strHomeTeam}`)}</option>`).join(""),d=is.map(h=>`<option value="${h}">${h}</option>`).join(""),p=e.recent.length?e.recent.map(h=>`
          <tr>
            <td>${this.escapeHtml(s(h.eventID))}</td>
            <td>${this.escapeHtml(h.score)}</td>
            <td style="font-family: monospace;">${this.escapeHtml(h.first)}</td>
            <td>${Object.entries(h.followers).map(([g,v])=>`${this.escapeHtml(g)} +${r(v)}`).join(", ")}</td>
            <td>${this.escapeHtml(new Date(h.at).toLocaleTimeString())}</td>
          </tr>`).join(""):'<tr><td colspan="5" style="color: var(--text-secondary);">None yet — needs two sources covering the same live game.</td></tr>';t.innerHTML=`
      <p style="margin-bottom: 1rem;">
        Tick: <strong>${e.tickIntervalSeconds}s</strong>
        · Since: <strong>${e.since?this.escapeHtml(new Date(e.since).toLocaleString()):"—"}</strong>
        · Sources: ${o}
      </p>
      <h3 style="margin: 1rem 0 0.5rem;">Sources</h3>
      <table>
        <thead><tr><th>Source</th><th>Wins</th><th>Follows</th><th>Avg lag</th><th>Max lag</th><th>Behind (dropped)</th></tr></thead>
        <tbody>${a}</tbody>
      </table>

      <h3 style="margin: 1.5rem 0 0.5rem;">Pinned games</h3>
      <div style="display: flex; gap: 0.5rem; align-items: center; margin-bottom: 0.75rem;">
        <select id="ls-game" style="padding: 0.45rem 0.75rem; border-radius: 0.375rem; border: 1px solid var(--border-color); background: var(--bg-color); color: var(--text-color);">
          ${c||'<option value="">No live games</option>'}
        </select>
        <select id="ls-source" style="padding: 0.45rem 0.75rem; border-radius: 0.375rem; border: 1px solid var(--border-color); background: var(--bg-color); color: var(--text-color);">
          ${d}
        </select>
        <button class="btn btn-primary" id="ls-pin" style="padding: 0.5rem 1rem; font-size: 0.875rem;" ${c?"":"disabled"}>Pin</button>
      </div>
      ${l?`<table><thead><tr><th>Game</th><th>Source</th><th></th></tr></thead><tbody>${l}</tbody></table>`:'<p style="color: var(--text-secondary);">No pins. A pinned game takes only that source, ahead or behind.</p>'}

      <h3 style="margin: 1.5rem 0 0.5rem;">Recent contested changes</h3>
      <table>
        <thead><tr><th>Game</th><th>Score</th><th>First</th><th>Followers</th><th>At</th></tr></thead>
        <tbody>${p}</tbody>
      </table>
    `,(u=t.querySelector("#ls-pin"))==null||u.addEventListener("click",()=>this.pin()),t.querySelectorAll(".ls-unpin").forEach(h=>{h.addEventListener("click",()=>{const g=h.dataset.event;g&&this.unpin(g)})})}async pin(){var s,r,a,i;const e=(r=(s=this.container)==null?void 0:s.querySelector("#ls-game"))==null?void 0:r.value,t=(i=(a=this.container)==null?void 0:a.querySelector("#ls-source"))==null?void 0:i.value;if(!(!e||!t))try{await this.request("/api/admin/live-sources/forced",{method:"PUT",body:JSON.stringify({eventID:e,source:t})}),x(`Pinned to ${t}`,"success"),this.load()}catch(o){x(o instanceof Error?o.message:"Pin failed","error")}}async unpin(e){try{await this.request(`/api/admin/live-sources/forced/${encodeURIComponent(e)}`,{method:"DELETE"}),x("Unpinned","success"),this.load()}catch(t){x(t instanceof Error?t.message:"Unpin failed","error")}}async resetStats(){try{await this.request("/api/admin/live-sources/stats",{method:"DELETE"},!1),x("Stats reset","success"),this.load()}catch(e){x(e instanceof Error?e.message:"Reset failed","error")}}async request(e,t,s=!0){const r=await fetch(e,{...t,headers:{"Content-Type":"application/json",...t==null?void 0:t.headers}});if(!r.ok)throw new Error(`HTTP ${r.status}`);return s?r.json():void 0}escapeHtml(e){return e.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;")}}var w=(n=>(n[n.English_Premier_League=4328]="English_Premier_League",n[n.English_League_Championship=4329]="English_League_Championship",n[n.German_Bundesliga=4331]="German_Bundesliga",n[n.Serie_A=4332]="Serie_A",n[n.Ligue_1=4334]="Ligue_1",n[n.La_Liga=4335]="La_Liga",n[n.Eredivisie=4337]="Eredivisie",n[n.MLS=4346]="MLS",n[n.Liga_MX=4350]="Liga_MX",n[n.A_League=4356]="A_League",n[n.FIFA_World_Cup=4429]="FIFA_World_Cup",n[n.UEFA_Champions_League=4480]="UEFA_Champions_League",n[n.UEFA_Europa_League=4481]="UEFA_Europa_League",n[n.FA_Cup=4482]="FA_Cup",n[n.Copa_del_Rey=4483]="Copa_del_Rey",n[n.Coupe_De_France=4484]="Coupe_De_France",n[n.DFB_Pokal=4485]="DFB_Pokal",n[n.UEFA_Nations_League=4490]="UEFA_Nations_League",n[n.Copa_America=4499]="Copa_America",n[n.UEFA_Conference_League=5071]="UEFA_Conference_League",n[n.Womens_World_Cup=4565]="Womens_World_Cup",n[n.NFL=4391]="NFL",n[n.NBA=4387]="NBA",n[n.NHL=4380]="NHL",n[n.MLB=4424]="MLB",n[n.PGA=4425]="PGA",n[n.ATP=4464]="ATP",n[n.WTA=4517]="WTA",n[n.Formula1=4370]="Formula1",n[n.NASCARCup=4393]="NASCARCup",n[n.IndyCar=4373]="IndyCar",n[n.IMSA=4488]="IMSA",n[n.WEC=4413]="WEC",n[n.CricketTests=4844]="CricketTests",n[n.CricketODIs=4801]="CricketODIs",n[n.CricketT20Is=4979]="CricketT20Is",n[n.WomensCricketInternationals=8201]="WomensCricketInternationals",n[n.IPL=4460]="IPL",n[n.BigBash=4461]="BigBash",n[n.PSL=5067]="PSL",n[n.SA20=5532]="SA20",n[n.TheHundred=5177]="TheHundred",n[n.CPL=5176]="CPL",n[n.MLC=5401]="MLC",n[n.ILT20=5490]="ILT20",n[n.WBBL=8202]="WBBL",n[n.TheHundredWomen=5668]="TheHundredWomen",n[n.SheffieldShield=5530]="SheffieldShield",n[n.CountyChampionship=4458]="CountyChampionship",n))(w||{});const Se=new Set([4844,4801,4979,8201,4460,4461,5067,5532,5177,5176,5401,5490,8202,5668,5530,4458]),Y={4328:"English Premier League",4329:"English Championship",4331:"Bundesliga",4332:"Serie A",4334:"Ligue 1",4335:"La Liga",4337:"Eredivisie",4346:"MLS",4350:"Liga MX",4356:"A-League",4429:"FIFA World Cup",4480:"UEFA Champions League",4481:"UEFA Europa League",4482:"FA Cup",4483:"Copa Del Rey",4484:"Coupe De France",4485:"DFB Pokal",4490:"UEFA Nations League",4499:"Copa America",5071:"UEFA Conference League",4391:"NFL",4424:"MLB",4380:"NHL",4387:"NBA",4565:"FIFA Women's World Cup",4425:"PGA Tour",4464:"ATP Tour",4517:"WTA Tour",4370:"Formula 1",4393:"NASCAR Cup Series",4373:"IndyCar Series",4488:"IMSA WeatherTech",4413:"FIA WEC",4844:"Test Cricket",4801:"One-Day Internationals",4979:"T20 Internationals",8201:"Women's Internationals",4460:"Indian Premier League",4461:"Big Bash League",5067:"Pakistan Super League",5532:"SA20",5177:"The Hundred",5176:"Caribbean Premier League",5401:"Major League Cricket",5490:"ILT20",8202:"Women's Big Bash League",5668:"The Hundred (Women)",5530:"Sheffield Shield",4458:"County Championship"};class ls{constructor(){f(this,"container",null);f(this,"leagueStats",new Map);f(this,"scheduleData",null);f(this,"currentFilter","all");f(this,"selectedLeague",null);f(this,"isLoading",!1);f(this,"selectedSeason","all");f(this,"selectedTeam","all");f(this,"expandedRaceSessions",new Set)}async render(e){this.container=e,S.log("League Explorer initialized","info"),this.showLoadingState(),await this.loadData()}showLoadingState(){this.container&&(this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">League Explorer</h2>
        </div>
        <div style="text-align: center; padding: 3rem; color: var(--text-secondary);">
          <div style="font-size: 2rem; margin-bottom: 1rem; animation: pulse 1.5s infinite;">Loading schedules...</div>
          <div style="font-size: 0.875rem;">Fetching data from server</div>
        </div>
      </div>
    `)}async loadData(){if(!this.isLoading){this.isLoading=!0,S.log("Fetching schedules from /v2025/schedules...","info");try{const e=Date.now(),t=new Promise((r,a)=>setTimeout(()=>a(new Error("Request timed out after 15s")),15e3));this.scheduleData=await Promise.race([D.getSchedules(),t]);const s=Date.now()-e;S.log(`Schedules loaded in ${s}ms`,"success"),this.computeAllStats(),this.displayAllLeagues()}catch(e){const t=e instanceof Error?e.message:"Unknown error";S.log(`Failed to fetch schedules: ${t}`,"error"),this.showErrorState(t)}finally{this.isLoading=!1}}}showErrorState(e){var t;this.container&&(this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">League Explorer</h2>
        </div>
        <div style="text-align: center; padding: 3rem;">
          <div style="font-size: 2rem; margin-bottom: 1rem; color: var(--danger-color);">Failed to load</div>
          <div style="color: var(--text-secondary); margin-bottom: 1.5rem;">${e}</div>
          <button class="btn btn-primary" id="retry-btn">Retry</button>
        </div>
      </div>
    `,(t=this.container.querySelector("#retry-btn"))==null||t.addEventListener("click",()=>{this.showLoadingState(),this.loadData()}))}stop(){}computeAllStats(){if(this.leagueStats.clear(),!this.scheduleData)return;const e=(s,r)=>{const a=new Set,i=this.isIndividualSport(r);let o=0,l=0,c=0;for(const d of s){if(i){if(d.strHomeTeam&&d.strHomeTeam!=="TBD"){const m=r===w.Formula1?this.extractGPName(d.strHomeTeam):d.strHomeTeam;a.add(m)}}else d.strHomeTeam&&a.add(d.strHomeTeam),d.strAwayTeam&&a.add(d.strAwayTeam);const p=(d.strStatus||"").toLowerCase();["ft","aot","final","final/ot","post","completed","finished","match finished","ap"].includes(p)?l++:["ns","pre","","scheduled","not started"].includes(p)?c++:o++}this.leagueStats.set(r,{league:Y[r]||"Unknown",leagueId:r,sport:this.getSportForLeague(r),totalGames:s.length,liveGames:o,completedGames:l,upcomingGames:c,teams:Array.from(a).sort()})};if(this.scheduleData.nba&&e(this.scheduleData.nba.events,w.NBA),this.scheduleData.nfl&&e(this.scheduleData.nfl.events,w.NFL),this.scheduleData.nhl&&e(this.scheduleData.nhl.events,w.NHL),this.scheduleData.mlb&&e(this.scheduleData.mlb.events,w.MLB),this.scheduleData.golf&&e(this.scheduleData.golf.events,w.PGA),this.scheduleData.racing&&e(this.scheduleData.racing.events,w.Formula1),this.scheduleData.motorsport)for(const s of[w.NASCARCup,w.IndyCar,w.IMSA,w.WEC]){const r=this.scheduleData.motorsport.events.filter(a=>a.idLeague===String(s));r.length&&e(r,s)}const t=s=>{const r=new Map;for(const a of s){const i=parseInt(a.idLeague||"0");if(!i)continue;const o=r.get(i)||[];o.push(a),r.set(i,o)}return r};if(this.scheduleData.soccer){const s=t(this.scheduleData.soccer.events);for(const[r,a]of s){const i=r;Y[i]&&e(a,i)}}if(this.scheduleData.tennis){const s=t(this.scheduleData.tennis.events);for(const[r,a]of s){const i=r;Y[i]&&e(a,i)}}if(this.scheduleData.cricket){const s=t(this.scheduleData.cricket.events);for(const[r,a]of s){const i=r;Y[i]&&e(a,i)}}S.log(`Computed stats for ${this.leagueStats.size} leagues`,"success")}displayAllLeagues(){var s,r,a;if(!this.container)return;const e=this.leagueStats.size,t=Array.from(this.leagueStats.values()).reduce((i,o)=>i+o.totalGames,0);this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">League Explorer</h2>
          <div style="display: flex; gap: 0.5rem; align-items: center;">
            ${this.selectedLeague?'<button class="btn btn-secondary" id="back-to-leagues" style="padding: 0.5rem 1rem; font-size: 0.875rem;">← Back</button>':""}
            <button class="btn btn-primary" id="refresh-leagues" style="padding: 0.5rem 1rem; font-size: 0.875rem;">Refresh</button>
            <span class="badge info">${e} Leagues</span>
            <span class="badge success">${t.toLocaleString()} Games</span>
          </div>
        </div>

        <div id="main-content">
          ${this.selectedLeague?this.renderLeagueDetail(this.selectedLeague):this.renderLeagueGrid()}
        </div>
      </div>
    `,(s=this.container.querySelector("#refresh-leagues"))==null||s.addEventListener("click",()=>{x("Refreshing leagues...","success"),this.leagueStats.clear(),this.showLoadingState(),this.loadData()}),this.selectedLeague?((r=this.container.querySelector("#back-to-leagues"))==null||r.addEventListener("click",()=>{this.selectedLeague=null,this.selectedSeason="all",this.selectedTeam="all",this.expandedRaceSessions.clear(),this.displayAllLeagues()}),this.container.querySelectorAll("[data-season]").forEach(i=>{i.addEventListener("click",o=>{this.selectedSeason=o.target.dataset.season||"all",this.displayAllLeagues()})}),this.container.querySelectorAll("[data-team]").forEach(i=>{i.addEventListener("click",o=>{this.selectedTeam=o.target.dataset.team||"all",this.displayAllLeagues()})}),(a=this.container.querySelector("#clear-filters"))==null||a.addEventListener("click",()=>{this.selectedSeason="all",this.selectedTeam="all",this.displayAllLeagues()}),this.container.querySelectorAll("[data-racing-session-id]").forEach(i=>{i.addEventListener("click",()=>{const o=i.dataset.racingSessionId;o&&(this.expandedRaceSessions.has(o)?this.expandedRaceSessions.delete(o):this.expandedRaceSessions.add(o),this.displayAllLeagues())})})):(this.container.querySelectorAll(".filter-btn").forEach(i=>{i.addEventListener("click",o=>{const l=o.target.dataset.sport;l&&(this.currentFilter=l,this.displayAllLeagues())})}),this.container.querySelectorAll("[data-league-id]").forEach(i=>{i.addEventListener("click",()=>{const o=i.dataset.leagueId;o&&(this.selectedLeague=parseInt(o),this.selectedSeason="all",this.selectedTeam="all",this.expandedRaceSessions.clear(),this.displayAllLeagues())})}))}renderLeagueGrid(){return`
      <div style="display: flex; gap: 0.5rem; margin-bottom: 1.5rem; overflow-x: auto; padding: 0.25rem;">
        <button class="filter-btn ${this.currentFilter==="all"?"active":""}" data-sport="all">All Sports</button>
        <button class="filter-btn ${this.currentFilter==="basketball"?"active":""}" data-sport="basketball">Basketball</button>
        <button class="filter-btn ${this.currentFilter==="football"?"active":""}" data-sport="football">Football</button>
        <button class="filter-btn ${this.currentFilter==="hockey"?"active":""}" data-sport="hockey">Hockey</button>
        <button class="filter-btn ${this.currentFilter==="baseball"?"active":""}" data-sport="baseball">Baseball</button>
        <button class="filter-btn ${this.currentFilter==="soccer"?"active":""}" data-sport="soccer">Soccer</button>
        <button class="filter-btn ${this.currentFilter==="golf"?"active":""}" data-sport="golf">Golf</button>
        <button class="filter-btn ${this.currentFilter==="tennis"?"active":""}" data-sport="tennis">Tennis</button>
        <button class="filter-btn ${this.currentFilter==="racing"?"active":""}" data-sport="racing">Racing</button>
        <button class="filter-btn ${this.currentFilter==="cricket"?"active":""}" data-sport="cricket">Cricket</button>
      </div>

      <div id="leagues-container" class="grid grid-2">
        ${this.renderLeagueCards()}
      </div>
    `}renderLeagueCards(){const e=Array.from(this.leagueStats.entries()).filter(([t,s])=>this.currentFilter==="all"?!0:s.sport===this.currentFilter).sort((t,s)=>t[1].liveGames!==s[1].liveGames?s[1].liveGames-t[1].liveGames:t[1].totalGames!==s[1].totalGames?s[1].totalGames-t[1].totalGames:t[1].league.localeCompare(s[1].league));return e.length===0?`<div style="grid-column: 1 / -1; text-align: center; padding: 3rem; color: var(--text-secondary);">
        ${this.currentFilter==="all"?"No schedule data loaded yet":`No ${this.currentFilter} leagues found`}
      </div>`:e.map(([t,s])=>{const r=this.getSportColor(s.sport);return`
        <div class="card league-card" data-league-id="${t}" style="border-left: 4px solid ${r}; cursor: pointer; transition: transform 0.2s, box-shadow 0.2s;">
          <div style="display: flex; justify-content: space-between; align-items: start; margin-bottom: 1rem;">
            <div>
              <h3 style="font-size: 1.125rem; font-weight: 600; margin-bottom: 0.25rem;">${s.league}</h3>
              <div style="font-size: 0.875rem; color: var(--text-secondary);">${this.capitalizeFirst(s.sport)}</div>
            </div>
            <div style="display: flex; gap: 0.375rem;">
              ${s.liveGames>0?`<span class="badge success">${s.liveGames} Live</span>`:""}
              ${s.totalGames===0?'<span class="badge warning">No data</span>':""}
            </div>
          </div>

          <div class="grid grid-3" style="gap: 1rem;">
            <div style="text-align: center;">
              <div style="font-size: 1.5rem; font-weight: 700; color: var(--primary-color);">${s.totalGames}</div>
              <div style="font-size: 0.75rem; color: var(--text-secondary);">Total</div>
            </div>
            <div style="text-align: center;">
              <div style="font-size: 1.5rem; font-weight: 700; color: var(--success-color);">${s.liveGames}</div>
              <div style="font-size: 0.75rem; color: var(--text-secondary);">Live</div>
            </div>
            <div style="text-align: center;">
              <div style="font-size: 1.5rem; font-weight: 700; color: var(--warning-color);">${s.upcomingGames}</div>
              <div style="font-size: 0.75rem; color: var(--text-secondary);">Upcoming</div>
            </div>
          </div>

          <div style="margin-top: 1rem; text-align: center; font-size: 0.875rem; color: var(--primary-color); font-weight: 500;">
            Click to view games →
          </div>
        </div>
      `}).join("")}getSportForLeague(e){switch(e){case w.NBA:return"basketball";case w.NFL:return"football";case w.NHL:return"hockey";case w.MLB:return"baseball";case w.PGA:return"golf";case w.ATP:case w.WTA:return"tennis";case w.Formula1:case w.NASCARCup:case w.IndyCar:case w.IMSA:case w.WEC:return"racing";default:return Se.has(e)?"cricket":"soccer"}}isIndividualSport(e){return e===w.PGA||e===w.ATP||e===w.WTA||this.isRacingLeague(e)}isIndividualSportGame(e){const t=parseInt(e.idLeague||"0");return t===w.PGA||t===w.ATP||t===w.WTA||this.isRacingLeague(t)}isRacingLeague(e){return[w.Formula1,w.NASCARCup,w.IndyCar,w.IMSA,w.WEC].includes(e)}extractGPName(e){return e.replace(/\s+(Sprint Shootout|Sprint|FP1|FP2|FP3|Qual|Race)$/i,"").trim()}getSessionOrder(e){const t=e.toLowerCase();return t.endsWith(" fp1")?0:t.endsWith(" fp2")?1:t.endsWith(" fp3")?2:t.endsWith(" sprint shootout")?3:t.endsWith(" sprint")?4:t.endsWith(" qual")?5:t.endsWith(" race")?6:7}getSessionLabel(e){const t=e.toLowerCase();return t.endsWith(" fp1")?"Free Practice 1":t.endsWith(" fp2")?"Free Practice 2":t.endsWith(" fp3")?"Free Practice 3":t.endsWith(" sprint shootout")?"Sprint Shootout":t.endsWith(" sprint")?"Sprint":t.endsWith(" qual")?"Qualifying":t.endsWith(" race")?"Race":e}groupRacingGamesByGP(e){const t=new Map;for(const s of e){const r=this.extractGPName(s.strHomeTeam||"");if(!r)continue;const a=t.get(r)||[];a.push(s),t.set(r,a)}for(const[,s]of t)s.sort((r,a)=>this.getSessionOrder(r.strHomeTeam||"")-this.getSessionOrder(a.strHomeTeam||""));return t}getSportColor(e){switch(e){case"basketball":return"#1d428a";case"football":return"#013369";case"hockey":return"#000000";case"baseball":return"#002d72";case"soccer":return"#00a650";case"golf":return"#2ca58d";case"tennis":return"#c8b900";case"racing":return"#e10600";case"cricket":return"#1b7a3e";default:return"var(--primary-color)"}}capitalizeFirst(e){return e.charAt(0).toUpperCase()+e.slice(1)}getGamesForLeague(e){var t;return this.scheduleData?e===w.NBA&&this.scheduleData.nba?this.scheduleData.nba.events:e===w.NFL&&this.scheduleData.nfl?this.scheduleData.nfl.events:e===w.NHL&&this.scheduleData.nhl?this.scheduleData.nhl.events:e===w.MLB&&this.scheduleData.mlb?this.scheduleData.mlb.events:e===w.PGA&&this.scheduleData.golf?this.scheduleData.golf.events:e===w.Formula1&&this.scheduleData.racing?this.scheduleData.racing.events:this.isRacingLeague(e)&&e!==w.Formula1&&this.scheduleData.motorsport?this.scheduleData.motorsport.events.filter(s=>s.idLeague===String(e)):Se.has(e)?(((t=this.scheduleData.cricket)==null?void 0:t.events)??[]).filter(s=>s.idLeague===String(e)):(e===w.ATP||e===w.WTA)&&this.scheduleData.tennis?this.scheduleData.tennis.events.filter(s=>s.idLeague===String(e)):this.scheduleData.soccer?this.scheduleData.soccer.events.filter(s=>s.idLeague===String(e)):[]:[]}renderLeagueDetail(e){const t=this.leagueStats.get(e),s=Y[e]||"Unknown League",r=e;if(!t||!this.scheduleData)return'<div style="text-align: center; padding: 3rem; color: var(--text-secondary);">No data available for this league</div>';const a=this.getGamesForLeague(e),i=this.extractSeasons(a),o=this.extractTeams(a),l=this.isIndividualSport(r),c=this.isRacingLeague(e);let d=a;this.selectedSeason!=="all"&&(d=d.filter(y=>this.getGameSeason(y)===this.selectedSeason)),this.selectedTeam!=="all"&&(d=d.filter(y=>c?this.extractGPName(y.strHomeTeam||"")===this.selectedTeam:l?y.strHomeTeam===this.selectedTeam:y.strHomeTeam===this.selectedTeam||y.strAwayTeam===this.selectedTeam));const p=["ft","aot","final","final/ot","post","ap","completed","finished","match finished"],m=["ns","pre","","scheduled","not started"],u=d.filter(y=>{const A=(y.strStatus||"").toLowerCase();return!p.includes(A)&&!m.includes(A)}),h=d.filter(y=>{const A=(y.strStatus||"").toLowerCase();return m.includes(A)}).sort((y,A)=>{const z=new Date(y.isoDate||y.strTimestamp||0).getTime(),N=new Date(A.isoDate||A.strTimestamp||0).getTime();return z-N}),g=d.filter(y=>{const A=(y.strStatus||"").toLowerCase();return p.includes(A)}).sort((y,A)=>{const z=new Date(y.isoDate||y.strTimestamp||0).getTime();return new Date(A.isoDate||A.strTimestamp||0).getTime()-z}),v=this.getSportForLeague(r),E=this.getSportColor(v),T=this.selectedSeason!=="all"||this.selectedTeam!=="all",b=c?this.groupRacingGamesByGP(u):null,k=c?this.groupRacingGamesByGP(h):null,L=c?this.groupRacingGamesByGP(g):null,R=c?"Grand Prix":l?"Tournament":"Team",O=c?"Grand Prix":l?"Tournaments":"Teams",F=c?"sessions":l?"events":"games";return`
      <div style="border-left: 4px solid ${E}; padding-left: 1rem; margin-bottom: 1.5rem;">
        <h2 style="font-size: 1.5rem; font-weight: 700; margin-bottom: 0.25rem;">${s}</h2>
        <div style="color: var(--text-secondary); font-size: 0.875rem;">${this.capitalizeFirst(v)} &middot; ${a.length} total ${F} &middot; ${t.teams.length} ${O}</div>
      </div>

      <!-- Filter Controls -->
      <div style="margin-bottom: 1.5rem;">
        ${i.length>1?`
          <div style="margin-bottom: 1rem;">
            <label style="display: block; font-size: 0.875rem; font-weight: 600; margin-bottom: 0.5rem;">Season</label>
            <div style="display: flex; gap: 0.5rem; flex-wrap: wrap;">
              <button class="filter-btn ${this.selectedSeason==="all"?"active":""}" data-season="all">All Seasons</button>
              ${i.map(y=>`
                <button class="filter-btn ${this.selectedSeason===y?"active":""}" data-season="${y}">${y}</button>
              `).join("")}
            </div>
          </div>
        `:""}

        ${o.length>1&&o.length<=40?`
          <div>
            <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 0.5rem;">
              <label style="font-size: 0.875rem; font-weight: 600;">${R}</label>
              ${T?'<button class="btn btn-secondary" id="clear-filters" style="padding: 0.25rem 0.75rem; font-size: 0.75rem;">Clear Filters</button>':""}
            </div>
            <div style="display: flex; gap: 0.5rem; flex-wrap: wrap;">
              <button class="filter-btn ${this.selectedTeam==="all"?"active":""}" data-team="all">All ${O}</button>
              ${o.map(y=>`
                <button class="filter-btn ${this.selectedTeam===y?"active":""}" data-team="${y}">${y}</button>
              `).join("")}
            </div>
          </div>
        `:T?'<button class="btn btn-secondary" id="clear-filters" style="padding: 0.25rem 0.75rem; font-size: 0.75rem;">Clear Filters</button>':""}
      </div>

      <div class="grid grid-3" style="margin-bottom: 1.5rem;">
        <div class="stat-card">
          <div class="stat-value">${d.length}</div>
          <div class="stat-label">Games${T?" (Filtered)":""}</div>
        </div>
        <div class="stat-card">
          <div class="stat-value" style="color: var(--success-color);">${u.length}</div>
          <div class="stat-label">Live</div>
        </div>
        <div class="stat-card">
          <div class="stat-value" style="color: var(--warning-color);">${h.length}</div>
          <div class="stat-label">Upcoming</div>
        </div>
      </div>

      ${u.length>0?`
        <div class="card" style="margin-bottom: 1.5rem; border-left: 4px solid var(--success-color);">
          <h3 style="font-size: 1.125rem; font-weight: 600; margin-bottom: 1rem; display: flex; align-items: center; gap: 0.5rem;">
            <span class="badge success">Live</span>
            ${c&&b?`${b.size} Grand Prix In Progress (${u.length} sessions)`:`${u.length} Games In Progress`}
          </h3>
          <div style="display: grid; gap: 1rem;">
            ${c&&b?Array.from(b.entries()).map(([y,A])=>this.renderRacingGPGroup(y,A,"live")).join(""):u.map(y=>l?this.renderTournamentCard(y):this.renderGameCard(y)).join("")}
          </div>
        </div>
      `:""}

      ${h.length>0?`
        <div class="card" style="margin-bottom: 1.5rem;">
          <h3 style="font-size: 1.125rem; font-weight: 600; margin-bottom: 1rem;">
            ${c&&k?`Upcoming Grand Prix (${k.size} GPs, ${h.length} sessions)`:`Upcoming ${l?"Events":"Games"} (${h.length})`}
          </h3>
          ${c&&k?`
            <div>
              ${Array.from(k.entries()).map(([y,A])=>this.renderRacingGPGroup(y,A,"upcoming")).join("")}
            </div>
          `:`
            <table>
              <thead>
                <tr>
                  ${l?`
                    <th>Tournament</th>
                    <th>Status</th>
                    <th>Time</th>
                  `:`
                    <th>Home Team</th>
                    <th>Away Team</th>
                    <th>Status</th>
                    <th>Time</th>
                  `}
                </tr>
              </thead>
              <tbody>
                ${h.slice(0,25).map(y=>l?this.renderTournamentRow(y):this.renderGameRow(y)).join("")}
              </tbody>
            </table>
            ${h.length>25?`<div style="text-align: center; margin-top: 1rem; color: var(--text-secondary); font-size: 0.875rem;">Showing 25 of ${h.length} upcoming ${l?"events":"games"}</div>`:""}
          `}
        </div>
      `:""}

      ${g.length>0?`
        <div class="card">
          <h3 style="font-size: 1.125rem; font-weight: 600; margin-bottom: 1rem;">
            ${c&&L?`Completed Grand Prix (${L.size} GPs, ${g.length} sessions)`:`Completed ${l?"Events":"Games"} (${g.length})`}
          </h3>
          ${c&&L?`
            <div>
              ${Array.from(L.entries()).map(([y,A])=>this.renderRacingGPGroup(y,A,"completed")).join("")}
            </div>
          `:`
            <table>
              <thead>
                <tr>
                  ${l?`
                    <th>Tournament</th>
                    <th>Leader</th>
                    <th>Score</th>
                    <th>Status</th>
                  `:`
                    <th>Home Team</th>
                    <th>Away Team</th>
                    <th>Score</th>
                    <th>Status</th>
                  `}
                </tr>
              </thead>
              <tbody>
                ${g.slice(0,25).map(y=>l?this.renderTournamentRow(y):this.renderGameRow(y)).join("")}
              </tbody>
            </table>
            ${g.length>25?`<div style="text-align: center; margin-top: 1rem; color: var(--text-secondary); font-size: 0.875rem;">Showing 25 of ${g.length} completed ${l?"events":"games"}</div>`:""}
          `}
        </div>
      `:""}

      ${d.length===0?'<div style="text-align: center; padding: 3rem; color: var(--text-secondary);">No games found for this league</div>':""}
    `}renderGameCard(e){const t=B(e.strStatus),s=e.intHomeScore||"0",r=e.intAwayScore||"0";return`
      <div style="border: 1px solid var(--border-color); border-radius: 0.375rem; padding: 1rem; background-color: var(--surface-color);">
        <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 0.75rem;">
          <span class="${t.class}">${t.text}</span>
          <span style="font-size: 0.875rem; color: var(--text-secondary);">${e.strProgress||""}</span>
        </div>

        <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 0.5rem;">
          <div style="display: flex; align-items: center; gap: 0.5rem; flex: 1;">
            ${e.strHomeTeamBadge?`<img src="${e.strHomeTeamBadge}" alt="${e.strHomeTeam}" style="width: 32px; height: 32px; object-fit: contain;">`:""}
            <span style="font-weight: 600;">${e.strHomeTeam}</span>
          </div>
          <span style="font-size: 1.75rem; font-weight: 700; min-width: 60px; text-align: center;">${s}</span>
        </div>

        <div style="display: flex; justify-content: space-between; align-items: center;">
          <div style="display: flex; align-items: center; gap: 0.5rem; flex: 1;">
            ${e.strAwayTeamBadge?`<img src="${e.strAwayTeamBadge}" alt="${e.strAwayTeam}" style="width: 32px; height: 32px; object-fit: contain;">`:""}
            <span style="font-weight: 600;">${e.strAwayTeam}</span>
          </div>
          <span style="font-size: 1.75rem; font-weight: 700; min-width: 60px; text-align: center;">${r}</span>
        </div>
      </div>
    `}renderTournamentCard(e){const t=B(e.strStatus),s=(e.lastPlay||"").split(`
`).filter(a=>a.includes("|")).map((a,i)=>{const[o,l]=a.split("|");return{position:i+1,name:o||"TBD",score:l||"--"}}),r=s.length>0?s.map(a=>`
          <div style="display: flex; justify-content: space-between; align-items: center; padding: 0.25rem 0; ${a.position===1?"font-weight: 600;":"color: var(--text-secondary);"}">
            <div style="display: flex; align-items: center; gap: 0.5rem;">
              <span style="width: 1.5rem; text-align: right; font-size: 0.8rem; color: var(--text-secondary);">${a.position}</span>
              <span>${a.name}</span>
            </div>
            <span style="font-weight: 500;">${a.score}</span>
          </div>
        `).join(""):e.strAwayTeam&&e.strAwayTeam!=="TBD"?`<div style="display: flex; justify-content: space-between; align-items: center; padding: 0.25rem 0;">
              <span>${e.strAwayTeam}</span>
              <span style="font-weight: 600;">${e.intAwayScore||"--"}</span>
           </div>`:"";return`
      <div style="border: 1px solid var(--border-color); border-radius: 0.375rem; padding: 1rem; background-color: var(--surface-color);">
        <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 0.5rem;">
          <span style="font-weight: 600; font-size: 1.1rem;">${e.strHomeTeam}</span>
          <span class="${t.class}">${t.text}</span>
        </div>
        ${e.strProgress?`<div style="font-size: 0.8rem; color: var(--text-secondary); margin-bottom: 0.5rem;">${e.strProgress}</div>`:""}
        ${r?`<div style="border-top: 1px solid var(--border-color); padding-top: 0.5rem;">${r}</div>`:""}
      </div>
    `}renderGameRow(e){const t=B(e.strStatus),s=e.intHomeScore||"-",r=e.intAwayScore||"-";return`
      <tr>
        <td>
          <div style="display: flex; align-items: center; gap: 0.5rem;">
            ${e.strHomeTeamBadge?`<img src="${e.strHomeTeamBadge}" alt="${e.strHomeTeam}" style="width: 20px; height: 20px; object-fit: contain;">`:""}
            <span>${e.strHomeTeam}</span>
          </div>
        </td>
        <td>
          <div style="display: flex; align-items: center; gap: 0.5rem;">
            ${e.strAwayTeamBadge?`<img src="${e.strAwayTeamBadge}" alt="${e.strAwayTeam}" style="width: 20px; height: 20px; object-fit: contain;">`:""}
            <span>${e.strAwayTeam}</span>
          </div>
        </td>
        <td>${s} - ${r}</td>
        <td><span class="${t.class}">${t.text}</span></td>
        <td style="font-size: 0.875rem;">${e.strProgress||Q(e.strTimestamp)}</td>
      </tr>
    `}renderTournamentRow(e){const t=B(e.strStatus),s=e.strAwayTeam!=="TBD"?e.strAwayTeam:"",r=e.intAwayScore||"-";return`
      <tr>
        <td>
          <span style="font-weight: 500;">${e.strHomeTeam}</span>
        </td>
        ${s?`<td>${s}</td><td>${r}</td>`:'<td colspan="2" style="color: var(--text-secondary);">-</td>'}
        <td><span class="${t.class}">${t.text}</span></td>
        <td style="font-size: 0.875rem;">${e.strProgress||Q(e.strTimestamp)}</td>
      </tr>
    `}renderRacingLeaderboard(e){const t=(e.lastPlay||"").split(`
`).filter(r=>r.includes("|"));return t.length===0?'<div style="padding: 0.5rem; color: var(--text-secondary); font-size: 0.8rem;">No leaderboard data</div>':`
      <table style="width: 100%; font-size: 0.8rem; margin-top: 0.5rem; border-collapse: collapse;">
        <thead>
          <tr style="border-bottom: 1px solid var(--border-color);">
            <th style="text-align: left; padding: 0.25rem 0.5rem; font-weight: 600; width: 2rem;">Pos</th>
            <th style="text-align: left; padding: 0.25rem 0.5rem; font-weight: 600;">Driver</th>
            <th style="text-align: left; padding: 0.25rem 0.5rem; font-weight: 600;">Constructor</th>
            <th style="text-align: right; padding: 0.25rem 0.5rem; font-weight: 600;">Score</th>
            <th style="text-align: right; padding: 0.25rem 0.5rem; font-weight: 600;">Gap</th>
          </tr>
        </thead>
        <tbody>
          ${t.map((r,a)=>{const i=r.split("|");return{position:a+1,name:i[0]||"",score:i[1]||"",gap:i[2]||"",constructor:i[3]||""}}).map(r=>`
            <tr style="${r.position===1?"font-weight: 600;":"color: var(--text-secondary);"} ${r.position<=3?"background-color: rgba(225, 6, 0, 0.03);":""}">
              <td style="padding: 0.2rem 0.5rem;">${r.position}</td>
              <td style="padding: 0.2rem 0.5rem;">${r.name}</td>
              <td style="padding: 0.2rem 0.5rem; font-size: 0.75rem;">${r.constructor||"-"}</td>
              <td style="text-align: right; padding: 0.2rem 0.5rem;">${r.score||"-"}</td>
              <td style="text-align: right; padding: 0.2rem 0.5rem;">${r.gap||"-"}</td>
            </tr>
          `).join("")}
        </tbody>
      </table>
    `}renderRacingGPGroup(e,t,s){const r=t.find(c=>(c.strHomeTeam||"").toLowerCase().endsWith(" race")),a=t[0],i=a?Q(a.strTimestamp):"";let o="",l="";if(s==="completed"&&r){const c=(r.lastPlay||"").split(`
`).filter(d=>d.includes("|"));if(c.length>0){const d=c[0].split("|");o=d[0]||"",l=d[3]||""}else r.strAwayTeam&&r.strAwayTeam!=="TBD"&&(o=r.strAwayTeam)}return`
      <div style="border: 1px solid var(--border-color); border-radius: 0.5rem; margin-bottom: 0.75rem; overflow: hidden;">
        <div style="padding: 0.75rem 1rem; background: linear-gradient(135deg, rgba(225, 6, 0, 0.05), transparent); border-bottom: 1px solid var(--border-color);">
          <div style="display: flex; justify-content: space-between; align-items: center;">
            <div>
              <div style="font-weight: 700; font-size: 1rem;">${e}</div>
              ${o?`<div style="font-size: 0.8rem; color: var(--text-secondary); margin-top: 0.125rem;">Winner: <span style="font-weight: 600; color: var(--text-primary);">${o}</span>${l?` <span style="font-size: 0.75rem; color: var(--text-secondary);">(${l})</span>`:""}</div>`:""}
            </div>
            <div style="display: flex; gap: 0.5rem; align-items: center;">
              <span style="font-size: 0.75rem; color: var(--text-secondary);">${i}</span>
              <span class="badge info" style="font-size: 0.7rem;">${t.length} sessions</span>
            </div>
          </div>
        </div>
        <div style="padding: 0;">
          ${t.map(c=>this.renderRacingSessionRow(c,s)).join("")}
        </div>
      </div>
    `}renderRacingSessionRow(e,t){const s=this.getSessionLabel(e.strHomeTeam||""),r=B(e.strStatus),a=(e.strHomeTeam||"").toLowerCase().endsWith(" race"),i=this.expandedRaceSessions.has(e.idEvent||""),l=t==="completed"&&(e.lastPlay||"").includes("|");let c="",d="",p="";if(t==="completed"){const u=(e.lastPlay||"").split(`
`).filter(h=>h.includes("|"));if(u.length>0){const h=u[0].split("|");c=h[0]||"",p=h[1]||"",d=h[3]||""}else e.strAwayTeam&&e.strAwayTeam!=="TBD"&&(c=e.strAwayTeam)}const m=a?"rgba(225, 6, 0, 0.04)":"transparent";return`
      <div ${l?`data-racing-session-id="${e.idEvent}"`:""} style="padding: 0.5rem 1rem; border-bottom: 1px solid var(--border-color); background-color: ${m}; ${l?"cursor: pointer;":""} display: flex; flex-direction: column; transition: background-color 0.15s;">
        <div style="display: flex; justify-content: space-between; align-items: center;">
          <div style="display: flex; align-items: center; gap: 0.75rem;">
            ${l?`<span style="font-size: 0.7rem; color: var(--text-secondary); transition: transform 0.2s; transform: rotate(${i?"90":"0"}deg); display: inline-block;">&#9654;</span>`:'<span style="width: 0.7rem; display: inline-block;"></span>'}
            <span style="font-weight: ${a?"600":"500"}; font-size: 0.875rem;">${s}</span>
            ${c&&!i?`<span style="font-size: 0.8rem; color: var(--text-secondary);">${c}${d?` <span style="font-size: 0.75rem;">(${d})</span>`:""}${p?` <span style="font-size: 0.75rem; color: var(--text-secondary);">P${p}</span>`:""}</span>`:""}
          </div>
          <div style="display: flex; align-items: center; gap: 0.5rem;">
            <span style="font-size: 0.8rem; color: var(--text-secondary);">${e.strProgress||Q(e.strTimestamp)}</span>
            <span class="${r.class}" style="font-size: 0.7rem;">${r.text}</span>
          </div>
        </div>
        ${i?`<div style="padding: 0.5rem 0 0.25rem 2rem;">${this.renderRacingLeaderboard(e)}</div>`:""}
      </div>
    `}extractSeasons(e){const t=new Set;for(const s of e){const r=this.getGameSeason(s);r&&t.add(r)}return Array.from(t).sort().reverse()}extractTeams(e){var a;const t=new Set,s=parseInt(((a=e[0])==null?void 0:a.idLeague)||"0"),r=this.isRacingLeague(s);for(const i of e)if(r){const o=this.extractGPName(i.strHomeTeam||"");o&&t.add(o)}else this.isIndividualSportGame(i)?i.strHomeTeam&&i.strHomeTeam!=="TBD"&&t.add(i.strHomeTeam):(i.strHomeTeam&&t.add(i.strHomeTeam),i.strAwayTeam&&t.add(i.strAwayTeam));return Array.from(t).sort()}getGameSeason(e){const t=e.strTimestamp||e.isoDate;if(!t)return null;try{const s=new Date(t),r=s.getFullYear();return s.getMonth()+1>=8?`${r}-${r+1}`:`${r-1}-${r}`}catch{return null}}}class cs{constructor(){f(this,"container",null)}async render(e){this.container=e,this.container.innerHTML='<div class="loading">Analyzing data gaps...</div>';try{const t=await D.getDataGaps();this.displayGaps(t)}catch(t){console.error("Failed to fetch data gaps:",t),x("Failed to analyze data gaps","error")}}stop(){}displayGaps(e){this.container&&(this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Data Completeness Analysis</h2>
          <span class="badge ${e.summary.overallCompleteness>.95?"success":e.summary.overallCompleteness>.8?"warning":"danger"}">
            ${xe(e.summary.overallCompleteness)} Complete
          </span>
        </div>

        <div class="grid grid-3">
          <div class="stat-card">
            <div class="stat-value">${e.summary.totalLeagues}</div>
            <div class="stat-label">Total Leagues</div>
          </div>
          <div class="stat-card">
            <div class="stat-value">${e.summary.totalGames}</div>
            <div class="stat-label">Total Games</div>
          </div>
          <div class="stat-card">
            <div class="stat-value">${e.summary.leaguesWithIssues}</div>
            <div class="stat-label">Leagues with Issues</div>
          </div>
        </div>
      </div>

      <div class="card">
        <div class="card-header">
          <h2 class="card-title">League Details</h2>
        </div>
        <table>
          <thead>
            <tr>
              <th>League</th>
              <th>Sport</th>
              <th>Total Games</th>
              <th>Missing Badges</th>
              <th>Missing Scores</th>
              <th>Missing Timestamps</th>
              <th>Completeness</th>
            </tr>
          </thead>
          <tbody>
            ${e.leagues.sort((t,s)=>t.completeness-s.completeness).map(t=>this.renderLeagueRow(t)).join("")}
          </tbody>
        </table>
      </div>

      ${this.renderRecommendations(e)}
    `)}renderLeagueRow(e){const t=e.completeness,s=t>.95?"success":t>.8?"warning":"danger";return`
      <tr>
        <td style="font-weight: 500;">${e.league}</td>
        <td>${e.sport}</td>
        <td>${e.totalGames}</td>
        <td ${e.gamesWithoutBadges>0?'style="color: var(--danger-color); font-weight: 600;"':""}>${e.gamesWithoutBadges}</td>
        <td ${e.gamesWithoutScores>0?'style="color: var(--warning-color); font-weight: 600;"':""}>${e.gamesWithoutScores}</td>
        <td ${e.gamesWithoutTimestamps>0?'style="color: var(--danger-color); font-weight: 600;"':""}>${e.gamesWithoutTimestamps}</td>
        <td><span class="badge ${s}">${xe(t)}</span></td>
      </tr>
    `}renderRecommendations(e){const t=e.leagues.filter(s=>s.completeness<1);return t.length===0?`
        <div class="card">
          <div style="text-align: center; padding: 2rem; color: var(--success-color);">
            <div style="font-size: 3rem; margin-bottom: 1rem;">✓</div>
            <div style="font-weight: 600; font-size: 1.125rem;">All data looks good!</div>
            <div style="color: var(--text-secondary); margin-top: 0.5rem;">No data gaps detected.</div>
          </div>
        </div>
      `:`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Recommendations</h2>
        </div>
        <ul style="list-style: none; padding: 0;">
          ${t.map(s=>{const r=[];return s.gamesWithoutBadges>0&&r.push(`Missing ${s.gamesWithoutBadges} team badges`),s.gamesWithoutScores>0&&r.push(`Missing ${s.gamesWithoutScores} scores`),s.gamesWithoutTimestamps>0&&r.push(`Missing ${s.gamesWithoutTimestamps} timestamps`),`
              <li style="padding: 0.75rem 0; border-bottom: 1px solid var(--border-color);">
                <div style="font-weight: 600; margin-bottom: 0.25rem;">${s.league}</div>
                <div style="font-size: 0.875rem; color: var(--text-secondary);">
                  ${r.join(" • ")}
                </div>
              </li>
            `}).join("")}
        </ul>
      </div>
    `}}class ds{constructor(){f(this,"container",null);f(this,"keys",[]);f(this,"filteredKeys",[])}async render(e){this.container=e,S.log("Redis Viewer initialized","info"),this.container.innerHTML='<div class="loading">Loading Redis keys...</div>',await this.loadKeys()}async loadKeys(){var t;S.log("Fetching Redis keys from /api/admin/redis/keys...","info");const e=Date.now();try{const s=await D.getRedisKeys(),r=Date.now()-e;S.log(`Loaded ${s.keys.length} Redis keys in ${r}ms`,"success"),this.keys=s.keys,this.filteredKeys=this.keys,this.displayKeys()}catch(s){const r=Date.now()-e;S.log(`Failed to fetch Redis keys after ${r}ms: ${s}`,"error"),console.error("Failed to fetch Redis keys:",s),x("Failed to fetch Redis keys","error"),this.container&&(this.container.innerHTML=`
          <div class="card">
            <div style="text-align: center; padding: 3rem; color: var(--danger-color);">
              <div style="font-size: 3rem; margin-bottom: 1rem;">⚠️</div>
              <div style="font-weight: 600; font-size: 1.125rem;">Failed to load Redis keys</div>
              <button class="btn btn-primary" id="retry-redis" style="margin-top: 1rem;">🔄 Retry</button>
            </div>
          </div>
        `,(t=this.container.querySelector("#retry-redis"))==null||t.addEventListener("click",()=>this.loadKeys()))}}stop(){}displayKeys(){if(!this.container)return;this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Redis Keys</h2>
          <div style="display: flex; gap: 0.5rem; align-items: center;">
            <button class="btn btn-primary" id="refresh-redis" style="padding: 0.5rem 1rem; font-size: 0.875rem;">🔄 Refresh</button>
            <span class="badge info">${this.keys.length} Keys</span>
          </div>
        </div>

        <div style="margin-bottom: 1rem;">
          <input
            type="text"
            id="key-search"
            class="input"
            placeholder="Search keys..."
          />
        </div>

        <div style="max-height: 600px; overflow-y: auto;">
          <table id="keys-table">
            <thead>
              <tr>
                <th>Key</th>
                <th>Type</th>
                <th>Size</th>
                <th>TTL</th>
                <th>Actions</th>
              </tr>
            </thead>
            <tbody id="keys-table-body">
              ${this.filteredKeys.map((s,r)=>this.renderKeyRow(s,r)).join("")}
            </tbody>
          </table>
        </div>
      </div>

      <div id="key-detail" style="display: none;"></div>
    `;const e=this.container.querySelector("#refresh-redis");e==null||e.addEventListener("click",()=>{S.log("Manual refresh triggered","info"),x("Refreshing Redis keys...","success"),this.loadKeys()}),this.container.querySelector("#key-search").addEventListener("input",s=>{const r=s.target.value.toLowerCase();this.filteredKeys=this.keys.filter(a=>a.key.toLowerCase().includes(r)),this.updateKeysTable()}),this.setupActionListeners()}renderKeyRow(e,t){return`
      <tr>
        <td style="font-family: monospace; font-size: 0.875rem;">${this.escapeHtml(e.key)}</td>
        <td><span class="badge info">${e.type}</span></td>
        <td>${we(e.size)}</td>
        <td>${$e(e.ttl)}</td>
        <td style="white-space: nowrap;">
          <button class="btn btn-secondary btn-view" data-index="${t}" style="padding: 0.25rem 0.5rem; font-size: 0.75rem; min-width: 70px;">View</button>
          <button class="btn btn-danger btn-delete" data-index="${t}" style="padding: 0.25rem 0.5rem; font-size: 0.75rem; margin-left: 0.25rem;">Delete</button>
        </td>
      </tr>
    `}escapeHtml(e){const t=document.createElement("div");return t.textContent=e,t.innerHTML}updateKeysTable(){var t;const e=(t=this.container)==null?void 0:t.querySelector("#keys-table-body");e&&(e.innerHTML=this.filteredKeys.map((s,r)=>this.renderKeyRow(s,r)).join(""))}setupActionListeners(){var s;const e=(s=this.container)==null?void 0:s.querySelector("#keys-table");if(!e){S.log("Keys table not found, cannot setup listeners","error");return}const t=r=>{const a=r.target;if(a.classList.contains("btn-view")){r.preventDefault(),r.stopPropagation();const i=parseInt(a.dataset.index||"-1");if(S.log(`View button clicked, index: ${i}, filteredKeys length: ${this.filteredKeys.length}`,"info"),i>=0&&i<this.filteredKeys.length){const o=this.filteredKeys[i].key;S.log(`Viewing key: ${o}`,"info");const l=a;l.disabled=!0,l.textContent="Loading...",this.viewKey(o).finally(()=>{l.disabled=!1,l.textContent="View"})}else S.log(`Invalid index: ${i}`,"error")}else if(a.classList.contains("btn-delete")){r.preventDefault(),r.stopPropagation();const i=parseInt(a.dataset.index||"-1");if(i>=0&&i<this.filteredKeys.length){const o=this.filteredKeys[i].key;this.deleteKey(o)}}};e.addEventListener("click",t),S.log(`Event delegation set up for ${this.filteredKeys.length} keys`,"info")}async viewKey(e){var s,r,a,i;S.log(`Viewing Redis key: ${e}`,"info");const t=(s=this.container)==null?void 0:s.querySelector("#key-detail");if(!t){S.log("Detail div not found","error");return}t.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h3 class="card-title" style="font-family: monospace; font-size: 1rem; word-break: break-all;">${this.escapeHtml(e)}</h3>
        </div>
        <div style="text-align: center; padding: 3rem;">
          <div class="loading">Loading key value...</div>
        </div>
      </div>
    `,t.style.display="block";try{const o=Date.now(),l=await D.getRedisKey(e),c=Date.now()-o;S.log(`Key content loaded (${l.value.length} bytes) in ${c}ms`,"success");const d=ss(l.value);t.innerHTML=`
        <div class="card">
          <div class="card-header">
            <h3 class="card-title" style="font-family: monospace; font-size: 1rem; word-break: break-all;">${this.escapeHtml(e)}</h3>
            <div style="display: flex; gap: 0.5rem;">
              <span class="badge info">${l.type}</span>
              ${l.ttl?`<span class="badge warning">TTL: ${$e(l.ttl)}</span>`:""}
              <span class="badge info">${we(l.value.length)}</span>
            </div>
          </div>
          <div class="json-viewer"><pre style="margin: 0;">${d}</pre></div>
          <div style="margin-top: 1rem; display: flex; gap: 0.5rem;">
            <button class="btn btn-secondary" id="copy-json">📋 Copy</button>
            <button class="btn btn-danger" id="close-detail">Close</button>
          </div>
        </div>
      `,(r=t.querySelector("#copy-json"))==null||r.addEventListener("click",()=>{navigator.clipboard.writeText(l.value),x("Copied to clipboard","success")}),(a=t.querySelector("#close-detail"))==null||a.addEventListener("click",()=>{t&&(t.style.display="none")}),this.setupJSONCollapseHandlers(t),t.scrollIntoView({behavior:"smooth",block:"nearest"})}catch(o){S.log(`Failed to fetch key content: ${o}`,"error"),console.error("Failed to fetch key content:",o),x("Failed to fetch key content","error"),t.innerHTML=`
        <div class="card">
          <div style="text-align: center; padding: 3rem; color: var(--danger-color);">
            <div style="font-size: 3rem; margin-bottom: 1rem;">⚠️</div>
            <div style="font-weight: 600; font-size: 1.125rem;">Failed to load key</div>
            <div style="margin-top: 0.5rem; font-size: 0.875rem; color: var(--text-secondary);">${o}</div>
            <button class="btn btn-danger" id="close-error" style="margin-top: 1rem;">Close</button>
          </div>
        </div>
      `,(i=t.querySelector("#close-error"))==null||i.addEventListener("click",()=>{t&&(t.style.display="none")})}}async deleteKey(e){if(confirm(`Are you sure you want to delete key "${e}"?`))try{const t=await D.invalidateKey(e);x(t.message,t.success?"success":"warning"),t.success&&(this.keys=this.keys.filter(s=>s.key!==e),this.filteredKeys=this.filteredKeys.filter(s=>s.key!==e),this.updateKeysTable())}catch(t){console.error("Failed to delete key:",t),x("Failed to delete key","error")}}setupJSONCollapseHandlers(e){const t=e.querySelectorAll(".json-collapse-btn");t.forEach(s=>{s.addEventListener("click",r=>{r.preventDefault();const a=r.target,i=a.dataset.target;if(i){const o=e.querySelector(`#${i}`);if(o){const l=o.classList.toggle("collapsed");a.classList.toggle("collapsed");const c=a.textContent||"";l?a.textContent=c.replace("▼","▶"):a.textContent=c.replace("▶","▼")}}})}),S.log(`Set up ${t.length} JSON collapse handlers`,"info")}}class hs{constructor(){f(this,"container",null);f(this,"teams",[]);f(this,"filteredTeams",[])}async render(e){this.container=e,this.container.innerHTML='<div class="loading">Loading teams...</div>';try{this.teams=await D.getTeams(),this.filteredTeams=this.teams,this.displayTeams()}catch(t){console.error("Failed to fetch teams:",t),x("Failed to fetch teams","error")}}stop(){}displayTeams(){if(!this.container)return;const e=this.teams.filter(s=>!s.strTeamBadge).length;this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Teams</h2>
          <div style="display: flex; gap: 0.5rem;">
            <span class="badge info">${this.teams.length} Total</span>
            ${e>0?`<span class="badge warning">${e} Missing Badges</span>`:""}
          </div>
        </div>

        <div style="margin-bottom: 1rem;">
          <input
            type="text"
            id="team-search"
            class="input"
            placeholder="Search teams..."
          />
        </div>

        <div id="teams-grid" class="grid grid-3">
          ${this.filteredTeams.map(s=>this.renderTeamCard(s)).join("")}
        </div>
      </div>
    `,this.container.querySelector("#team-search").addEventListener("input",s=>{const r=s.target.value.toLowerCase();this.filteredTeams=this.teams.filter(a=>{var i,o,l;return((i=a.strTeam)==null?void 0:i.toLowerCase().includes(r))||((o=a.strTeamShort)==null?void 0:o.toLowerCase().includes(r))||((l=a.strAlternate)==null?void 0:l.toLowerCase().includes(r))}),this.updateTeamsGrid()})}renderTeamCard(e){return`
      <div class="card" style="text-align: center; padding: 1rem;">
        ${e.strTeamBadge?`<img src="${e.strTeamBadge}" alt="${e.strTeam}" style="width: 64px; height: 64px; margin: 0 auto 0.5rem; object-fit: contain;">`:'<div style="width: 64px; height: 64px; margin: 0 auto 0.5rem; background-color: var(--border-color); border-radius: 0.375rem; display: flex; align-items: center; justify-content: center; color: var(--text-secondary);">No Logo</div>'}
        <div style="font-weight: 600; margin-bottom: 0.25rem;">${e.strTeam||"Unknown"}</div>
        ${e.strTeamShort?`<div style="font-size: 0.875rem; color: var(--text-secondary);">${e.strTeamShort}</div>`:""}
        ${e.idTeam?`<div style="font-size: 0.75rem; color: var(--text-secondary); margin-top: 0.25rem;">ID: ${e.idTeam}</div>`:""}
      </div>
    `}updateTeamsGrid(){var t;const e=(t=this.container)==null?void 0:t.querySelector("#teams-grid");e&&(e.innerHTML=this.filteredTeams.map(s=>this.renderTeamCard(s)).join(""))}}class ms{constructor(){f(this,"container",null);f(this,"intervalId",null)}render(e){var t,s,r,a;this.container=e,this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Push-to-Start Registrations</h2>
          <button class="btn btn-primary" id="refresh-registrations" style="padding: 0.5rem 1rem; font-size: 0.875rem;">🔄 Refresh</button>
        </div>
        <div id="registrations-content" class="loading">Loading registrations...</div>
      </div>

      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Pipeline Status</h2>
          <button class="btn btn-primary" id="refresh-pipeline" style="padding: 0.5rem 1rem; font-size: 0.875rem;">🔄 Refresh</button>
        </div>
        <div id="pipeline-content" class="loading">Loading diagnostics...</div>
      </div>

      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Trigger Push-to-Start</h2>
        </div>
        <p style="color: var(--text-secondary); margin-bottom: 1rem;">
          Send a push-to-start Live Activity notification to registered devices.
          Select an event ID from the registrations above, or type one manually.
        </p>

        <div style="display: flex; flex-direction: column; gap: 0.75rem; max-width: 500px;">
          <div>
            <label style="display: block; font-weight: 600; margin-bottom: 0.25rem; font-size: 0.875rem;">Event ID</label>
            <input type="text" id="debug-event-id" placeholder="debug-fake-XXXXXXXX"
              style="width: 100%; padding: 0.5rem; border: 1px solid var(--border-color); border-radius: 0.375rem; background: var(--bg-color); color: var(--text-color); font-family: monospace;" />
          </div>
          <div style="display: flex; gap: 0.75rem;">
            <div style="flex: 1;">
              <label style="display: block; font-weight: 600; margin-bottom: 0.25rem; font-size: 0.875rem;">Home Team</label>
              <input type="text" id="debug-home-team" value="Debug Lions"
                style="width: 100%; padding: 0.5rem; border: 1px solid var(--border-color); border-radius: 0.375rem; background: var(--bg-color); color: var(--text-color);" />
            </div>
            <div style="flex: 1;">
              <label style="display: block; font-weight: 600; margin-bottom: 0.25rem; font-size: 0.875rem;">Away Team</label>
              <input type="text" id="debug-away-team" value="Debug Tigers"
                style="width: 100%; padding: 0.5rem; border: 1px solid var(--border-color); border-radius: 0.375rem; background: var(--bg-color); color: var(--text-color);" />
            </div>
          </div>
          <div style="display: flex; gap: 0.75rem; align-self: flex-start;">
            <button class="btn btn-primary" id="trigger-push-to-start">
              Send Push-to-Start
            </button>
            <button class="btn btn-primary" id="trigger-all-push-to-start" style="background: var(--success-color, #22c55e);">
              Start All Debug Games
            </button>
          </div>
        </div>

        <div id="debug-result" style="margin-top: 1rem;"></div>
      </div>

      <div class="card">
        <div class="card-header">
          <h2 class="card-title">How to Test</h2>
        </div>
        <ol style="color: var(--text-secondary); line-height: 1.8; padding-left: 1.25rem;">
          <li>On the iOS app: <strong>Settings → Developer → Live Activity Testing</strong></li>
          <li>Create a fake upcoming game → tap its menu → <strong>Auto-Follow</strong></li>
          <li>Wait for the registration to appear above (refresh if needed)</li>
          <li><strong>Force-quit the iOS app</strong></li>
          <li>Click the event ID above to select it, then tap <strong>Send Push-to-Start</strong></li>
          <li>A Live Activity should appear on the device lock screen</li>
        </ol>
      </div>
    `,(t=this.container.querySelector("#refresh-registrations"))==null||t.addEventListener("click",()=>this.fetchRegistrations()),(s=this.container.querySelector("#refresh-pipeline"))==null||s.addEventListener("click",()=>this.fetchDiagnostics()),(r=this.container.querySelector("#trigger-push-to-start"))==null||r.addEventListener("click",()=>{this.triggerPushToStart(this.container.querySelector("#trigger-push-to-start"))}),(a=this.container.querySelector("#trigger-all-push-to-start"))==null||a.addEventListener("click",()=>{this.triggerAllPushToStart(this.container.querySelector("#trigger-all-push-to-start"))}),this.fetchRegistrations(),this.fetchDiagnostics(),this.intervalId=setInterval(()=>{this.fetchRegistrations(),this.fetchDiagnostics()},1e4)}stop(){this.intervalId&&(clearInterval(this.intervalId),this.intervalId=null)}async fetchDiagnostics(){var t;const e=(t=this.container)==null?void 0:t.querySelector("#pipeline-content");if(e)try{const s=await D.getPushToStartDiagnostics();let r=`
        <div style="display: flex; gap: 0.75rem; flex-wrap: wrap; margin-bottom: 1rem;">
          ${s.system.map(a=>`
            <span class="badge ${a.ok?"success":"danger"}" style="padding: 0.375rem 0.75rem; font-size: 0.8rem;">
              ${a.ok?"✅":"❌"} ${a.name}: ${a.detail}
            </span>
          `).join("")}
        </div>
      `;if(s.tokens.length===0)r+='<div style="color: var(--text-secondary); font-size: 0.875rem;">No tokens registered — pipeline steps will appear here once a device registers.</div>';else for(const a of s.tokens)r+=`
            <div style="margin-bottom: 1rem; padding: 0.75rem; border: 1px solid var(--border-color); border-radius: 0.375rem;">
              <div style="font-weight: 600; margin-bottom: 0.5rem; font-family: monospace; font-size: 0.8rem;">${a.tokenPrefix}</div>
              <div style="display: flex; gap: 0.5rem; flex-wrap: wrap;">
                ${a.steps.map(i=>{const o={green:"#22c55e",yellow:"#eab308",red:"#ef4444"},l={green:"rgba(34,197,94,0.1)",yellow:"rgba(234,179,8,0.1)",red:"rgba(239,68,68,0.1)"};return`<span style="display: inline-flex; align-items: center; gap: 0.25rem; padding: 0.25rem 0.5rem; border-radius: 0.25rem; font-size: 0.75rem; background: ${l[i.status]||l.red}; color: ${o[i.status]||o.red}; border: 1px solid ${o[i.status]||o.red}30;">
                    <span style="width: 8px; height: 8px; border-radius: 50%; background: ${o[i.status]||o.red};"></span>
                    ${i.name}
                    <span style="opacity: 0.7; font-size: 0.7rem;">(${i.detail})</span>
                  </span>`}).join("")}
              </div>
            </div>
          `;e.innerHTML=r}catch(s){const r=s instanceof Error?s.message:"Unknown error";e.innerHTML=`
        <div style="color: var(--danger-color); font-size: 0.875rem;">
          Failed to load diagnostics: ${r}
        </div>
      `}}async fetchRegistrations(){var t;const e=(t=this.container)==null?void 0:t.querySelector("#registrations-content");if(e)try{const s=await D.getPushToStartRegistrations();if(s.totalTokens===0){e.innerHTML=`
          <div style="text-align: center; padding: 2rem; color: var(--text-secondary);">
            <div style="font-size: 2rem; margin-bottom: 0.5rem;">📭</div>
            <div>No push-to-start registrations found.</div>
            <div style="font-size: 0.875rem; margin-top: 0.25rem;">Create a fake game and auto-follow it in the iOS app first.</div>
          </div>
        `;return}let r=`
        <div style="font-size: 0.875rem; color: var(--text-secondary); margin-bottom: 0.75rem;">
          ${s.totalTokens} registered device(s). Click an event ID to select it for triggering.
        </div>
        <table>
          <thead>
            <tr>
              <th>Token</th>
              <th>Favorites</th>
              <th>Event IDs</th>
            </tr>
          </thead>
          <tbody>
      `;for(const a of s.registrations){const i=a.eventIDs.map(l=>`<button class="select-event-btn badge info" data-event-id="${l}"
            style="cursor: pointer; border: none; margin: 0.125rem;"
            title="Click to select">${l}</button>`).join(" "),o=a.favorites.map(l=>`<span class="badge success" style="margin: 0.125rem;">${l}</span>`).join(" ");r+=`
          <tr>
            <td><code style="font-size: 0.75rem;">${a.tokenPrefix}</code></td>
            <td>${o||'<span style="color: var(--text-secondary);">none</span>'}</td>
            <td>${i||'<span style="color: var(--text-secondary);">none</span>'}</td>
          </tr>
        `}r+="</tbody></table>",e.innerHTML=r,e.querySelectorAll(".select-event-btn").forEach(a=>{a.addEventListener("click",i=>{var l;const o=i.target.dataset.eventId;if(o){const c=(l=this.container)==null?void 0:l.querySelector("#debug-event-id");c&&(c.value=o,c.focus(),x(`Selected: ${o}`,"success"))}})})}catch(s){const r=s instanceof Error?s.message:"Unknown error";e.innerHTML=`
        <div style="text-align: center; padding: 2rem; color: var(--danger-color);">
          <div style="font-size: 2rem; margin-bottom: 0.5rem;">⚠️</div>
          <div>Failed to load registrations: ${r}</div>
        </div>
      `}}async triggerAllPushToStart(e){var i,o,l,c,d,p,m,u;const t=e.textContent;e.disabled=!0,e.textContent="Starting all...";const s=(i=this.container)==null?void 0:i.querySelector("#debug-result"),r=((c=(l=(o=this.container)==null?void 0:o.querySelector("#debug-home-team"))==null?void 0:l.value)==null?void 0:c.trim())||"Debug Lions",a=((m=(p=(d=this.container)==null?void 0:d.querySelector("#debug-away-team"))==null?void 0:p.value)==null?void 0:m.trim())||"Debug Tigers";try{const h=await D.getPushToStartRegistrations(),g=new Set;for(const k of h.registrations)for(const L of k.eventIDs)g.add(L);if(g.size===0){x("No event IDs found in registrations","error");return}let v=0;const E=[],T=[],b=[];for(const k of g)try{const L=await D.triggerDebugPushToStart(k,r,a);v+=L.notified,E.push(`${k}: ${L.notified} device(s)${L.reason?` (${L.reason})`:""}`),L.trace&&T.push(`--- ${k} ---
${L.trace}`),(u=L.errors)!=null&&u.length&&b.push(...L.errors.map(R=>`${k}: ${R}`))}catch(L){const R=L instanceof Error?L.message:"Unknown error";E.push(`${k}: failed (${R})`)}s&&(s.innerHTML=`
          <div style="padding: 1rem; border-radius: 0.375rem; background: ${v>0?"rgba(34,197,94,0.1)":"rgba(234,179,8,0.1)"};">
            <strong>${v>0?"✅":"⚠️"} Triggered ${g.size} event(s), notified ${v} device(s)</strong>
            <div style="margin-top: 0.5rem; font-family: monospace; font-size: 0.8rem; color: var(--text-secondary);">
              ${E.map(k=>`<div>${k}</div>`).join("")}
            </div>
            ${b.length?`<div style="margin-top: 0.5rem; color: var(--danger-color);"><strong>APNS Errors:</strong><pre style="margin: 0.25rem 0; font-size: 0.75rem; white-space: pre-wrap;">${b.join(`
`)}</pre></div>`:""}
            ${T.length?`<details style="margin-top: 0.75rem;"><summary style="cursor: pointer; font-size: 0.8rem; color: var(--text-secondary);">Server Trace</summary><pre style="margin-top: 0.5rem; padding: 0.75rem; background: var(--bg-color); border: 1px solid var(--border-color); border-radius: 0.25rem; font-size: 0.7rem; white-space: pre-wrap; overflow-x: auto; color: var(--text-secondary);">${T.join(`

`)}</pre></details>`:""}
          </div>
        `),x(`Started all: ${v} device(s) notified across ${g.size} event(s)`,v>0?"success":"error")}catch(h){const g=h instanceof Error?h.message:"Unknown error";s&&(s.innerHTML=`
          <div style="padding: 1rem; border-radius: 0.375rem; background: rgba(239,68,68,0.1); color: var(--danger-color);">
            <strong>❌ Failed:</strong> ${g}
          </div>
        `),x("Failed to trigger all push-to-starts","error")}finally{e.disabled=!1,e.textContent=t}}async triggerPushToStart(e){var o,l,c,d,p,m,u,h,g,v,E,T;const t=(c=(l=(o=this.container)==null?void 0:o.querySelector("#debug-event-id"))==null?void 0:l.value)==null?void 0:c.trim(),s=(m=(p=(d=this.container)==null?void 0:d.querySelector("#debug-home-team"))==null?void 0:p.value)==null?void 0:m.trim(),r=(g=(h=(u=this.container)==null?void 0:u.querySelector("#debug-away-team"))==null?void 0:h.value)==null?void 0:g.trim();if(!t){x("Event ID is required — select one from the registrations above","error");return}const a=e.textContent;e.disabled=!0,e.textContent="Sending...";const i=(v=this.container)==null?void 0:v.querySelector("#debug-result");try{const b=await D.triggerDebugPushToStart(t,s||"Debug Lions",r||"Debug Tigers");if(i){const k={no_registrations:"No push-to-start tokens found in Redis",apns_not_configured:"APNS not configured (missing APNSkeyID/TeamID env vars)",no_match:"Registrations exist but no favorites or event IDs matched"},L=b.reason?k[b.reason]||b.reason:"";i.innerHTML=`
          <div style="padding: 1rem; border-radius: 0.375rem; background: ${b.notified>0?"rgba(34,197,94,0.1)":"rgba(234,179,8,0.1)"};">
            <strong>${b.notified>0?"✅":"⚠️"} Notified ${b.notified} device(s)</strong>
            ${(E=b.tokens)!=null&&E.length?`<div style="margin-top: 0.5rem; font-family: monospace; font-size: 0.8rem; color: var(--text-secondary);">Tokens: ${b.tokens.join(", ")}</div>`:""}
            ${L?`<div style="margin-top: 0.5rem; color: var(--warning-color, #eab308); font-weight: 600;">${L}</div>`:""}
            ${(T=b.errors)!=null&&T.length?`<div style="margin-top: 0.5rem; color: var(--danger-color);"><strong>APNS Errors:</strong><pre style="margin: 0.25rem 0; font-size: 0.75rem; white-space: pre-wrap;">${b.errors.join(`
`)}</pre></div>`:""}
            ${b.trace?`<details style="margin-top: 0.75rem;"><summary style="cursor: pointer; font-size: 0.8rem; color: var(--text-secondary);">Server Trace</summary><pre style="margin-top: 0.5rem; padding: 0.75rem; background: var(--bg-color); border: 1px solid var(--border-color); border-radius: 0.25rem; font-size: 0.7rem; white-space: pre-wrap; overflow-x: auto; color: var(--text-secondary);">${b.trace}</pre></details>`:""}
          </div>
        `}x(`Push-to-start sent to ${b.notified} device(s)`,b.notified>0?"success":"error")}catch(b){const k=b instanceof Error?b.message:"Unknown error";i&&(i.innerHTML=`
          <div style="padding: 1rem; border-radius: 0.375rem; background: rgba(239,68,68,0.1); color: var(--danger-color);">
            <strong>❌ Request Failed:</strong> ${k}
            <div style="margin-top: 0.5rem; font-size: 0.875rem; color: var(--text-secondary);">Make sure the Vapor server is running.</div>
          </div>
        `),x("Failed to trigger push-to-start","error")}finally{e.disabled=!1,e.textContent=a}}}class us{constructor(){f(this,"container",null);f(this,"eventSource",null);f(this,"consoleEl",null);f(this,"autoScroll",!0)}render(e){this.container=e,this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Vapor Server</h2>
          <div style="display: flex; align-items: center; gap: 0.75rem;">
            <span id="server-badge" class="status-badge" style="padding: 0.25rem 0.75rem; border-radius: 999px; font-size: 0.75rem; font-weight: 700; text-transform: uppercase;">STOPPED</span>
            <span id="server-pid" style="font-size: 0.75rem; color: var(--text-secondary);"></span>
          </div>
        </div>

        <div style="display: flex; gap: 0.5rem; margin-bottom: 1rem; flex-wrap: wrap;">
          <button class="btn btn-primary" id="srv-start" style="padding: 0.5rem 1rem; font-size: 0.875rem;">Start</button>
          <button class="btn btn-primary" id="srv-stop" style="padding: 0.5rem 1rem; font-size: 0.875rem;" disabled>Stop</button>
          <button class="btn btn-primary" id="srv-restart" style="padding: 0.5rem 1rem; font-size: 0.875rem;" disabled>Restart</button>
          <a class="btn" id="srv-open-admin" href="http://localhost:8080/admin/" target="_blank" rel="noopener" style="padding: 0.5rem 1rem; font-size: 0.875rem; pointer-events: none; opacity: 0.5;">Open Admin Page ↗</a>
          <button class="btn" id="srv-force-kill" style="padding: 0.5rem 1rem; font-size: 0.875rem; background: #dc2626; color: white; display: none;">Force Kill Port 8080</button>
          <div style="margin-left: auto; display: flex; align-items: center; gap: 0.5rem;">
            <label style="font-size: 0.75rem; color: var(--text-secondary); display: flex; align-items: center; gap: 0.25rem;">
              <input type="checkbox" id="srv-autoscroll" checked /> Auto-scroll
            </label>
            <button class="btn" id="srv-clear" style="padding: 0.25rem 0.75rem; font-size: 0.75rem;">Clear</button>
          </div>
        </div>

        <div id="server-console" style="
          background: #0d1117;
          color: #c9d1d9;
          font-family: 'SF Mono', Menlo, Monaco, monospace;
          font-size: 0.75rem;
          line-height: 1.5;
          padding: 0.75rem;
          border-radius: 0.5rem;
          height: 500px;
          overflow-y: auto;
          white-space: pre-wrap;
          word-break: break-all;
        "></div>
      </div>
    `,this.consoleEl=document.getElementById("server-console"),document.getElementById("srv-start").addEventListener("click",()=>this.post("start")),document.getElementById("srv-stop").addEventListener("click",()=>this.post("stop")),document.getElementById("srv-restart").addEventListener("click",()=>this.post("restart")),document.getElementById("srv-force-kill").addEventListener("click",()=>this.post("force-kill")),document.getElementById("srv-clear").addEventListener("click",()=>{this.consoleEl&&(this.consoleEl.innerHTML="")}),document.getElementById("srv-autoscroll").addEventListener("change",t=>{this.autoScroll=t.target.checked}),this.loadHistory(),this.connectSSE(),this.checkExternalProcess()}stop(){var e;(e=this.eventSource)==null||e.close(),this.eventSource=null,this.container=null,this.consoleEl=null}async post(e){try{await fetch(`/__server/${e}`,{method:"POST"})}catch(t){console.error(`Server ${e} failed:`,t)}e==="force-kill"&&setTimeout(()=>this.checkExternalProcess(),500)}async loadHistory(){try{const t=await(await fetch("/__server/logs/history")).json();for(const s of t.lines)try{const r=JSON.parse(s);this.appendLine(r.line,r.stream)}catch{this.appendLine(s,"stdout")}}catch{}}connectSSE(){this.eventSource=new EventSource("/__server/logs"),this.eventSource.addEventListener("log",e=>{const t=JSON.parse(e.data);this.appendLine(t.line,t.stream)}),this.eventSource.addEventListener("state",e=>{const t=JSON.parse(e.data);this.updateState(t.state,t.pid,t.errorMessage)}),this.eventSource.onerror=()=>{}}appendLine(e,t){if(!this.consoleEl)return;const s=document.createElement("span");for(s.textContent=e+`
`,t==="stderr"&&(s.style.color="#f85149"),this.consoleEl.appendChild(s);this.consoleEl.childNodes.length>5e3;)this.consoleEl.removeChild(this.consoleEl.firstChild);this.autoScroll&&(this.consoleEl.scrollTop=this.consoleEl.scrollHeight)}updateState(e,t,s){const r=document.getElementById("server-badge"),a=document.getElementById("server-pid"),i=document.getElementById("srv-start"),o=document.getElementById("srv-stop"),l=document.getElementById("srv-restart");if(!r)return;const c={stopped:"#6b7280",building:"#f59e0b",running:"#22c55e",error:"#ef4444"};r.textContent=e.toUpperCase(),r.style.background=c[e]??"#6b7280",r.style.color="#fff",a&&(a.textContent=t?`PID ${t}`:""),i&&(i.disabled=e==="running"||e==="building"),o&&(o.disabled=e==="stopped"),l&&(l.disabled=e==="stopped");const d=document.getElementById("srv-open-admin");if(d){const p=e==="running";d.style.pointerEvents=p?"auto":"none",d.style.opacity=p?"1":"0.5"}s&&this.appendLine(`ERROR: ${s}`,"stderr")}async checkExternalProcess(){try{const t=await(await fetch("/__server/status")).json(),s=document.getElementById("srv-force-kill");if(!s)return;t.state==="stopped"?s.style.display="inline-block":s.style.display="none"}catch{}}}class gs{constructor(){f(this,"container",null);f(this,"ws",null);f(this,"entries",[]);f(this,"maxEntries",2e3);f(this,"paused",!1);f(this,"autoScroll",!0);f(this,"seenLabels",new Set);f(this,"filter",{level:"debug",labels:[],search:""});f(this,"searchDebounce",null)}render(e){this.container=e,this.entries=[],this.seenLabels=new Set,e.innerHTML=`
      <div class="logs-container">
        <div class="logs-toolbar">
          <div class="logs-toolbar-row">
            <div class="logs-level-filters">
              <button class="log-level-btn log-level-debug active" data-level="debug">DEBUG</button>
              <button class="log-level-btn log-level-info active" data-level="info">INFO</button>
              <button class="log-level-btn log-level-warning active" data-level="warning">WARN</button>
              <button class="log-level-btn log-level-error active" data-level="error">ERROR</button>
            </div>
            <input type="text" class="input logs-search" placeholder="Search logs..." id="logs-search" />
            <select class="select logs-label-select" id="logs-label-select" style="width: auto; min-width: 150px;">
              <option value="">All subsystems</option>
            </select>
            <div class="logs-actions">
              <button class="btn btn-secondary" id="logs-pause">Pause</button>
              <button class="btn btn-secondary" id="logs-clear">Clear</button>
              <span class="logs-count" id="logs-count">0 entries</span>
            </div>
          </div>
        </div>
        <div class="logs-list" id="logs-list"></div>
      </div>
    `,this.setupEventListeners(),this.connect()}stop(){this.disconnect()}setupEventListeners(){if(!this.container)return;this.container.querySelectorAll(".log-level-btn").forEach(i=>{i.addEventListener("click",()=>{i.classList.toggle("active"),this.updateMinLevel(),this.renderEntries()})});const e=this.container.querySelector("#logs-search");e==null||e.addEventListener("input",()=>{this.searchDebounce&&clearTimeout(this.searchDebounce),this.searchDebounce=setTimeout(()=>{this.filter.search=e.value,this.sendFilter(),this.renderEntries()},300)});const t=this.container.querySelector("#logs-label-select");t==null||t.addEventListener("change",()=>{this.filter.labels=t.value?[t.value]:[],this.sendFilter(),this.renderEntries()});const s=this.container.querySelector("#logs-pause");s==null||s.addEventListener("click",()=>{this.paused=!this.paused,s.textContent=this.paused?"Resume":"Pause"});const r=this.container.querySelector("#logs-clear");r==null||r.addEventListener("click",()=>{this.entries=[],this.renderEntries()});const a=this.container.querySelector("#logs-list");a==null||a.addEventListener("scroll",()=>{if(!a)return;const i=a;this.autoScroll=i.scrollHeight-i.scrollTop-i.clientHeight<50})}updateMinLevel(){var r;const e=["debug","info","warning","error"],t=(r=this.container)==null?void 0:r.querySelectorAll(".log-level-btn.active"),s=new Set;t==null||t.forEach(a=>{const i=a.dataset.level;i&&s.add(i)});for(const a of e)if(s.has(a)){this.filter.level=a,this.sendFilter();return}this.filter.level="error",this.sendFilter()}connect(){const t=`${window.location.protocol==="https:"?"wss:":"ws:"}//${window.location.host}/ws/logs`;try{this.ws=new WebSocket(t),this.ws.onmessage=s=>{if(!this.paused)try{const r=JSON.parse(s.data);r.type==="initial"&&Array.isArray(r.entries)?(this.entries=r.entries,r.entries.forEach(a=>this.seenLabels.add(a.label)),this.updateLabelSelect(),this.renderEntries()):r.type==="entry"&&r.entry&&this.addEntry(r.entry)}catch{}},this.ws.onclose=()=>{setTimeout(()=>{this.container&&this.connect()},3e3)}}catch{}}disconnect(){this.ws&&(this.ws.onclose=null,this.ws.close(),this.ws=null)}addEntry(e){var s;this.entries.push(e),this.entries.length>this.maxEntries&&(this.entries=this.entries.slice(-this.maxEntries));const t=!this.seenLabels.has(e.label);if(this.seenLabels.add(e.label),t&&this.updateLabelSelect(),this.matchesClientFilter(e)){const r=(s=this.container)==null?void 0:s.querySelector("#logs-list");r&&(r.appendChild(this.createEntryElement(e)),this.autoScroll&&(r.scrollTop=r.scrollHeight))}this.updateCount()}matchesClientFilter(e){var l;const t=["trace","debug","info","notice","warning","error","critical"],s=t.indexOf(e.level),r=t.indexOf(this.filter.level);if(s<r)return!1;const a=(l=this.container)==null?void 0:l.querySelectorAll(".log-level-btn.active"),i=new Set;a==null||a.forEach(c=>{const d=c.dataset.level;d&&i.add(d)});const o=e.level==="notice"?"info":e.level;return!(!i.has(o)||this.filter.labels.length>0&&!this.filter.labels.includes(e.label)||this.filter.search&&!e.message.toLowerCase().includes(this.filter.search.toLowerCase())&&!e.label.toLowerCase().includes(this.filter.search.toLowerCase()))}renderEntries(){var r;const e=(r=this.container)==null?void 0:r.querySelector("#logs-list");if(!e)return;const t=this.entries.filter(a=>this.matchesClientFilter(a)),s=document.createDocumentFragment();for(const a of t)s.appendChild(this.createEntryElement(a));e.innerHTML="",e.appendChild(s),this.autoScroll&&(e.scrollTop=e.scrollHeight),this.updateCount()}createEntryElement(e){const t=document.createElement("div");t.className=`log-entry log-level-${e.level}`;const s=new Date(e.timestamp).toLocaleTimeString("en-US",{hour12:!1,hour:"2-digit",minute:"2-digit",second:"2-digit",fractionalSecondDigits:3}),r=e.level.toUpperCase().padEnd(5),a=Object.keys(e.metadata).length>0?`<span class="log-metadata">${Object.entries(e.metadata).map(([i,o])=>`${i}=${o}`).join(" ")}</span>`:"";return t.innerHTML=`<span class="log-time">${s}</span><span class="log-level-badge log-badge-${e.level}">${r}</span><span class="log-label">${e.label}</span><span class="log-separator">│</span><span class="log-message">${this.escapeHtml(e.message)}</span>${a}`,Object.keys(e.metadata).length>0&&(t.style.cursor="pointer",t.addEventListener("click",()=>{const i=t.querySelector(".log-metadata-expanded");if(i)i.remove();else{const o=document.createElement("div");o.className="log-metadata-expanded",o.textContent=JSON.stringify(e.metadata,null,2),t.appendChild(o)}})),t}escapeHtml(e){const t=document.createElement("div");return t.textContent=e,t.innerHTML}updateLabelSelect(){var r;const e=(r=this.container)==null?void 0:r.querySelector("#logs-label-select");if(!e)return;const t=e.value,s=Array.from(this.seenLabels).sort();e.innerHTML='<option value="">All subsystems</option>'+s.map(a=>`<option value="${a}"${a===t?" selected":""}>${a}</option>`).join("")}updateCount(){var s,r,a;const e=(s=this.container)==null?void 0:s.querySelector("#logs-count");if(!e)return;const t=((a=(r=this.container)==null?void 0:r.querySelector("#logs-list"))==null?void 0:a.children.length)??0;e.textContent=`${t} / ${this.entries.length} entries`}sendFilter(){var e;((e=this.ws)==null?void 0:e.readyState)===WebSocket.OPEN&&this.ws.send(JSON.stringify({type:"filter",level:this.filter.level,labels:this.filter.labels.length>0?this.filter.labels:void 0,search:this.filter.search||void 0}))}}class ps{constructor(){f(this,"container",null);f(this,"target","prod");f(this,"loading",!1);f(this,"lastResponse",null);f(this,"lastRunAt",null)}render(e){var s;this.container=e,this.container.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Parity Check</h2>
          <div style="display: flex; gap: 0.5rem; align-items: center;">
            <select id="parity-target" style="padding: 0.45rem 0.75rem; border-radius: 0.375rem; border: 1px solid var(--border-color); background: var(--bg-color); color: var(--text-color);">
              <option value="prod">Target: Prod</option>
              <option value="dev">Target: Dev (Tailscale)</option>
            </select>
            <button class="btn btn-primary" id="parity-run" style="padding: 0.5rem 1rem; font-size: 0.875rem;">Run Comparison</button>
          </div>
        </div>
        <p style="color: var(--text-secondary); margin-bottom: 1rem;">
          Compares this server's responses to the selected target for a fixed set of endpoints.
          Timestamp / volatile fields are stripped before diffing so live-scoreboard noise doesn't count.
        </p>
        <div id="parity-content"></div>
      </div>
    `;const t=this.container.querySelector("#parity-target");t&&t.addEventListener("change",()=>{this.target=t.value}),(s=this.container.querySelector("#parity-run"))==null||s.addEventListener("click",()=>this.runCheck()),this.renderBody()}stop(){}async runCheck(){if(!this.loading){this.loading=!0,this.renderBody();try{const e=await fetch(`/api/admin/parity?target=${encodeURIComponent(this.target)}`,{headers:{Accept:"application/json"}});if(!e.ok)throw new Error(`HTTP ${e.status} ${e.statusText}`);this.lastResponse=await e.json(),this.lastRunAt=new Date,x(`Parity: ${this.lastResponse.matches} match, ${this.lastResponse.mismatches} mismatch, ${this.lastResponse.errors} error`,this.lastResponse.mismatches+this.lastResponse.errors===0?"success":"error")}catch(e){const t=e instanceof Error?e.message:String(e);x(`Parity check failed: ${t}`,"error"),this.lastResponse=null}finally{this.loading=!1,this.renderBody()}}}renderBody(){var a;const e=(a=this.container)==null?void 0:a.querySelector("#parity-content");if(!e)return;if(this.loading){e.innerHTML='<div class="loading">Comparing…</div>';return}if(!this.lastResponse){e.innerHTML='<div style="color: var(--text-secondary); font-size: 0.875rem;">Click "Run Comparison" to fetch.</div>';return}const t=this.lastResponse,s=`
      <div style="display: flex; gap: 1.5rem; margin-bottom: 1rem; font-size: 0.875rem; color: var(--text-secondary);">
        <div><strong style="color: var(--text-color);">Local:</strong> <code>${Z(t.localBase)}</code></div>
        <div><strong style="color: var(--text-color);">Target:</strong> <code>${Z(t.targetBase)}</code></div>
        ${this.lastRunAt?`<div>ran at ${this.lastRunAt.toLocaleTimeString()}</div>`:""}
      </div>
      <div style="display: flex; gap: 0.75rem; margin-bottom: 1rem;">
        <span class="badge" style="background: rgba(34,197,94,0.15); color: #16a34a; padding: 0.25rem 0.6rem; border-radius: 999px; font-weight: 600; font-size: 0.85rem;">${t.matches} match</span>
        <span class="badge" style="background: rgba(234,179,8,0.15); color: #ca8a04; padding: 0.25rem 0.6rem; border-radius: 999px; font-weight: 600; font-size: 0.85rem;">${t.mismatches} mismatch</span>
        <span class="badge" style="background: rgba(239,68,68,0.15); color: #dc2626; padding: 0.25rem 0.6rem; border-radius: 999px; font-weight: 600; font-size: 0.85rem;">${t.errors} error</span>
      </div>
    `,r=t.results.map(i=>{const o=i.match?"✓":i.localStatus===200&&i.targetStatus===200?"≠":"⚠",l=i.match?"#16a34a":i.localStatus===200&&i.targetStatus===200?"#ca8a04":"#dc2626",c=i.diff?`<div style="color: var(--text-secondary); font-size: 0.8rem; margin-top: 0.25rem;">${Z(i.diff)}</div>`:"";return`
        <div style="border-bottom: 1px solid var(--border-color); padding: 0.6rem 0;">
          <div style="display: flex; justify-content: space-between; align-items: center; gap: 1rem;">
            <div style="display: flex; gap: 0.5rem; align-items: center; min-width: 0;">
              <span style="color: ${l}; font-weight: 700; font-size: 1.05rem;">${o}</span>
              <code style="font-size: 0.85rem; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;">${Z(i.endpoint)}</code>
            </div>
            <div style="color: var(--text-secondary); font-size: 0.8rem; white-space: nowrap;">
              ${i.localStatus}/${i.targetStatus} · ${Te(i.localBytes)}/${Te(i.targetBytes)}
            </div>
          </div>
          ${c}
        </div>
      `}).join("");e.innerHTML=s+r}}function Z(n){return n.replace(/[&<>"']/g,e=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"})[e])}function Te(n){return n<1024?`${n}B`:n<1024*1024?`${(n/1024).toFixed(1)}KB`:`${(n/(1024*1024)).toFixed(1)}MB`}class fs{constructor(){f(this,"container",null)}render(e){var t;this.container=e,e.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">World Cup 2026 Status</h2>
          <button class="btn btn-primary" id="wc-refresh" style="padding: 0.5rem 1rem; font-size: 0.875rem;">Refresh</button>
        </div>
        <p style="color: var(--text-secondary); margin-bottom: 1rem;">
          Verifies the World Cup enrichment pipeline (group standings, knockout bracket, Golden Boot).
          Group count should be 12 once the 2026 group draw is published.
        </p>
        <div id="wc-content">Loading…</div>
      </div>
    `,(t=e.querySelector("#wc-refresh"))==null||t.addEventListener("click",()=>this.load()),this.load()}stop(){}async load(){var c,d,p;const e=(c=this.container)==null?void 0:c.querySelector("#wc-content");if(!e)return;e.innerHTML="Loading…";const[t,s,r]=await Promise.all([this.fetchJSON("/v2025/standings/4429"),this.fetchJSON("/v2025/worldcup/bracket"),this.fetchJSON("/v2025/worldcup/scorers")]),a=((p=(d=t==null?void 0:t.standings)==null?void 0:d.children)==null?void 0:p.filter(m=>{var u,h;return(((h=(u=m.standings)==null?void 0:u.entries)==null?void 0:h.length)??0)>0}))??[],i=(s==null?void 0:s.rounds)??[],o=i.reduce((m,u)=>{var h;return m+(((h=u.matches)==null?void 0:h.length)??0)},0),l=r??[];e.innerHTML=`
      <div style="display: grid; grid-template-columns: repeat(auto-fit, minmax(160px, 1fr)); gap: 1rem; margin-bottom: 1rem;">
        ${this.stat("Groups",`${a.length}`,a.length===12?"ok":a.length>0?"warn":"bad")}
        ${this.stat("Bracket rounds",`${i.length}`,i.length>0?"ok":"warn")}
        ${this.stat("Knockout matches",`${o}`,o>0?"ok":"warn")}
        ${this.stat("Third place",s!=null&&s.thirdPlacePlayoff?"yes":"no",s!=null&&s.thirdPlacePlayoff?"ok":"warn")}
        ${this.stat("Top scorers",`${l.length}`,l.length>0?"ok":"warn")}
      </div>
      ${this.groupsTable(a)}
      ${this.roundsTable(i)}
      ${this.scorersTable(l)}
    `}async fetchJSON(e){try{const t=await fetch(e,{headers:{"Content-Type":"application/json"}});return t.ok?await t.json():null}catch{return null}}stat(e,t,s){return`
      <div style="border: 1px solid var(--border-color); border-radius: 0.5rem; padding: 0.75rem;">
        <div style="font-size: 0.75rem; color: var(--text-secondary); text-transform: uppercase;">${e}</div>
        <div style="font-size: 1.5rem; font-weight: 700; color: ${s==="ok"?"var(--success-color, #1f8b3f)":s==="warn"?"var(--warning-color, #b8860b)":"var(--error-color, #d63b2f)"};">${t}</div>
      </div>
    `}groupsTable(e){return e.length===0?"":`<h3 style="margin-top:1rem;">Groups</h3><ul style="color: var(--text-secondary);">${e.map(s=>{var r,a;return`<li>${s.name??"Group"} — ${((a=(r=s.standings)==null?void 0:r.entries)==null?void 0:a.length)??0} teams</li>`}).join("")}</ul>`}roundsTable(e){return e.length===0?"":`<h3 style="margin-top:1rem;">Bracket</h3><ul style="color: var(--text-secondary);">${e.map(s=>{var r;return`<li>${s.roundName} — ${((r=s.matches)==null?void 0:r.length)??0} matches</li>`}).join("")}</ul>`}scorersTable(e){return e.length===0?"":`<h3 style="margin-top:1rem;">Golden Boot</h3><ol style="color: var(--text-secondary);">${e.slice(0,10).map(s=>`<li>${s.rank}. ${s.playerName} (${s.teamName}) — ${s.goals}</li>`).join("")}</ol>`}}const ys=["gate_hit","paywall_shown","paywall_dismissed","purchase_completed","trial_started","pro_activated","paywall_plan_selected","paywall_purchase_started","paywall_purchase_cancelled","paywall_purchase_failed","paywall_restore","activation_first_favorite","activation_notifications_enabled","ad_upsell_tapped","rating_prompt_shown","rating_prompt_requested","rating_moment_noted","rate_row_tapped","app_active"],vs=["appstore","testflight","debug","unknown","all","legacy"],bs={appstore:"App Store",testflight:"TestFlight",debug:"Debug builds",unknown:"Unknown (pre-channel builds)",all:"All channels",legacy:"Legacy (pre-channel counters)"},ke=["appstore","testflight","debug","unknown"],ws=["monthly","annual","lifetime"],Le={ios:"iOS",macos:"Mac",watchos:"Apple Watch",other:"Unknown"};class $s{constructor(){f(this,"container",null);f(this,"days",14);f(this,"channel","appstore")}render(e){var a;this.container=e;const t=vs.map(i=>`<option value="${i}"${i===this.channel?" selected":""}>${bs[i]}</option>`).join("");e.innerHTML=`
      <div class="card">
        <div class="card-header">
          <h2 class="card-title">Monetization Funnel</h2>
          <div style="display:flex; gap:0.5rem; align-items:center;">
            <select id="funnel-channel" style="padding:0.4rem 0.6rem; border-radius:6px;">${t}</select>
            <select id="funnel-range" style="padding:0.4rem 0.6rem; border-radius:6px;">
              <option value="7">Last 7 days</option>
              <option value="14" selected>Last 14 days</option>
              <option value="30">Last 30 days</option>
            </select>
            <button class="btn btn-primary" id="funnel-refresh" style="padding:0.5rem 1rem; font-size:0.875rem;">Refresh</button>
          </div>
        </div>
        <p style="color: var(--text-secondary); margin-bottom: 1rem;">
          Client telemetry over the selected window. Event counters retain ~30 days;
          active-user and unique-install sets retain ~90 days.
        </p>
        <div id="funnel-body">Loading…</div>
      </div>
    `;const s=e.querySelector("#funnel-range");s.addEventListener("change",()=>{this.days=parseInt(s.value,10)||14,this.load()});const r=e.querySelector("#funnel-channel");r.addEventListener("change",()=>{this.channel=r.value,this.load()}),(a=e.querySelector("#funnel-refresh"))==null||a.addEventListener("click",()=>this.load()),this.load()}async load(){var t;const e=(t=this.container)==null?void 0:t.querySelector("#funnel-body");if(e){e.innerHTML="Loading…";try{const s=await D.getTelemetry(this.days);e.innerHTML=this.renderBody(s)}catch(s){e.innerHTML=`<div class="badge danger">Failed to load telemetry: ${s instanceof Error?s.message:String(s)}</div>`}}}windowDays(e){const t=[];for(let s=e-this.days+1;s<=e;s++)t.push(String(s));return t}sumDays(e,t){return e?t.reduce((s,r)=>s+(e[r]||0),0):0}sources(e){const t=e.counters||{},s=e.channels||{};switch(this.channel){case"legacy":return[t];case"all":return[t,...ke.map(r=>s[r]||{})];default:return[s[this.channel]||{}]}}sum(e,t){const s=this.sources(e),r={};for(const a of ys)r[a]=s.reduce((i,o)=>i+this.sumDays(o[`client.${a}`],t),0);return r}breakouts(e,t,s){var i,o;const r=this.channel==="all"?ke:this.channel==="legacy"?[]:[this.channel],a={};for(const l of r){const c=((o=(i=e.dimensions)==null?void 0:i[l])==null?void 0:o[`client.${t}`])||{};for(const[d,p]of Object.entries(c))a[d]=(a[d]||0)+this.sumDays(p,s)}return Object.entries(a).filter(([,l])=>l>0).sort((l,c)=>c[1]-l[1])}pct(e,t){return t<=0?"—":`${(e/t*100).toFixed(1)}%`}renderBody(e){const t=this.windowDays(e.today),s=this.sum(e,t),r=s.purchase_completed+s.trial_started,a=[{label:"Pro gate hit",value:s.gate_hit,note:"user blocked by a Pro feature"},{label:"Paywall shown",value:s.paywall_shown,note:this.pct(s.paywall_shown,s.gate_hit)+" of gate hits"},{label:"Purchase or trial",value:r,note:this.pct(r,s.paywall_shown)+" of paywalls"}],i=this.renderBars(a),o=(l,c,d="")=>`
      <div class="stat-card">
        <div class="stat-value">${typeof c=="number"?c.toLocaleString():c}</div>
        <div class="stat-label">${l}${d?` <span style="color:var(--text-secondary)">(${d})</span>`:""}</div>
      </div>`;return`
      ${this.renderActiveUsers(e)}

      ${this.renderWatch(e,t)}

      ${this.renderActivation(e)}

      ${this.renderFeatureReach(e)}

      <h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Funnel (events)</h3>
      <div style="max-width:680px; margin-bottom:1.5rem;">${i}</div>

      ${this.renderPerUser(e)}

      <h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Conversion (events)</h3>
      <div class="stats-grid" style="margin-bottom:1.5rem;">
        ${o("Gate → Paywall",s.paywall_shown,this.pct(s.paywall_shown,s.gate_hit))}
        ${o("Paywall → Buy/Trial",r,this.pct(r,s.paywall_shown))}
        ${o("Purchases",s.purchase_completed)}
        ${o("Trials started",s.trial_started)}
        ${o("Restores / other devices",s.pro_activated)}
        ${o("Paywall dismissed",s.paywall_dismissed,this.pct(s.paywall_dismissed,s.paywall_shown))}
        ${o("Ad “remove ads” taps",s.ad_upsell_tapped)}
      </div>

      ${this.renderPaywall(e,t,s)}

      ${this.renderBreakouts(e,t)}

      <h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Activation & engagement</h3>
      <div class="stats-grid">
        ${o("First favorite added",s.activation_first_favorite)}
        ${o("Notifications enabled",s.activation_notifications_enabled)}
        ${o("app_active pings",s.app_active)}
      </div>

      ${this.renderRatings(e,t,s)}
    `}renderBars(e){const t=Math.max(1,...e.map(s=>s.value));return e.map(s=>{const r=Math.max(2,Math.round(s.value/t*100));return`
          <div style="margin-bottom:0.85rem;">
            <div style="display:flex; justify-content:space-between; font-size:0.85rem; margin-bottom:0.25rem;">
              <span><strong>${s.label}</strong></span>
              <span style="color:var(--text-secondary);">${s.value.toLocaleString()} · ${s.note}</span>
            </div>
            <div style="background:var(--bg-secondary, #1e1e1e); border-radius:6px; overflow:hidden;">
              <div style="width:${r}%; background:var(--accent, #3b82f6); height:22px; border-radius:6px;"></div>
            </div>
          </div>`}).join("")}renderActiveUsers(e){var l;if(this.channel==="legacy")return"";const t=(l=e.activeUsers)==null?void 0:l[this.channel];if(!t)return"";const s=(c,d,p="")=>`
      <div class="stat-card">
        <div class="stat-value">${typeof d=="number"?d.toLocaleString():d}</div>
        <div class="stat-label">${c}${p?` <span style="color:var(--text-secondary)">(${p})</span>`:""}</div>
      </div>`,r=Object.entries(t.byPlatform||{}).filter(([,c])=>c.mau>0).map(([c,d])=>`<tr><td>${Le[c]||c}</td><td>${d.dau}</td><td>${d.wau}</td><td>${d.mau}</td></tr>`).join(""),a=Object.entries(t.daily||{}).sort((c,d)=>Number(c[0])-Number(d[0])),i=Math.max(1,...a.map(([,c])=>c)),o=a.map(([c,d])=>{const p=new Date(Number(c)*864e5).toISOString().slice(5,10),m=Math.max(2,Math.round(d/i*48));return`<div title="${p}: ${d}" style="flex:1; display:flex; flex-direction:column; justify-content:flex-end; align-items:center;">
            <div style="width:100%; height:${m}px; background:var(--accent, #3b82f6); border-radius:3px 3px 0 0;"></div>
          </div>`}).join("");return`
      <h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Active users (unique installs, UTC days; iPhone/iPad/Mac — the watch is counted separately below)</h3>
      <div class="stats-grid" style="margin-bottom:1rem;">
        ${s("DAU",t.total.dau,"today, partial")}
        ${s("WAU",t.total.wau,"7 days")}
        ${s("MAU",t.total.mau,"30 days")}
        ${s("WAU / MAU",this.pct(t.total.wau,t.total.mau),"stickiness")}
      </div>
      <div style="display:flex; gap:2px; height:52px; max-width:680px; margin-bottom:0.5rem;">${o}</div>
      ${r?`<table style="max-width:420px; margin-bottom:1.5rem;">
              <thead><tr><th>Platform</th><th>DAU</th><th>WAU</th><th>MAU</th></tr></thead>
              <tbody>${r}</tbody>
            </table>`:'<p style="color:var(--text-secondary); margin-bottom:1.5rem;">No app_active pings yet for this channel.</p>'}
    `}renderWatch(e,t){var h,g,v,E;if(this.channel==="legacy")return"";const s=(h=e.activeUsers)==null?void 0:h[this.channel],r=(g=s==null?void 0:s.byPlatform)==null?void 0:g.watchos,a=this.sources(e),i=T=>a.reduce((b,k)=>b+this.sumDays(k[`client.${T}`],t),0),o=i("watch_opened");if(!r&&o===0)return"";const l=(T,b,k="")=>`
      <div class="stat-card">
        <div class="stat-value">${typeof b=="number"?b.toLocaleString():b}</div>
        <div class="stat-label">${T}${k?` <span style="color:var(--text-secondary)">(${k})</span>`:""}</div>
      </div>`,c=Object.entries((s==null?void 0:s.watchDaily)||{}).sort((T,b)=>Number(T[0])-Number(b[0])),d=Math.max(1,...c.map(([,T])=>T)),p=c.map(([T,b])=>{const k=new Date(Number(T)*864e5).toISOString().slice(5,10),L=Math.max(2,Math.round(b/d*36));return`<div title="${k}: ${b}" style="flex:1; display:flex; flex-direction:column; justify-content:flex-end;">
            <div style="width:100%; height:${L}px; background:var(--success, #22c55e); border-radius:3px 3px 0 0;"></div>
          </div>`}).join(""),m=(T,b)=>{if(b.length===0)return"";const k=b.map(([L,R])=>`<tr><td>${L.split("=").slice(1).join("=")}</td><td>${R.toLocaleString()}</td></tr>`).join("");return`<table style="max-width:320px; margin-bottom:1rem;">
          <thead><tr><th>${T}</th><th>Count</th></tr></thead><tbody>${k}</tbody>
        </table>`},u=((E=(v=e.uniqueInstalls)==null?void 0:v[this.channel])==null?void 0:E["client.watch_opened"])||0;return`
      <h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Apple Watch</h3>
      <div class="stats-grid" style="margin-bottom:1rem;">
        ${l("Watch DAU",(r==null?void 0:r.dau)||0,"today, partial")}
        ${l("Watch WAU",(r==null?void 0:r.wau)||0,"7 days")}
        ${l("Watch MAU",(r==null?void 0:r.mau)||0,"30 days")}
        ${l("Watch / app MAU",this.pct((r==null?void 0:r.mau)||0,(s==null?void 0:s.total.mau)||0),"watch reach")}
        ${l("Watch opens",o,`${u.toLocaleString()} installs`)}
        ${l("Games opened",i("watch_game_opened"))}
        ${l("Complication taps",i("complication_tapped"))}
        ${l("Background score alerts",i("watch_score_alert"))}
      </div>
      ${c.length?`<div style="display:flex; gap:2px; height:40px; max-width:680px; margin-bottom:0.75rem;">${p}</div>`:""}
      <div style="display:flex; gap:1.5rem; flex-wrap:wrap; margin-bottom:1rem;">
        ${m("Game opened: sport",this.breakouts(e,"watch_game_opened",t))}
        ${m("Complication family",this.breakouts(e,"complication_tapped",t))}
        ${m("Score alert: sport",this.breakouts(e,"watch_score_alert",t))}
      </div>
    `}renderActivation(e){var u,h;if(this.channel==="legacy")return"";const t=((u=e.uniqueInstalls)==null?void 0:u[this.channel])||{},s=e.activationFunnel||[],r=t["cohort.installs"]||0,a={activation_onboarding_started:"Onboarding started",activation_onboarding_completed:"Onboarding completed",activation_first_favorite:"First favorite",activation_notifications_granted:"Notifications allowed",activation_notifications_denied:"Notifications denied",activation_first_reminder_set:"First reminder set",activation_first_live_activity:"First Live Activity",activation_widget_installed:"Widget installed",activation_first_game_detail_opened:"First game detail opened"},o=[{label:"New installs",value:r}].concat(s.map(g=>({label:a[g]||g,value:t[`client.${g}`]||0}))).map(g=>`<tr><td>${g.label}</td><td>${g.value.toLocaleString()}</td><td>${g.label==="New installs"?"":this.pct(g.value,r)}</td></tr>`).join(""),l=this.breakouts(e,"activation_onboarding_completed",this.windowDays(e.today)).map(([g,v])=>`${g.split("=").slice(1).join("=")}: ${v}`).join(" · "),c=["d1","d7","d14","d30"],d=((h=e.retention)==null?void 0:h[this.channel])||[],p=(g,v)=>{if(!(v in g.retained))return'<td style="color:var(--text-secondary)">—</td>';const E=g.retained[v],T=g.complete[v]?"":' <span style="color:var(--text-secondary)" title="still filling in">…</span>';return`<td>${this.pct(E,g.installs)} <span style="color:var(--text-secondary)">(${E})</span>${T}</td>`},m=d.map(g=>`<tr><td>${new Date(g.weekStart*864e5).toISOString().slice(0,10)}</td><td>${g.installs.toLocaleString()}</td>${c.map(E=>p(g,E)).join("")}</tr>`).join("");return`
      <h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Activation (new installs, install-once events, ${e.windowDays}d)</h3>
      <table style="max-width:520px; margin-bottom:0.5rem;">
        <thead><tr><th>Step</th><th>Installs</th><th>% of new</th></tr></thead>
        <tbody>${o}</tbody>
      </table>
      ${l?`<p style="color:var(--text-secondary); margin-bottom:1rem;">Sports picked at onboarding: ${l}</p>`:""}

      <h3 style="margin:1rem 0 0.75rem; font-size:0.95rem;">Retention by install week (active exactly N days after install, UTC)</h3>
      ${m?`<table style="max-width:680px; margin-bottom:0.5rem;">
              <thead><tr><th>Week of</th><th>Installs</th><th>D1</th><th>D7</th><th>D14</th><th>D30</th></tr></thead>
              <tbody>${m}</tbody>
            </table>
            <p style="color:var(--text-secondary); margin-bottom:1.5rem;">… = some install days in the week haven't reached that mark yet. Upgraded (legacy) installs are excluded.</p>`:'<p style="color:var(--text-secondary); margin-bottom:1.5rem;">No retention data (server predates cohorts).</p>'}

      ${this.renderTeamPickRetention(e,d.length)}
    `}renderTeamPickRetention(e,t){const s=e.segmentRetention,r=e.segments||[];if(!s||r.length===0)return"";const a={team:"Follows a team",league:"Leagues only"},i={appstore:"App Store",testflight:"TestFlight",debug:"Debug",all:"All"},o=["d1","d7","d14"],l=["appstore"].concat(this.channel!=="appstore"&&s[this.channel]?[this.channel]:[]),c=u=>`<span style="color:var(--text-secondary)">${u}</span>`,d=(u,h)=>{let g=0,v=0;for(const E of u)E.complete[h]&&(g+=E.retained[h]||0,v+=E.installs);return v>0?`${this.pct(g,v)} ${c(`(${g}/${v})`)}`:c("—")},p=u=>u&&u.installs>0?`${(u.activeDays/u.installs).toFixed(1)} ${c(`(${u.installs})`)}`:c("—"),m=l.map(u=>{var R,O;const h=s[u]||[],g=((R=e.segmentActivity)==null?void 0:R[u])||{},v=r.map(F=>{var z,N;const y=h.map(H=>H.segments[F]).filter(H=>!!H),A=y.reduce((H,re)=>H+re.installs,0);return`<tr><td>${a[F]||F}</td><td>${A.toLocaleString()}</td>${o.map(H=>`<td>${d(y,H)}</td>`).join("")}<td>${p((z=g[F])==null?void 0:z.week)}</td><td>${p((N=g[F])==null?void 0:N.month)}</td></tr>`}).join(""),E=h.reduce((F,y)=>F+y.segmented,0),T=h.reduce((F,y)=>F+y.both,0),k=(((O=e.retention)==null?void 0:O[u])||[]).reduce((F,y)=>F+y.installs,0),L=Math.max(k-E,0);return`
        <p style="margin:0.75rem 0 0.25rem;"><strong>${i[u]||u}</strong></p>
        <table style="max-width:760px; margin-bottom:0.25rem;">
          <thead><tr><th>Segment</th><th>Installs</th><th>D1</th><th>D7</th><th>D14</th><th>Active days / install, 7d</th><th>28d</th></tr></thead>
          <tbody>${v}</tbody>
        </table>
        <p style="color:var(--text-secondary); margin-bottom:0.5rem;">${T} changed segment (counted in both) · ${L} of ${k} new installs never sent a segment (left in onboarding, or a pre-3.9 build).</p>`});return`
      <h3 style="margin:1rem 0 0.25rem; font-size:0.95rem;">Retention by team pick (last ${t} install weeks)</h3>
      <p style="color:var(--text-secondary); margin-bottom:0.25rem;">Segment = follows at least one team when the app pings that day (3.9+). D-N pools only weeks whose mark is final. Active days / install counts every install (existing users too) over complete UTC days; the number in brackets is installs.</p>
      ${m.join("")}
      <div style="margin-bottom:1.5rem;"></div>
    `}renderFeatureReach(e){var c,d,p;if(this.channel==="legacy")return"";const t=(c=e.featureReach)==null?void 0:c[this.channel],s=e.reachFeatures||[];if(!t||s.length===0)return"";const r=(p=(d=e.activeUsers)==null?void 0:d[this.channel])==null?void 0:p.total,a=(r==null?void 0:r.wau)||0,i=(r==null?void 0:r.mau)||0,o={game_detail:"Game detail",browse:"Browse tab",calendar:"Calendar tab",team_page:"Team page",league_hub:"League Hub",match_centre:"Soccer match centre",playoff_bracket:"Playoff bracket",fantasy:"Fantasy",themes:"Settings › Themes",share_card:"Share card (shared)",menu_bar:"Mac menu bar extra"};return`
      <h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Feature reach (unique installs that opened it)</h3>
      <table style="max-width:680px; margin-bottom:0.5rem;">
        <thead><tr><th>Feature</th><th>7d</th><th>of WAU</th><th>30d</th><th>of MAU</th><th></th></tr></thead>
        <tbody>${s.map(m=>({f:m,r:t[m]||{d7:0,d30:0}})).sort((m,u)=>u.r.d30-m.r.d30||u.r.d7-m.r.d7).map(({f:m,r:u})=>{const h=i>0?u.d30/i:0,g=Math.max(u.d30>0?2:0,Math.round(h*100));return`<tr>
            <td>${o[m]||m}</td>
            <td>${u.d7.toLocaleString()}</td><td style="color:var(--text-secondary)">${this.pct(u.d7,a)}</td>
            <td>${u.d30.toLocaleString()}</td><td style="color:var(--text-secondary)">${this.pct(u.d30,i)}</td>
            <td style="width:160px;"><div style="background:var(--bg-secondary, #1e1e1e); border-radius:4px; overflow:hidden;">
              <div style="width:${g}%; background:var(--accent, #3b82f6); height:10px;"></div></div></td>
          </tr>`}).join("")}</tbody>
      </table>
      <p style="color:var(--text-secondary); margin-bottom:1.5rem;">Sent once per feature per install per UTC day, from 3.8 builds on (older builds report nothing, so early numbers undercount). Mac menu bar is Mac-only; Fantasy and brackets are seasonal.</p>
    `}renderPerUser(e){var l,c,d;if(this.channel==="legacy")return"";const t=(l=e.uniqueInstalls)==null?void 0:l[this.channel];if(!t)return"";const s=p=>t[`client.${p}`]||0,r=s("paywall_shown"),a=s("purchase_or_trial"),i=((d=(c=e.activeUsers)==null?void 0:c[this.channel])==null?void 0:d.total.mau)||0,o=(p,m,u="")=>`
      <div class="stat-card">
        <div class="stat-value">${m.toLocaleString()}</div>
        <div class="stat-label">${p}${u?` <span style="color:var(--text-secondary)">(${u})</span>`:""}</div>
      </div>`;return`
      <h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Per-user conversion (unique installs, ${e.windowDays}d)</h3>
      <div class="stats-grid" style="margin-bottom:1.5rem;">
        ${o("Users hitting a gate",s("gate_hit"))}
        ${o("Users shown paywall",r,this.pct(r,i)+" of MAU")}
        ${o("Users who bought/trialed",a,this.pct(a,r)+" of paywall users")}
        ${o("Purchasers",s("purchase_completed"))}
        ${o("Trialers",s("trial_started"))}
        ${o("Users adding a favorite",s("activation_first_favorite"),this.pct(s("activation_first_favorite"),i)+" of MAU")}
      </div>
    `}boughtDim(e,t,s){const r=this.dim(e,"purchase_completed",t,s);for(const[a,i]of Object.entries(this.dim(e,"trial_started",t,s)))r[a]=(r[a]||0)+i;return r}dim(e,t,s,r){const a={};for(const[i,o]of this.breakouts(e,t,r)){const[l,...c]=i.split("=");l===s&&(a[c.join("=")]=o)}return a}renderPaywall(e,t,s){var me,ue;const r='<h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Paywall</h3>';if(this.channel==="legacy")return`${r}<p style="color:var(--text-secondary); margin-bottom:1.5rem;">Paywall breakdowns are channel-tagged only — pick a channel.</p>`;const a=$=>`<span style="color:var(--text-secondary)">${$}</span>`,i=$=>$.toLocaleString(),o=$=>`<h4 style="margin:0.5rem 0 0.5rem; font-size:0.85rem;">${$}</h4>`,l=s.purchase_completed+s.trial_started,c=s.paywall_purchase_started,d=($,M)=>M.some(_=>(_.other||0)>0)?[...$,"other"]:$,p=this.renderBars([{label:"Paywall shown",value:s.paywall_shown,note:"every open, incl. direct"},{label:"Purchase started",value:c,note:this.pct(c,s.paywall_shown)+" of shown"},{label:"Completed (purchase or trial)",value:l,note:`${this.pct(l,c)} of started · ${this.pct(l,s.paywall_shown)} of shown`}]),m=((ue=(me=e.uniqueInstalls)==null?void 0:me[this.channel])==null?void 0:ue["client.paywall_purchase_started"])||0,u=($,M,_="")=>`
      <div class="stat-card">
        <div class="stat-value">${i(M)}</div>
        <div class="stat-label">${$}${_?` ${a(`(${_})`)}`:""}</div>
      </div>`,h=`
      <div class="stats-grid" style="margin-bottom:1.5rem;">
        ${u("Purchase cancelled",s.paywall_purchase_cancelled,this.pct(s.paywall_purchase_cancelled,c)+" of started")}
        ${u("Purchase failed",s.paywall_purchase_failed,this.pct(s.paywall_purchase_failed,c)+" of started")}
        ${u("Users who started a purchase",m,"unique installs")}
        ${u("Plan row taps",s.paywall_plan_selected)}
      </div>`,g=this.dim(e,"paywall_plan_selected","plan",t),v=this.dim(e,"paywall_purchase_started","plan",t),E=this.dim(e,"paywall_purchase_cancelled","plan",t),T=this.dim(e,"paywall_purchase_failed","plan",t),b=this.boughtDim(e,"plan",t),L=`
      <table style="max-width:680px; margin-bottom:0.5rem;">
        <thead><tr><th>Plan</th><th>Selected</th><th>Started</th><th>Cancelled</th><th>Failed</th><th>Purchased</th><th>Started → bought</th></tr></thead>
        <tbody>${d(ws,[g,v,E,T,b]).map($=>{const M=v[$]||0,_=b[$]||0;return`<tr><td>${$}</td><td>${i(g[$]||0)}</td><td>${i(M)}</td><td>${i(E[$]||0)}</td><td>${i(T[$]||0)}</td><td>${i(_)}</td><td>${this.pct(_,M)}</td></tr>`}).join("")}</tbody>
      </table>
      <p style="color:var(--text-secondary); margin-bottom:1.5rem;">“Selected” counts taps that switched plan rows. “Purchased” counts paid purchases and trials started from the paywall.</p>`,R=this.dim(e,"paywall_shown","trigger",t),O=this.dim(e,"paywall_purchase_started","trigger",t),F=this.boughtDim(e,"trigger",t),y=this.dim(e,"paywall_dismissed","trigger",t),z=[...new Set([R,O,F,y].flatMap(Object.keys))].sort(($,M)=>(R[M]||0)-(R[$]||0)).map($=>{const M=R[$]||0,_=F[$]||0;return`<tr><td>${$}</td><td>${i(M)}</td><td>${i(O[$]||0)}</td><td>${i(_)}</td><td>${this.pct(_,M)}</td><td>${i(y[$]||0)}</td></tr>`}).join(""),N=z?`<table style="max-width:680px; margin-bottom:1rem;">
          <thead><tr><th>Trigger</th><th>Shown</th><th>Started</th><th>Purchased</th><th>Shown → bought</th><th>Dismissed</th></tr></thead>
          <tbody>${z}</tbody>
        </table>`:'<p style="color:var(--text-secondary); margin-bottom:1rem;">No trigger-tagged paywall events yet.</p>',H=Object.entries(this.dim(e,"paywall_shown","featured",t)).sort(($,M)=>M[1]-$[1]),re=H.length?`<table style="max-width:420px; margin-bottom:1.5rem;">
          <thead><tr><th>Featured (paywall led with)</th><th>Shown</th><th>% of shown</th></tr></thead>
          <tbody>${H.map(([$,M])=>`<tr><td>${$}</td><td>${i(M)}</td><td>${this.pct(M,s.paywall_shown)}</td></tr>`).join("")}</tbody>
        </table>`:"",le=this.dim(e,"paywall_shown","platform",t),ce=this.dim(e,"paywall_purchase_started","platform",t),de=this.boughtDim(e,"platform",t),_e=`
      <table style="max-width:680px; margin-bottom:1.5rem;">
        <thead><tr><th>Platform</th><th>Shown</th><th>Started</th><th>Purchased</th><th>Shown → started</th><th>Shown → bought</th></tr></thead>
        <tbody>${d(["ios","macos"],[le,ce,de]).map($=>{const M=le[$]||0,_=ce[$]||0,J=de[$]||0;return`<tr><td>${Le[$]||$}</td><td>${i(M)}</td><td>${i(_)}</td><td>${i(J)}</td><td>${this.pct(_,M)}</td><td>${this.pct(J,M)}</td></tr>`}).join("")}</tbody>
      </table>`,he=($,M,_,J)=>{const Re=d(Object.keys(M),[_]).map(ne=>`<tr><td>${M[ne]||"Other"}</td><td>${i(_[ne]||0)}</td><td>${this.pct(_[ne]||0,J)}</td></tr>`).join("");return`<table style="max-width:420px; margin-bottom:1rem;">
          <thead><tr><th>${$}</th><th>Count</th><th>%</th></tr></thead><tbody>${Re}</tbody>
        </table>`},De=this.dim(e,"paywall_restore","result",t),Fe=this.dim(e,"paywall_dismissed","outcome",t);return`
      ${r}
      <div style="max-width:680px; margin-bottom:1rem;">${p}</div>
      ${h}

      ${o("Plan mix")}
      ${L}

      ${o("By trigger")}
      ${N}
      ${re}

      ${o("iOS vs Mac")}
      ${_e}

      ${o("Outcomes")}
      <div style="display:flex; gap:1.5rem; flex-wrap:wrap; margin-bottom:1.5rem;">
        ${he("Restore result",{restored:"Restored",none:"Nothing to restore"},De,s.paywall_restore)}
        ${he("Dismissed",{purchased:"After purchase",closed:"Closed"},Fe,s.paywall_dismissed)}
      </div>
    `}renderRatings(e,t,s){var m,u;const r=this.dim(e,"rating_prompt_requested","trigger",t),a=this.dim(e,"rating_moment_noted","trigger",t),i={favorite_win:"Followed team won",live_activity_final:"Live Activity went final",game_detail_days:"Game details on 3 days",fantasy_win:"Fantasy week won",other:"Other"},l=[...new Set([...Object.keys(i),...Object.keys(r),...Object.keys(a)])].filter(h=>(r[h]||0)+(a[h]||0)>0).map(h=>`<tr><td>${i[h]||h}</td><td>${(a[h]||0).toLocaleString()}</td><td>${(r[h]||0).toLocaleString()}</td></tr>`).join(""),c=l?`<table style="max-width:520px; margin-bottom:1rem;">
          <thead><tr><th>Moment</th><th>Noted</th><th>Asked</th></tr></thead><tbody>${l}</tbody>
        </table>`:'<p style="color:var(--text-secondary); margin-bottom:1rem;">No 3.9+ rating asks yet.</p>',d=this.channel==="legacy"?0:((u=(m=e.uniqueInstalls)==null?void 0:m[this.channel])==null?void 0:u["client.rating_prompt_requested"])||0,p=(h,g)=>`
      <div class="stat-card">
        <div class="stat-value">${g.toLocaleString()}</div>
        <div class="stat-label">${h}</div>
      </div>`;return`
      <h3 style="margin:1.5rem 0 0.75rem; font-size:0.95rem;">Ratings</h3>
      <div class="stats-grid" style="margin-bottom:1rem;">
        ${p("Rating asks (3.9+)",s.rating_prompt_requested)}
        ${p("Users asked (3.9+)",d)}
        ${p("Rating asks (pre-3.9 apps)",s.rating_prompt_shown)}
        ${p("“Rate Scoreline” taps",s.rate_row_tapped)}
      </div>
      ${c}
    `}renderBreakouts(e,t){const s=(i,o)=>{if(o.length===0)return"";const l=o.map(([c,d])=>`<tr><td>${c.split("=").slice(1).join("=")}</td><td>${d.toLocaleString()}</td></tr>`).join("");return`<table style="max-width:420px; margin-bottom:1rem;">
          <thead><tr><th>${i}</th><th>Count</th></tr></thead><tbody>${l}</tbody>
        </table>`},r=(i,o)=>i.filter(([l])=>l.startsWith(`${o}=`)),a=s("Paywall trigger",r(this.breakouts(e,"paywall_shown",t),"trigger"))+s("Gate hit feature",r(this.breakouts(e,"gate_hit",t),"feature"));return a?`<h3 style="margin:0.5rem 0 0.75rem; font-size:0.95rem;">Breakdowns</h3>${a}`:""}}class xs{constructor(){f(this,"currentView","");f(this,"components",new Map);f(this,"mainContent");this.mainContent=document.getElementById("main-content"),this.components.set("health",new ns),this.components.set("live",new as),this.components.set("live-sources",new os),this.components.set("leagues",new ls),this.components.set("gaps",new cs),this.components.set("redis",new ds),this.components.set("teams",new hs),this.components.set("debug",new ms),this.components.set("server",new us),this.components.set("logs",new gs),this.components.set("parity",new ps),this.components.set("worldcup",new fs),this.components.set("funnel",new $s),this.setupNavigation(),this.showView("health")}setupNavigation(){document.querySelectorAll(".nav-btn").forEach(t=>{t.addEventListener("click",s=>{const r=s.target.dataset.view;r&&this.showView(r)})})}showView(e){if(this.currentView===e)return;document.querySelectorAll(".nav-btn").forEach(r=>{r instanceof HTMLElement&&r.classList.toggle("active",r.dataset.view===e)});const t=this.components.get(this.currentView);t!=null&&t.stop&&t.stop(),this.currentView=e;const s=this.components.get(e);s&&(this.mainContent.innerHTML="",s.render(this.mainContent))}}document.addEventListener("DOMContentLoaded",()=>{new xs});
