import {contains,transform,bounds,validate} from './geometry.mjs';
const $=id=>document.getElementById(id),admin=new URLSearchParams(location.search).has('editor');
const db={get:(k,d)=>JSON.parse(localStorage.getItem('repo-xmas-v1/'+k)??JSON.stringify(d)),set:(k,v)=>localStorage.setItem('repo-xmas-v1/'+k,JSON.stringify(v))};
let level=validate(db.get('level',{version:1,rooms:[],valuables:[],quota:0})),found=new Set(db.get('found',[]));
let session,reference,anchor,layer,gl,stream,pose,target,request='',corners=[],current='',candidate='',since=0,frames=0,last=0;
const note=t=>$('message').textContent=t;
const error=e=>e.message||String(e);
function persist(next){validate(next);db.set('level',next);level=next;$('json').value=JSON.stringify(level,null,2)}
$('intro').textContent=admin?'Расстановка тайников · проверка пространственной привязки':'Найди спрятанные подарки и собери квоту. Держи телефон горизонтально.';
$('config').hidden=$('editor').hidden=!admin;
$('json').value=JSON.stringify(level,null,2);
$('save').onclick=()=>{try{persist(JSON.parse($('json').value));$('result').textContent='Уровень сохранён.'}catch(e){$('result').textContent=error(e)}};
$('reset').onclick=()=>{if(confirm('Сбросить собранные находки?')){db.set('found',[]);found.clear();$('result').textContent='Раунд сброшен.'}};
function stopCamera(){stream?.getTracks().forEach(t=>t.stop());stream=null;$('video').hidden=true;$('camera').textContent='Проверить камеру'}
$('camera').onclick=async()=>{if(stream){stopCamera();return}try{stream=await navigator.mediaDevices.getUserMedia({video:{facingMode:{ideal:'environment'}},audio:false});$('video').srcObject=stream;$('video').hidden=false;await $('video').play();$('camera').textContent='Закрыть камеру'}catch(e){stopCamera();$('diagnosis').textContent='Камера: '+error(e)}};
async function diagnose(){
 const policy=document.permissionsPolicy??document.featurePolicy;
 const ar=await navigator.xr?.isSessionSupported('immersive-ar').catch(()=>false);
 const webgl=!!document.createElement('canvas').getContext('webgl');
 $('diagnosis').textContent=[isSecureContext?'Защищённое соединение':'Нужен HTTPS',webgl?'WebGL доступен':'WebGL недоступен',window.top===window?'Прямой запуск':'Внутри iframe',policy?.allowsFeature('xr-spatial-tracking')===false?'Политика страницы ограничивает XR':'',ar?'Браузер сообщает о поддержке immersive AR. Якорь проверяется при запуске.':'В этом браузере пространственный AR недоступен.'].filter(Boolean).join(' · ');
 $('start').disabled=!ar||!webgl||!isSecureContext;
 if(!ar && isSecureContext && window.top===window){
  $('diagnosis').textContent+=' Для привязки тайников этой версии нужен WebXR. Можно отдельно проверить изображение с камеры.';
 }
}
diagnose();
function clearPose(){pose=null;target=null;current=candidate='';$('collect').hidden=true;$('boxes').replaceChildren()}
$('start').onclick=async()=>{
 stopCamera();$('start').disabled=true;
 try{
  session=await navigator.xr.requestSession('immersive-ar',{requiredFeatures:['anchors','dom-overlay'],domOverlay:{root:$('hud')}});
  const active=session;
  active.addEventListener('end',()=>{session=anchor=null;clearPose();corners=[];request='';$('hud').hidden=true;$('panel').hidden=true;note('');diagnose()},{once:true});
  gl=document.createElement('canvas').getContext('webgl',{alpha:true,xrCompatible:true});
  await gl.makeXRCompatible();layer=new XRWebGLLayer(active,gl);active.updateRenderState({baseLayer:layer});
  reference=await active.requestReferenceSpace('local');
  const handle=db.get('anchor',null);
  if(handle){
   if(!active.restorePersistentAnchor)throw Error('Браузер не поддерживает восстановление якоря.');
   anchor=await active.restorePersistentAnchor(handle);
  }else if(!admin)throw Error('На этом устройстве ещё нет сохранённой привязки. Откройте редактор.');
  $('hud').hidden=false;$('origin').disabled=!!anchor;last=0;frames=0;
  active.requestAnimationFrame(frame);
 }catch(e){if(session)await session.end().catch(()=>{});$('diagnosis').textContent='Запуск AR: '+error(e);$('start').disabled=false}
};
$('exit').onclick=()=>session?.end();
$('origin').onclick=()=>{request='anchor'};
async function createOrigin(f,p){
 const active=session,m=p.transform.matrix,yaw=Math.atan2(m[8],m[10]);
 $('origin').disabled=true;
 try{
  const a=await f.createAnchor(new XRRigidTransform({x:m[12],y:m[13],z:m[14]},{x:0,y:Math.sin(yaw/2),z:0,w:Math.cos(yaw/2)}),reference);
  if(session!==active)return;
  anchor=a;
  if(!a.requestPersistentHandle)throw Error('Доступен только якорь текущего сеанса.');
  const handle=await a.requestPersistentHandle();
  if(session===active){db.set('anchor',handle);note('Якорь сохранён. Проверьте восстановление после перезапуска.')}
 }catch(e){if(session===active){note('Привязка: '+error(e));$('origin').disabled=!!anchor}}
}
function cameraPoint(){if(!pose)throw Error('Дождитесь локализации.');return pose.transform.position}
function action(id,fn){$(id).onclick=()=>{try{fn()}catch(e){note(error(e))}}}
action('corner',()=>{const p=cameraPoint();corners.push([p.x,p.z]);note('Углов отмечено: '+corners.length)});
action('room',()=>{cameraPoint();if(corners.length<3)throw Error('Обойдите комнату, отметив минимум три угла по порядку.');persist({...level,rooms:[...level.rooms,{id:crypto.randomUUID(),polygonXZ:corners}]});corners=[];note('Комната сохранена.')});
action('place',()=>{cameraPoint();const pos=transform(pose.transform.matrix,[0,0,-0.5]).slice(0,3);
 const room=level.rooms.find(r=>contains(r.polygonXZ,pos[0],pos[2]));
 if(!room)throw Error('Точка за пределами размеченных комнат.');
 const g={id:crypto.randomUUID(),roomId:room.id,position:pos,size:$('size').value.trim().split(/\s+/).map(Number),value:Number($('price').value),yaw:0};
 persist({...level,valuables:[...level.valuables,g]});note('Тайник сохранён.')});
