export function contains(poly,x,z){
  let inside=false;
  for(let i=0,j=poly.length-1;i<poly.length;j=i++){
    const [a,b]=poly[i], [c,d]=poly[j];
    if((b>z)!==(d>z) && x<(c-a)*(z-b)/(d-b)+a) inside=!inside;
  }
  return inside;
}
export function transform(m,[x,y,z,w=1]){
  return [0,1,2,3].map(i=>m[i]*x+m[i+4]*y+m[i+8]*z+m[i+12]*w);
}
export function bounds(g,view,projection){
  const vertices=[],points=[],c=Math.cos(g.yaw),s=Math.sin(g.yaw);
  for(let i=0;i<8;i++){
    const [x,y,z]=g.size.map((n,k)=>n*((i>>k&1)-0.5));
    const p=transform(projection,transform(view,[g.position[0]+x*c+z*s,g.position[1]+y,g.position[2]-x*s+z*c]));
    vertices.push(p);
    if(p[2]+p[3]>=0) points.push(p);
  }
  for(let i=0;i<8;i++) for(const bit of [1,2,4]){
    if(i&bit) continue;
    const a=vertices[i],b=vertices[i|bit],u=a[2]+a[3],v=b[2]+b[3];
    if((u<0)!==(v<0)) points.push(a.map((n,k)=>n+(b[k]-n)*u/(u-v)));
  }
  const screen=points.filter(p=>p[3]>0).map(([x,y,,w])=>[(1+x/w)/2,(1-y/w)/2]);
  const xs=screen.map(p=>p[0]),ys=screen.map(p=>p[1]);
  const l=Math.max(0,Math.min(...xs)),r=Math.min(1,Math.max(...xs)),t=Math.max(0,Math.min(...ys)),b=Math.min(1,Math.max(...ys));
  return r>l && b>t ? [l,t,r-l,b-t] : null;
}
export function validate(l){
  const vec=(a,n)=>Array.isArray(a)&&a.length===n&&a.every(Number.isFinite);
  const unique=a=>new Set(a.map(x=>x.id)).size===a.length&&a.every(x=>typeof x.id==='string'&&x.id);
  if(l?.version!==1||!Array.isArray(l.rooms)||!Array.isArray(l.valuables)||!unique(l.rooms)||!unique(l.valuables)
    ||!l.rooms.every(r=>Array.isArray(r.polygonXZ)&&r.polygonXZ.length>=3&&r.polygonXZ.every(p=>vec(p,2)))
    ||!l.valuables.every(g=>l.rooms.some(r=>r.id===g.roomId)&&vec(g.position,3)&&vec(g.size,3)&&g.size.every(n=>n>0)&&Number.isFinite(g.yaw)&&Number.isSafeInteger(g.value)&&g.value>0)
    ||!Number.isSafeInteger(l.quota)||l.quota<0||l.quota>l.valuables.reduce((a,g)=>a+g.value,0)) throw Error('Проверьте комнаты, ID, координаты, размеры, стоимости и достижимость квоты.');
  return l;
}
