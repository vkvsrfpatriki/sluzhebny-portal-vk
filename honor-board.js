// The displayed image and the download use a single PNG.
const categories = {
 overall:["Сотрудник недели","Баллы","балл","балла","баллов"],
 recruitment:["Лучший по призывам","Призывы","призыв","призыва","призывов"],
 instruction:["Лекции и экзамены","Лекции и экзамены","занятие","занятия","занятий"],
 excursions:["Лучший по экскурсиям","Экскурсии","экскурсия","экскурсии","экскурсий"],
 academy_reviews:["Проверка отчётов ВА","Проверка отчётов ВА","проверка","проверки","проверок"]
};
const accents=["#ffdb8d","#90e5c4","#a2cafa","#cbb4ff","#ffb285"];
const paths=[
 "M7 3H17V9A5 5 0 0 1 7 9Z M7 5H3Q3 12 8 12M17 5H21Q21 12 16 12M12 14V20M7 21H17",
 "M16 21V19Q16 15 12 15H6Q2 15 2 19V21M13 7A4 4 0 1 1 5 7A4 4 0 1 1 13 7M16 10H23M19.5 6.5V13.5",
 "M2 9L12 4L22 9L12 14ZM6 11V17Q12 21 18 17V11M22 9V16",
 "M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M16 8L10 10L8 16L14 14Z",
 "M9 4H5V22H19V4H15M9 2H15V6H9ZM8 14L11 17L16 11"
];
const plural=new Intl.PluralRules("ru");
const key=name=>String(name||"").trim().toLowerCase();
const commissioner=s=>/^(?:военный\s+)?комиссар(?:\s+(?:вк|военного комиссариата))?$/iu.test(String(s||"").trim());
function label(id,n){
 const index={one:2,few:3,other:4}[plural.select(n)]||4;
 return n.toLocaleString("ru")+" "+categories[id][index];
}
async function portrait(base64){
 if(!base64)return null;
 const img=new Image();
 img.src="data:image/webp;base64,"+base64;
 try{await img.decode();return img}catch{return null}
}
const boardDataCache=new WeakMap();
export function clearBoardCache(client){boardDataCache.delete(client)}
function limited(request,ms,fallback){
 let timer;
 return Promise.race([Promise.resolve(request),new Promise(resolve=>{timer=setTimeout(()=>resolve(fallback),ms)})]).finally(()=>clearTimeout(timer));
}
export async function makeBoard(client,start,end,category,manage,onResults=()=>{}){
 const overview=category==="honors";
 const ids=overview?Object.keys(categories):[category];
 const args={start_date:start,end_date:end};
 let cache=boardDataCache.get(client);
 if(!cache){cache=new Map();boardDataCache.set(client,cache)}
 const cached=(id)=>{
  const key=start+':'+end+':'+id;
  const old=cache.get(key);
  if(old&&Date.now()-old.time<60000)return old.promise;
  const request=id==='overall'?client.rpc('portal_weekly_leaderboard',args):client.rpc('portal_weekly_category_leaderboard',{...args,category:id});
  const promise=limited(request,20000,{error:{message:'Превышено время ожидания'}}).then(r=>{if(r.error)cache.delete(key);return r},e=>{cache.delete(key);throw e});
  cache.set(key,{time:Date.now(),promise});return promise;
 };
 const results=(await Promise.all(ids.map(cached))).map((result,index)=>ids[index]==='overall'
  ? {...result,data:(result.data||[]).filter(row=>Number(row.points)>0)} : result);
 if(results.some(r=>r.error))throw Error("Не удалось загрузить результаты. Повторите выбор недели.");
 onResults(ids.map((id,i)=>({title:categories[id][0],rows:(results[i].data||[]).filter(r=>!commissioner(r.position)).map(r=>({name:r.name,value:Number(id==='overall'?r.points:r.total)||0,score:label(id,Number(id==='overall'?r.points:r.total)||0)}))})));
 const optional=request=>limited(request,2500,{data:[]}).catch(()=>({data:[]}));
 const [directory,photos]=await Promise.all([
  optional(client.from('portal_manual_staff').select('id,full_name,rank,position')),
  optional(client.rpc('vk_photo_list',{manage}))
 ]);
 const staff=new Map(),excluded=new Set();
 for(const p of directory.data||[]){
  const name=key(p.full_name);
  if(commissioner(p.position))excluded.add(name);
  staff.set(name,staff.has(name)?null:p);
 }
 const portraits=new Map((photos.data||[]).filter(p=>p.staff&&p.photo).map(p=>[p.staff,p.photo]));
 const rows=[];
 ids.forEach((id,i)=>{
  const data=(results[i].data||[]).filter(r=>!commissioner(r.position)&&!excluded.has(key(r.name)));
  const score=r=>Number(id==="overall"?r.points:r.total)||0;
  const winners=overview?data.filter(r=>score(r)>0&&score(r)===score(data[0])):data;
  if(!winners.length)rows.push({id});
  winners.forEach((r,j)=>{
   const person=staff.get(key(r.name));
   rows.push({id,name:r.name||"Без имени",rank:person?.rank,staff:person?.id,
    score:label(id,score(r)),place:j+1});
  });
 });
 const images=new Map();
 await Promise.all([...new Set(rows.map(r=>r.staff).filter(Boolean))].map(async id=>{
  images.set(id,await portrait(portraits.get(id)));
 }));
 const date=s=>s.split("-").reverse().join(".");
 const period=date(start)+" — "+date(end);
 const title=overview?"Доска почёта":categories[category][1];
 const description=[title,period,...rows.map(r=>[overview?categories[r.id][0]:r.place,r.name||"Нет результатов",r.rank,r.score].filter(Boolean).join(" · "))].join("\n");
 const url=await drawBoard(title,period,rows,images,overview);
 return {url,description};
}
async function drawBoard(title,period,rows,images,overview){
 const canvas=document.createElement("canvas");
 const offsets=[];
 let height=202;
 rows.forEach(r=>{offsets.push(height);height+=!r.name?138:overview?238:156});
 height+=22;
 const scale=Math.min(1.5,15000/height,Math.sqrt(15000000/(760*height)));
 canvas.width=Math.round(760*scale);canvas.height=Math.round(height*scale);
 const ctx=canvas.getContext("2d");
 if(!ctx)throw Error("Не удалось создать изображение.");
 ctx.scale(scale,scale);
 function box(x,y,w,h,r,fill,stroke){
  ctx.beginPath();
  if(ctx.roundRect)ctx.roundRect(x,y,w,h,r);else ctx.rect(x,y,w,h);
  ctx.fillStyle=fill;ctx.fill();
  if(stroke){ctx.strokeStyle=stroke;ctx.lineWidth=2;ctx.stroke()}
 }
 function txt(value,x,y,size,color,weight=600,max=680,align="left"){
  ctx.font=weight+" "+size+"px system-ui,sans-serif";
  ctx.fillStyle=color;ctx.textAlign=align;ctx.textBaseline="middle";
  ctx.fillText(value,x,y,max);
 }
 const bg="#0c161c",white="#f4f8fc",muted="#b7c8d3";
 ctx.fillStyle=bg;ctx.fillRect(0,0,761,height+1);
 txt("ВК    /    RMRP",34,43,23,"#94dfc0",750);
 txt(overview?"ПО ИТОГАМ НЕДЕЛИ":"ДОСКА ПОЧЁТА",726,43,21,muted,650,400,"right");
 txt(title,34,105,49,white,780);
 txt(period,35,160,29,muted,500);
 rows.forEach((r,i)=>{
  const y=offsets[i],icon=Object.keys(categories).indexOf(r.id);
  const c=overview?accents[icon]:[accents[0],"#cedeef","#ffc293"][i]||accents[1];
  const h=!r.name?120:overview?220:138;
  const fill=ctx.createLinearGradient(22,y,738,y+h);
  fill.addColorStop(0,r.name?c+"2c":"#17232b");fill.addColorStop(1,"#122029");
  box(22,y,716,h,28,fill,c+"60");
  if(overview){
   ctx.save();ctx.translate(53,y+21);ctx.scale(1.5,1.5);ctx.lineJoin="round";ctx.lineCap="round";
   ctx.strokeStyle=c;ctx.lineWidth=1.8;ctx.stroke(new Path2D(paths[icon]));ctx.restore();
   txt(categories[r.id][0],105,y+40,30,c,700,592);
  }
  if(!r.name){txt("Пока нет результатов",54,y+(overview?86:60),27,muted,450);return}
  const cy=y+(overview?138:69),cx=overview?111:157,rad=overview?56:44;
  if(!overview)txt(String(r.place),65,cy,30,c,750,63,"center");
  ctx.beginPath();ctx.arc(cx,cy,rad+5,0,Math.PI*2);ctx.strokeStyle=c;ctx.lineWidth=3;ctx.stroke();
  ctx.save();ctx.beginPath();ctx.arc(cx,cy,rad,0,Math.PI*2);ctx.clip();
  const img=images.get(r.staff);
  if(img)ctx.drawImage(img,cx-rad,cy-rad,rad*2,rad*2);
  else{
   ctx.fillStyle="#192731";ctx.fill();
   txt(r.name.trim().split(/\s+/).slice(0,2).map(s=>s[0]).join("").toUpperCase(),cx,cy,rad*.72,c,720,rad*1.7,"center");
  }
  ctx.restore();
  const x=cx+rad+30;
  txt(r.name,x,cy-(r.rank?39:23),overview?36:32,white,740,700-x);
  if(r.rank)txt(r.rank,x,cy+1,25,muted,500,700-x);
  txt(r.score,x,cy+(r.rank?41:24),29,c,700,700-x);
 });
 const blob=await new Promise(resolve=>canvas.toBlob(resolve,"image/png"));
 canvas.width=0;canvas.height=0;
 if(!blob)throw Error("Не удалось создать PNG.");
 return URL.createObjectURL(blob);
}