$('tablet').onclick=()=>{$('panel').hidden=!$('panel').hidden;$('tablet').textContent=$('panel').hidden?'Карта':'Закрыть карту'};
action('collect',()=>{if(!pose||!target||found.has(target.id))return;const next=new Set([...found,target.id]);db.set('found',[...next]);found=next;target=null;$('collect').hidden=true});
function drawMap(){
 const ctx=$('map').getContext('2d'),polys=level.rooms.map(r=>r.polygonXZ),pts=polys.flat();
 ctx.clearRect(0,0,640,360);if(!pts.length)return;
 const xs=pts.map(p=>p[0]),zs=pts.map(p=>p[1]),x0=Math.min(...xs),z0=Math.min(...zs);
 const scale=Math.min(600/Math.max(.1,Math.max(...xs)-x0),320/Math.max(.1,Math.max(...zs)-z0));
 const xy=(x,z)=>[20+(x-x0)*scale,20+(z-z0)*scale];
 ctx.strokeStyle='#c1e0cf';ctx.lineWidth=3;
 for(const poly of polys){ctx.beginPath();poly.forEach(([x,z],i)=>ctx[i?'lineTo':'moveTo'](...xy(x,z)));ctx.closePath();ctx.stroke()}
 for(const g of level.valuables){if(found.has(g.id))continue;const [x,y]=xy(g.position[0],g.position[2]);ctx.fillStyle='#ffdc54';ctx.fillRect(x-4,y-4,8,8)}
 if(pose){const m=pose.transform.matrix,[x,y]=xy(m[12],m[14]);ctx.fillStyle=ctx.strokeStyle='#69dcff';ctx.beginPath();ctx.arc(x,y,5,0,2*Math.PI);ctx.fill();ctx.beginPath();ctx.moveTo(x,y);ctx.lineTo(x-m[8]*16,y-m[10]*16);ctx.stroke()}
}
function frame(time,f){
 session.requestAnimationFrame(frame);gl.bindFramebuffer(gl.FRAMEBUFFER,layer.framebuffer);gl.clearColor(0,0,0,0);gl.clear(gl.COLOR_BUFFER_BIT);
 const viewer=f.getViewerPose(reference),visible=session.visibilityState==='visible';
 if(request&&viewer&&!viewer.emulatedPosition&&visible){request='';createOrigin(f,viewer)}
 pose=visible&&anchor&&f.trackedAnchors?.has(anchor)?f.getViewerPose(anchor.anchorSpace):null;
 if(!pose||pose.emulatedPosition){clearPose();$('status').textContent=anchor?'Ищем привязку…':'Ожидание начала координат'}
 else{
  const p=pose.transform.position,id=level.rooms.find(r=>contains(r.polygonXZ,p.x,p.z))?.id??'';
  if(candidate!==id){candidate=id;since=time}
  if(time-since>300)current=id;
  const room=current===id?current:'';
  $('status').textContent=room?'В комнате':'Вне размеченной зоны';
  target=null;let nearest=1.2;
  const boxes=document.createDocumentFragment(),v=pose.views[0];
  for(const g of level.valuables){
   if(g.roomId!==room||found.has(g.id))continue;
   const box=bounds(g,v.transform.inverse.matrix,v.projectionMatrix);
   if(!box||!$('panel').hidden)continue;
   const d=Math.hypot(p.x-g.position[0],p.y-g.position[1],p.z-g.position[2]);
   if(d<nearest){nearest=d;target=g}
   const el=document.createElement('div'),label=document.createElement('span');el.className='box';label.textContent='$'+g.value;el.append(label);
   ['left','top','width','height'].forEach((key,i)=>el.style[key]=box[i]*100+'%');boxes.append(el)
  }
  $('boxes').replaceChildren(boxes);$('collect').hidden=!target;if(target)$('collect').textContent='Забрать $'+target.value;
 }
 const sum=level.valuables.reduce((a,g)=>a+(found.has(g.id)?g.value:0),0);
 $('score').textContent='$'+sum+' / '+level.quota+(level.quota&&sum>=level.quota?' · Квота выполнена':'');
 if(!$('panel').hidden)drawMap();
 if(!last)last=time;
 frames++;if(time-last>=1000){$('fps').textContent=Math.round(1000*frames/(time-last))+' FPS';frames=0;last=time}
}
$('hud').addEventListener('beforexrselect',e=>e.preventDefault());
window.addEventListener('pagehide',stopCamera);
