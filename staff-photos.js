async function readPortrait(file) {
 if (typeof createImageBitmap==='function') {
  try {return await createImageBitmap(file,{imageOrientation:'from-image'})} catch {}
 }
 const url=URL.createObjectURL(file);
 try {
  return await new Promise((resolve,reject)=>{
   const img=new Image();
   img.onload=()=>resolve(img);
   img.onerror=()=>reject(new Error('decode'));
   img.src=url;
  });
 } finally {URL.revokeObjectURL(url)}
}

let encoder;
async function encodePortrait(canvas,ctx) {
 const prefix='data:image/webp;base64,';
 const qualities=[86,72,54,36,22];
 // Some browsers silently return PNG when WebP export is unavailable.
 for(const quality of qualities){
  let url;
  try {url=canvas.toDataURL('image/webp',quality/100)} catch {break}
  if(!url.startsWith(prefix))break;
  if(url.length<=prefix.length+131072)return url.slice(prefix.length);
 }
 const [{default:load},{defaultOptions}]=await Promise.all([
  import('./vendor/webp/webp_enc.js'),import('./vendor/webp/meta.js')
 ]);
 if(!encoder)encoder=load().catch(error=>{encoder=null;throw error});
 const codec=await encoder;
 const {width,height}=canvas;
 const pixels=ctx.getImageData(0,0,width,height).data;
 for(const quality of qualities){
  const bytes=codec.encode(pixels,width,height,{...defaultOptions,quality});
  if(!bytes?.length||bytes.length>98304)continue;
  let binary='';
  for(let i=0;i<bytes.length;i+=8192)binary+=String.fromCharCode(...bytes.subarray(i,i+8192));
  return btoa(binary);
 }
 throw new Error('size');
}

