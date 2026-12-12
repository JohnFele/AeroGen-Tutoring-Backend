// Bounded, allowlisted telemetry only. Never pass through request/error objects.
const names=new Set(['http','entitlement_denied','access_reconciled','server_failure']);
const routes=new Set(['entitlements','learning','resources','discovery','billing','admin','other']);
const aggregates=new Map();
export function recordOperationalEvent(name,{route='other',status=0,durationMs=0}={},sink=console.info){
 if(!names.has(name))return;
 const event={event:name,route:routes.has(route)?route:'other',status:Number.isInteger(status)&&status>=100&&status<=599?status:0,durationMs:Math.round(Math.min(300000,Math.max(0,Number(durationMs)||0)))};
 const key=[event.event,event.route,event.status].join(':');
 const previous=aggregates.get(key)||{...event,count:0,totalMs:0,maxMs:0};
 aggregates.set(key,{...previous,count:previous.count+1,totalMs:previous.totalMs+event.durationMs,maxMs:Math.max(previous.maxMs,event.durationMs)});
 if(name!=='http'||event.status>=500||event.durationMs>=2000)sink(JSON.stringify(event));
}
export function operationalCounters(){return [...aggregates.values()].map(({durationMs,...row})=>({...row,meanMs:Math.round(row.totalMs/row.count)}));}
export function requestObservability(req,res,next){
 const started=performance.now();
 const route=req.path?.includes('entitlement')?'entitlements':req.path?.includes('/learning')?'learning':req.path?.includes('/resources')?'resources':/\/site\/tutors/.test(req.path)?'discovery':req.path?.includes('/billing')?'billing':req.path?.includes('/admin')?'admin':'other';
 res.once('finish',()=>recordOperationalEvent(res.statusCode===403&&['entitlements','learning','resources'].includes(route)?'entitlement_denied':'http',{route,status:res.statusCode,durationMs:performance.now()-started}));
 next();
}
