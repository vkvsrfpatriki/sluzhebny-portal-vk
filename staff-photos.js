export function setupPhotos({client,user,leader}) {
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
   if(self)act('Отозвать заявку','withdraw',true);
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
  if(mine){
   const line=node('div','','photoLine');
   for(const [data,label] of [[mine.photo,'Одобрено'],[mine.draft,'На проверке']]){
    if(!data)continue;
    const fig=node('figure','');fig.append(image(data,label),node('figcaption',label));line.append(fig);
   }
   own.append(line);
   if(mine.declined)own.append(node('p','Фото отклонено. Выберите другой снимок.','photoNotice'));
   if(!mine.staff)own.append(node('p','Фото можно отправить сейчас. Для одобрения руководитель должен привязать личное дело.','muted'));
   if(mine.draft)own.append(node('p',leader()?'Заявку проверит другой руководитель.':'Заявка на проверке. Новая отправка заменит эту заявку.','muted'));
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
   if(r.uid===user())info.append(node('p','Ваше фото проверит другой руководитель.'));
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
  let bitmap;
  try{
   bitmap=await createImageBitmap(selected,{imageOrientation:'from-image'});
   if(seq!==selection)return;
   const side=Math.min(bitmap.width,bitmap.height);
   const canvas=document.createElement('canvas');canvas.width=canvas.height=384;
   const ctx=canvas.getContext('2d',{alpha:false});
   ctx.drawImage(bitmap,(bitmap.width-side)/2,(bitmap.height-side)/2,side,side,0,0,384,384);
   let url;
   for(const quality of [.86,.72,.54,.36]){
    url=canvas.toDataURL('image/webp',quality);
    if(url.length<=131095)break;
   }
   if(!url.startsWith('data:image/webp;base64,')||url.length>131095)throw Error();
   const picture=url.split(',')[1];
   const send=button('Отправить на проверку',()=>{
    const r=records.find(row=>row.uid===user());
    if(r)change(r,'submit',preview,picture);
   });
   preview.append(image(picture,'Предпросмотр'),send,button('Отмена',clearPreview,true));
  }catch{if(seq===selection)preview.textContent='Не удалось подготовить фото. Попробуйте другой файл или браузер.'}
  finally{bitmap?.close()}
 };
 return {refresh,clear,portrait,open(person){
  const slot=byId('spAvatar');slot.dataset.initials=slot.textContent;portrait(slot,person.id);render();refresh();
 }};
}