export function setupPhotos({client,user,leader,direct}) {
 const byId=id=>document.getElementById(id);
 const own=byId('myPhoto'), queue=byId('photoQueue'), file=byId('photoFile');
 const detail=byId('photoReview'), preview=byId('photoPreview');
 let records=[],epoch=0,selection=0,busy=false;
 const node=(type,value,cls='')=>{
  const n=document.createElement(type);n.className=cls;n.textContent=value;return n;
 };
 const button=(title,run,secondary=false)=>{
  const el=node('button',title,'action'+(secondary?' secondary':''));
  el.type='button'; el.onclick=run;return el;
 };
 const image=(data,label)=>{
  const img=new Image();img.alt=label;img.src='data:image/webp;base64,'+data;return img;
 };
 function portrait(slot,id){
  slot.dataset.photoStaff=id;
  if(!slot.dataset.initials)slot.dataset.initials=slot.textContent;
  const entry=records.find(r=>r.staff===id);
  slot.replaceChildren(leader()&&entry?.photo?image(entry.photo,'Фото персонажа'):slot.dataset.initials);
 }
 function controls(r,container,review=false){
  const actions=node('div','','photoActions');
  const self=r.uid===user();
  const act=(title,op,secondary)=>actions.append(button(title,()=>change(r,op,container),secondary));
  if(r.draft){
   if(self){
    if(direct())act('Установить это фото','publish');
    act('Отозвать заявку','withdraw',true);
   }
   else if(review){
    if(r.staff)act('Одобрить','approve');
    else container.append(node('p','Сначала привяжите личное дело в разделе «Роли и доступ».','muted'));
    act('Отклонить','reject',true);
   }
  }
  if(r.photo && (!review || !r.draft))act('Удалить фото','remove',true);
  container.append(actions);
 }
 function render(){
  const mine=records.find(r=>r.uid===user());
  own.replaceChildren();queue.replaceChildren();detail.replaceChildren();
  byId('choosePhoto').disabled=!mine;
  byId('photoPolicy').textContent=direct()?'Ваше фото сохранится сразу, без одобрения.':'Выберите портрет игрового персонажа. После одобрения он появится в личном деле и списке состава.';
  if(mine){
   const line=node('div','','photoLine');
   for(const [data,label] of [[mine.photo,'Текущее фото'],[mine.draft,'На проверке']]){
    if(!data)continue;
    const fig=node('figure','');fig.append(image(data,label),node('figcaption',label));line.append(fig);
   }
   own.append(line);
   if(mine.declined)own.append(node('p','Фото отклонено. Выберите другой снимок.','photoNotice'));
   if(!mine.staff)own.append(node('p',direct()?'Фото появится в личном деле после его привязки.':'Фото можно отправить сейчас. Для одобрения руководитель должен привязать личное дело.','muted'));
   if(mine.draft)own.append(node('p',direct()?'Вы можете установить ранее отправленное фото сразу.':'Заявка на проверке. Новая отправка заменит эту заявку.','muted'));
   controls(mine,own);
  }
  for(const slot of document.querySelectorAll('[data-photo-staff]'))portrait(slot,slot.dataset.photoStaff);
  if(!leader())return;
  const waiting=records.filter(r=>r.draft);
  byId('photoCount').textContent=String(waiting.length);
  for(const r of waiting){
   const card=node('article','','photoItem');
   const info=node('div','');
   info.append(node('strong',r.player||'Сотрудник ВК'),node('p','Статик '+(r.player_static||'—'),'muted'));
   controls(r,info,true);
   card.append(image(r.draft,'На проверке'),info);queue.append(card);
  }
  if(!waiting.length)queue.append(node('p','Нет фотографий на проверке.','muted'));
  const r=records.find(row=>row.staff===byId('spAvatar').dataset.photoStaff);
  if(r?.photo||r?.draft){
   detail.append(node('h3','Фото персонажа'));
   for(const [data,label] of [[r.photo,'Одобрено'],[r.draft,'На проверке']]){
    if(data){const fig=node('figure','');fig.append(image(data,label),node('figcaption',label));detail.append(fig)}
   }
   controls(r,detail,true);
  }
 }
 function clearPreview(){
  selection++;preview.replaceChildren();file.value='';
 }
 function clear(){
  epoch++;records=[];clearPreview();render();queue.replaceChildren();byId('photoCount').textContent='0';
 }
 async function refresh(){
  const seq=++epoch;
  if(!user())return clear();
  const {data,error}=await client.rpc('vk_photo_list',{manage:leader()});
  if(epoch!==seq)return;
  records=error?[]:data||[];render();
  if(error){
   own.textContent='Не удалось загрузить фотографии. Обновите список.';
   queue.textContent=own.textContent;
   byId('photoCount').textContent='—';
  }
 }
 async function change(r,operation,box,picture=null){
  if(busy||!records.includes(r))return;
  if(operation==='remove'&&!confirm('Удалить одобренную фотографию?'))return;
  const actor=user();busy=true;
  const note=node('p','Сохраняем…','photoNotice');box.append(note);
  try{
   const {error}=await client.rpc('vk_photo_change',{target:r.uid,operation,expected:r.rev,picture});
   if(actor!==user())return;
   if(error){
    note.textContent=error.code==='40001'?'Заявка изменилась. Обновите фотографии.':'Не удалось сохранить. Обновите список и проверьте доступ.';
    return;
   }
   clearPreview();await refresh();
  }finally{busy=false}
 }
 window.addEventListener("vk-profile-open",refresh);
 byId('choosePhoto').onclick=()=>file.click();
 byId('refreshOwnPhoto').onclick=byId('refreshPhotos').onclick=refresh;
 file.onchange=async()=>{
  const selected=file.files[0];if(!selected)return;
  clearPreview();const seq=selection;
  if(!['image/jpeg','image/png','image/webp'].includes(selected.type)||selected.size>10485760){
   preview.textContent='Выберите JPG, PNG или WebP до 10 МБ.';return;
  }
  preview.textContent='Подготавливаем фото…';
  let bitmap;
  try{
   bitmap=await readPortrait(selected);
   if(seq!==selection)return;
   const side=Math.min(bitmap.width,bitmap.height);
   const canvas=document.createElement('canvas');canvas.width=canvas.height=384;
   const ctx=canvas.getContext('2d',{alpha:false});
   ctx.drawImage(bitmap,(bitmap.width-side)/2,(bitmap.height-side)/2,side,side,0,0,384,384);
   const picture=await encodePortrait(canvas,ctx);
   if(seq!==selection)return;
   const publish=direct();
   const send=button(publish?'Сохранить фото':'Отправить на проверку',()=>{
    const r=records.find(row=>row.uid===user());
    if(r)change(r,publish?'publish':'submit',preview,picture);
   });
   preview.replaceChildren(image(picture,'Предпросмотр'),send,button('Отмена',clearPreview,true));
  }catch(error){
   if(seq!==selection)return;
   preview.textContent=!bitmap?'Не удалось открыть фото. Сохраните его как JPG или PNG и выберите снова.':
    error.message==='size'?'Не удалось сжать фото. Выберите изображение меньшего размера.':
    'Не удалось обработать фото. Проверьте подключение и обновите страницу.';
  }
  finally{bitmap?.close?.()}
 };
 return {refresh,clear,portrait,open(person){
  const slot=byId('spAvatar');slot.dataset.initials=slot.textContent;portrait(slot,person.id);render();refresh();
 }};
}
