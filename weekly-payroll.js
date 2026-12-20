const positions = {
 employee: 'Военнослужащий военного комиссариата',
 deputy_head_ok: 'Зам.Нач.ОК',
 deputy_head_op: 'Зам.Нач.ОП',
 head_ok: 'Нач.ОК',
 head_op: 'Нач.ОП',
 senior_staff: 'Старший состав',
 deputy: 'ЗВК',
 commissioner: 'Комиссар',
 deputy_chief_of_staff: 'Заместитель начальника штаба',
 chief_of_staff: 'Начальник штаба'
};
const departmentPositions = ["deputy_head_ok","deputy_head_op","head_ok","head_op"];
const salary = {
 employee: [55000, 110000, 220000, 0],
 senior_staff: [65000, 130000, 260000, 0],
 deputy: [75000, 150000, 300000, 0],
 commissioner: [80000, 160000, 320000, 0],
 deputy_chief_of_staff: [85000, 170000, 340000, 0],
 chief_of_staff: [85000, 170000, 340000, 0]
};
const defaultPay = {
 1:12500, 2:11500, 3:9500, 4:13000, 5:0, 6:7500, 7:13500, 10:5000, 11:7000,
 12:30000, 13:8500, 14:12000, 15:10500, 16:50000, 18:7500, procedure:9500, academyOath:5000, thanks:2500
};
const salaryFields = [['zero','Без минимума'],['min','Минимум'],['normal','Норма'],['cap','Предел с доплатой (0 — без предела)']];
const settingGroups = [
 ['План недели', [['pointMin','Минимум баллов'],['pointTarget','Норма баллов'],['actionMin','Минимум зачтённых действий'],['actionTarget','Норма зачтённых действий']]],
 ['Благодарности', [['thanksPoints','Баллов за одну благодарность',10000,1]]],
 ['Вычеты и надбавки', [['deductionLow','Вычет без минимума, %',100],['deductionMin','Вычет при минимуме, %',100],
  ['awardMin','Минимальная награда из фонда'],['awardMax','Максимальная награда из фонда'],['seniorMax','Максимум премии старшего состава']]],
 ['Фонд и срок', [['fundMin','Нижняя граница фонда'],['fundMax','Верхняя граница фонда'],['deadlineHour','Час по МСК',23],['deadlineMinute','Минута по МСК',59]]]
];
const weekdays = ['Понедельник','Вторник','Среда','Четверг','Пятница','Суббота','Воскресенье'];
const statuses = {missing:'Не сдали',pending:'На проверке',approved:'Одобрен',rejected:'Отклонён',late:'После срока'};
const amount = new Intl.NumberFormat('ru-RU');
const maxAmount = 1000000000;
const zeroAdjustments = {award:0,senior:0,budget:0};
const format = (n) => amount.format(n);
const sum = (rows, key) => rows.reduce((total,row) => total + row[key],0);

function actionRate(action) {
 return {pay:defaultPay[action.id] || 0,plan:Number(action.category ?? action.group) === 0};
}
function settingsFor(saved, catalog) {
 const salaries = Object.fromEntries(Object.entries(salary).map(([id,values]) => [
  id,Object.fromEntries(salaryFields.map(([key],index) => [key,values[index]]))
 ]));
 const employeeSalary = saved?.positions?.employee || salaries.employee;
 for (const id of departmentPositions) salaries[id] = employeeSalary;
 return {
  pointMin:catalog.minimum,pointTarget:catalog.target,actionMin:5,actionTarget:10,
  deductionLow:50,deductionMin:20,awardMin:100000,awardMax:700000,seniorMax:500000,
  thanksPoints:50,fundMin:8000000,fundMax:20000000,deadlineDay:6,deadlineHour:23,
  deadlineMinute:saved?.deadlineMinute??(saved?.deadlineHour!=null?0:59),
  ...saved,
  positions:{...salaries,...saved?.positions},
  rates:{...Object.fromEntries(catalog.actions.map(action => [action.id,actionRate(action)])),...saved?.rates}
 };
}
function deadlineFor(week, cfg) {
 return Date.parse(week+'T00:00:00+03:00') + (cfg.deadlineDay * 24 + cfg.deadlineHour) * 3600000 + (cfg.deadlineMinute||0)*60000 + (cfg.deadlineMinute>0?59999:0);
}
function share(wants, available) {
 const total = wants.reduce((a,b) => a+b,0);
 if (available <= 0 || !total) return wants.map(() => 0);
 if (available >= total) return wants;
 return wants.map(want => Number(BigInt(available) * BigInt(want) / BigInt(total)));
}
export function calculatePayroll(people,cfg,catalog,fund,adjustments,week) {
 const byTitle = new Map(catalog.actions.map(action => [action.title,String(action.id)]));
 const deadline = deadlineFor(week,cfg);
 const rows = people.map(person => {
  const extra = adjustments[person.id] || zeroAdjustments;
  const role = Object.hasOwn(cfg.positions,extra.position) ? extra.position : person.role;
  const salary = cfg.positions[role];
  const late = !!person.submitted && Date.parse(person.submitted) > deadline;
  const reportEligible=!!person.approvedId && Date.parse(person.approvedAt)<=deadline;
  const manualItems=Array.isArray(person.manualItems)?person.manualItems:[];
  const reportItems=reportEligible&&Array.isArray(person.reportItems)?person.reportItems.map((item,index)=>({...item,count:person.reportReview?.[index]?.count??item.count})):[];
  const items=person.combined?manualItems.concat(reportItems):(Array.isArray(person.items)?person.items:[]);
  const eligible = !!salary && (person.combined ? manualItems.some(item=>item.count>0)||reportEligible : person.manual ? person.items?.some(item => item.count > 0) : reportEligible);
  let actions = 0;
  let actionPay = 0;
  const counts = new Map();
  for (const [index,item] of items.entries()) {
   const id = item.id || byTitle.get(item.title) || 'legacy:'+item.title;
   const count = person.combined ? item.count : person.review?.[index]?.count ?? item.count;
   counts.set(id,(counts.get(id) || 0) + count);
   if (!eligible) continue;
   const rate = Object.hasOwn(cfg.rates,id) ? cfg.rates[id] : undefined;
   if (rate?.plan) actions += count;
   actionPay += (rate?.pay || 0) * count;
  }
  const points = eligible ? person.combined ? Number(person.manualPoints||0)+(reportEligible?Number(person.reportPoints||0):0) : person.approvedPoints || 0 : 0;
  const level = points >= cfg.pointTarget && actions >= cfg.actionTarget ? 'normal'
   : points >= cfg.pointMin && actions >= cfg.actionMin ? 'min' : 'zero';
  const deduction = eligible ? Math.round(actionPay * ({normal:0,min:cfg.deductionMin,zero:cfg.deductionLow}[level]) / 100) : 0;
  const fixed = eligible ? salary[level] : 0;
  return {person,role,late,eligible,points,level,counts,actions,actionPay,deduction,fixed,base:fixed+actionPay-deduction,
   requestedAward:eligible && extra.award >= cfg.awardMin ? Math.min(extra.award,cfg.awardMax) : 0,
   requestedSenior:eligible && role === 'senior_staff' ? Math.min(extra.senior,cfg.seniorMax) : 0,
   cap:salary?.cap || 0,budget:extra.budget,individual:extra.individual || 0,participates:extra.participates !== false};
 });
 // Preserve historical calculation before the new points-based week.
 if(week < '2026-11-30'){
 const base = sum(rows,'base');
 const individual = sum(rows,'individual');
 let left = fund - base - individual;
 const awards = share(rows.map(row => row.requestedAward),left);
 left -= awards.reduce((total,n) => total+n,0);
 const senior = share(rows.map(row => row.requestedSenior),left);
 left -= senior.reduce((total,n) => total+n,0);
 const weights = rows.map(row => row.participates ? row.base : 0);
 const weight = weights.reduce((total,n) => total+n,0);
 // Пропорция по базовой выплате. Предел применяется к доплате, сохраняя оклад и заработанное за действия.
 for (const [index,row] of rows.entries()) {
  row.award = awards[index];
  row.senior = senior[index];
  const portion = left > 0 && weight ? Number(BigInt(left) * BigInt(weights[index]) / BigInt(weight)) : 0;
  row.add = row.cap ? Math.min(portion,Math.max(0,row.cap-row.base-row.award-row.senior)) : portion;
  row.fundTotal = row.base + row.award + row.senior + row.add + row.individual;
  row.total = row.fundTotal + row.budget;
 }
 // Round final payouts, preserving external budget amounts and the fund ceiling.
 const rounded = rows.map(row => ({row, target: Math.max(0,Math.round(row.total/1000)*1000-row.budget)}));
 for (const entry of rounded) {
  if(entry.row.cap && entry.target>entry.row.cap && entry.target>entry.row.fundTotal) entry.target=entry.row.fundTotal;
 }
 let roundedSpent=rounded.reduce((n,e)=>n+e.target,0);
 for (const e of [...rounded].sort((a,b)=>(b.target-b.row.fundTotal)-(a.target-a.row.fundTotal))) {
  if(roundedSpent<=fund)break;
  if(e.target>e.row.fundTotal && e.target>=1000){e.target-=1000;roundedSpent-=1000;}
 }
 if(roundedSpent<=fund && sum(rows,'fundTotal')<=fund) for(const {row,target} of rounded){
  row.rounding=target-row.fundTotal;
  row.fundTotal=target;
  row.total=target+row.budget;
 }
 const spent = sum(rows,'fundTotal');
 return {rows,base,individual,spent,remaining:fund-spent,other:sum(rows,'budget')};
 }
 for(const row of rows){row.fixed=0;row.actionPay=0;row.deduction=0;row.base=0;}
 const individual=sum(rows,'individual');
 let left=fund-individual;
 const awards=share(rows.map(row=>row.requestedAward),left);
 left-=awards.reduce((a,b)=>a+b,0);
 const senior=share(rows.map(row=>row.requestedSenior),left);
 left-=senior.reduce((a,b)=>a+b,0);
 const weights=rows.map(row=>row.participates?Math.max(0,Math.trunc(row.points)):0);
 const weight=weights.reduce((a,b)=>a+b,0);
 const available=Math.max(0,left);
 const pool=available*0.9;
 const prizes=[available*0.05,available/30,available/60];
 const ranked=weights.map((w,i)=>({w,i})).filter(x=>x.w>0).sort((a,b)=>b.w-a.w);
 const top=weights.map(()=>0);
 for(let j=0;j<ranked.length&&j<3;){let k=j+1;while(k<ranked.length&&ranked[k].w===ranked[j].w)k++;const reward=prizes.slice(j,Math.min(k,3)).reduce((a,b)=>a+b,0);for(let n=j;n<k;n++)top[ranked[n].i]=reward/(k-j);j=k;}
 const unused=available-pool-top.reduce((a,b)=>a+b,0);
 const shares=weights.map(w=>weight?(pool+unused)*w/weight:0);
 const gross=rows.map((row,i)=>row.individual+awards[i]+senior[i]+shares[i]+top[i]);
 const min=Math.max(0,Math.ceil((cfg.payoutMinimum??100000)/1000)*1000);
 const active=weights.map((w,i)=>w>0?i:-1).filter(i=>i>=0);
 const minimumImpossible=active.length*min>fund || active.reduce((n,i)=>n+Math.max(0,min-gross[i]),0)>active.reduce((n,i)=>n+Math.max(0,gross[i]-min),0)+0.00001;
 if(!minimumImpossible){const need=active.reduce((n,i)=>n+Math.max(0,min-gross[i]),0);const surplus=active.reduce((n,i)=>n+Math.max(0,gross[i]-min),0);for(const i of active)gross[i]=gross[i]<min?min:gross[i]-(surplus?need*(gross[i]-min)/surplus:0);}
 for(const [i,row] of rows.entries()){row.award=awards[i];row.senior=senior[i];row.add=shares[i]+top[i];row.budget=0;row.fundTotal=Math.floor(gross[i]/1000)*1000;row.total=row.fundTotal;}
 if(weight&&individual<=fund){let rest=fund-sum(rows,'fundTotal');const order=rows.map((row,i)=>({i,r:gross[i]-row.fundTotal})).filter(x=>gross[x.i]>0).sort((a,b)=>b.r-a.r||weights[b.i]-weights[a.i]||a.i-b.i);for(const x of order){if(rest<1000)break;rows[x.i].fundTotal+=1000;rows[x.i].total+=1000;rest-=1000;}}
 const penalties=rows.map(row=>{const p=Number(adjustments[row.person.id]?.penalty);return [10,20,30,40,50].includes(p)?p:0;});
 let withheld=0;
 for(const [i,row] of rows.entries()){row.penalty=penalties[i];row.beforePenalty=row.total;row.penaltyAmount=Math.round(row.total*row.penalty/100/1000)*1000;row.total-=row.penaltyAmount;row.fundTotal=row.total;withheld+=row.penaltyAmount;}
 const recipients=rows.map((row,i)=>({row,i,w:penalties[i]===0?weights[i]:0})).filter(x=>x.w>0);
 const recipientWeight=recipients.reduce((n,x)=>n+x.w,0);
 if(recipientWeight&&withheld){let units=withheld/1000;for(const x of recipients){const exact=units*x.w/recipientWeight;x.units=Math.floor(exact);x.remainder=exact-x.units;}let rest=units-recipients.reduce((n,x)=>n+x.units,0);recipients.sort((a,b)=>b.remainder-a.remainder||b.w-a.w||a.i-b.i);for(const x of recipients){const bonus=(x.units+(rest>0?1:0))*1000;if(rest>0)rest--;x.row.total+=bonus;x.row.fundTotal+=bonus;}}
 const penaltyImpossible=withheld>0&&!recipientWeight;
 const spent=sum(rows,'fundTotal');
 return {rows,base:0,individual,spent,remaining:fund-spent,other:sum(rows,'budget'),pointValue:weight?(pool+unused)/weight:0,pointWeight:weight,minimumImpossible,penaltyImpossible};

}

function node(tag,text,className) {
 const el = document.createElement(tag);
 if (text != null) el.textContent = text;
 if (className) el.className = className;
 return el;
}
function button(label,callback,primary=false) {
 const el = node('button',label,primary ? 'action' : 'action secondary');
 el.type = 'button';
 el.addEventListener('click',callback);
 return el;
}
function numberInput(value,max=maxAmount) {
 const el = document.createElement('input');
 Object.assign(el,{type:'number',min:0,max,step:1,required:true,value});
 return el;
}
function labeled(label,input) {
 const el = node('label',label);
 el.append(input);
 return el;
}
function checkbox(label,checked) {
 const input = document.createElement('input');
 Object.assign(input,{type:'checkbox',checked});
 return {input,label:labeled(label,input)};
}
function table(headers) {
 const t = node('table',null,'fakeTable');
 const header = t.createTHead().insertRow();
 for (const label of headers) header.append(node('th',label));
 t.createTBody();
 const wrap = node('div',null,'payrollScroll');
 wrap.append(t);
 return {wrap,body:t.tBodies[0]};
}
function rowOf(body,values) {
 const row = body.insertRow();
 for (const value of values) {
  const cell = row.insertCell();
  if (value instanceof Node) cell.append(value);
  else cell.textContent = value ?? '';
 }
 return row;
}
function csv(rows,week) {
 const value = input => {
  let text = String(input ?? '');
  if (/^[\s]*[=+@-]/.test(text)) text = "'"+text;
  return '"'+text.replaceAll('"','""')+'"';
 };
 download('\uFEFF'+rows.map(row => row.map(value).join(';')).join('\r\n'),'vedomost-'+week+'.csv','text/csv;charset=utf-8');
}
function download(data,name,type) {
 const url = URL.createObjectURL(new Blob([data],{type}));
 const link = node('a');
 link.href = url;
 link.download = name;
 link.click();
 setTimeout(() => URL.revokeObjectURL(url),2000);
}
function reportError(error) {
 return error.code === '40001' ? 'Данные уже изменились. Обнови раздел и повтори ввод.'
  : error.code === '42501' ? 'Доступ к разделу изменился.' : 'Не удалось сохранить данные. Проверь значения и повтори.';
}

export function setupPayroll({rpc, allowed, currentWeek, period, catalogFor, refreshCatalog, go, formatPeriod, openReport}) {
 const panel = document.getElementById('portalPayroll');
 const setup = document.getElementById('payrollConfig');
 const date = document.getElementById('payrollWeek');
 const workspace = document.getElementById('payrollWorkspace');
 const status = document.getElementById('payrollStatus');
 let epoch = 0;
 let dirty = false;
 const update = async (target,task) => {
  target.disabled = true;
  try { await task(); } finally { target.disabled = false; }
 };
 async function call(name,args) {
  const {data,error} = await rpc(name,args);
  if (error) throw error;
  return data;
 }
 async function viewConfig() {
  const version = ++epoch;
  setup.textContent = 'Загрузка ставок…';
  const week = currentWeek();
  try {
   await refreshCatalog();
   const data = await call('portal_payroll_week',{selected_week:week,settings_only:true});
   if (!allowed() || version !== epoch) return;
   const catalog = catalogFor(week);
   const cfg = settingsFor(data.rules?.settings,catalog);
   const form = node('form',null,'payrollForm');
   const message = node('p','Настройки действуют с недели '+formatPeriod(...period(week,0))+'.','muted');
   message.setAttribute('role','status');
   const fields = new Map();
   for (const [title,entries] of settingGroups) {
    const group = node('fieldset');
    group.append(node('legend',title));
    for (const [key,label,max,min = 0] of entries) {
     const input = numberInput(cfg[key],max);
     input.min = min;
     fields.set(key,input);
     group.append(labeled(label,input));
    }
    if (title === 'Фонд и срок') {
     const select = node('select');
     weekdays.forEach((day,index) => select.add(new Option(day,index)));
     select.value = cfg.deadlineDay;
     fields.set('deadlineDay',select);
     group.append(labeled('День окончания отчётной недели',select));
    }
    form.append(group);
   }
   const wages = table(['Роль',...salaryFields.map(([,label]) => label)]);
   const salaryInputs = {};
   for (const [id,label] of Object.entries(positions)) {
    const inputs = salaryFields.map(([key]) => numberInput(cfg.positions[id][key]));
    salaryFields.forEach(([,label],i) => inputs[i].setAttribute('aria-label',label+' — '+positions[id]));
    rowOf(wages.body,[label,...inputs]);
    salaryInputs[id] = inputs;
   }
   form.append(node('h3','Оклады по ролям'),wages.wrap);
   const rates = table(['Действие','Баллы за раз','Выплата за раз','Входит в план по действиям']);
   const inputs = [];
   for (const action of catalog.actions) {
    const rate = cfg.rates[action.id];
    const pay = numberInput(rate.pay);
    pay.setAttribute('aria-label','Выплата за раз — '+action.title);
    const plan = checkbox('Учитывать',rate.plan);
    plan.input.setAttribute('aria-label','Входит в план — '+action.title);
    rowOf(rates.body,[action.title,action.rate,pay,plan.label]);
    inputs.push([action.id,pay,plan.input]);
   }
   form.append(node('h3','Выплаты за действия'),rates.wrap);
   const save = node('button','Сохранить настройки выплат','action');
   save.type = 'submit';
   form.append(save,button('Восстановить значения по умолчанию',() => {
    const defaults = settingsFor(null,catalog);
    for (const [key,input] of fields) input.value = defaults[key];
    for (const [id,inputs] of Object.entries(salaryInputs)) salaryFields.forEach(([key],i) => {inputs[i].value = defaults.positions[id][key];});
    for (const [id,pay,plan] of inputs) {pay.value = defaults.rates[id].pay;plan.checked = defaults.rates[id].plan;}
    message.textContent = 'Значения восстановлены в форме. Нажми «Сохранить настройки выплат», чтобы применить.';
   }),message);
   form.addEventListener('submit',async event => {
    event.preventDefault();
    if (!allowed()) return;
    if (week !== currentWeek()) {message.textContent = 'Началась новая неделя. Открой настройки снова.';return;}
    if (!window.confirm('Пересчитать выплаты с выбранной недели по новым ставкам?')) return;
    const values = {...cfg,...Object.fromEntries([...fields].map(([key,input]) => [key,Number(input.value)])),
     rates:{...cfg.rates,...Object.fromEntries(inputs.map(([id,pay,plan]) => [id,{pay:pay.valueAsNumber,plan:plan.checked}]))},
     positions:Object.fromEntries(Object.entries(salaryInputs).map(([id,inputs]) =>
      [id,Object.fromEntries(salaryFields.map(([key],i) => [key,inputs[i].valueAsNumber]))]))
    };
    await update(save,async () => {
     try {
      await call('portal_save_payroll_rules',{selected_week:week,expected_revision:data.rules?.revision ?? null,new_settings:values});
      await viewConfig();
     } catch (error) {if (form.isConnected) message.textContent = reportError(error);}
    });
   });
   setup.replaceChildren(form);
  } catch {
   if (allowed() && version === epoch) setup.textContent = 'Не удалось загрузить настройки выплат.';
  }
 }

 async function view(week) {
  const version = ++epoch;
  dirty = false;
  date.value = week;
  workspace.replaceChildren();
  status.textContent = 'Загрузка ведомости…';
  try {
   const [data] = await Promise.all([call('portal_payroll_overview',{selected_week:week}),refreshCatalog()]);
   if (!allowed() || version !== epoch) return;
   render(week,data);
   status.textContent = formatPeriod(...period(week,0));
  } catch {
   if (allowed() && version === epoch) status.textContent = 'Не удалось загрузить ведомость. Попробуй обновить раздел.';
  }
 }
 function render(week,data) {
  const catalog = catalogFor(week);
  const cfg = settingsFor(data.rules?.settings,catalog);
  const weekData = data.week;
  const settings = {fund:weekData?.fund || 0,adjustments:{...weekData?.adjustments}};
  const minimum=numberInput(Number(localStorage.getItem('vkPayrollMinimum') ?? 100000));minimum.step=1000;
  const deadlineTimestamp = deadlineFor(week,cfg);
  const deadline = new Intl.DateTimeFormat('ru-RU',{timeZone:'Europe/Moscow',dateStyle:'short',timeStyle:'short'}).format(deadlineTimestamp);
  const form = node('form',null,'payrollForm');
  const fund = numberInput(settings.fund);
  const note = node('textarea');
  note.maxLength = 1000;
  note.value = weekData?.note || '';
  note.rows = 2;
  const notice = node('p',null,'muted');
  notice.setAttribute('role','status');
  const summary = node('p',null,'payrollSummary');
  const output = node('div');
  const editor = node('div');
 const individualPanel = node('details');
 individualPanel.open = true;
 individualPanel.append(node('summary','Индивидуальные премии из общего фонда'));
 individualPanel.append(node('p','Суммы резервируются до распределения остатка. Снятая галочка исключает только долю остатка; индивидуальные выплаты сохраняются.','muted'));
 const individualRows = node('div');
 individualPanel.append(individualRows);
  const save = node('button','Сохранить фонд и выплаты','action');
  save.type = 'submit';
  const filter = node('select');
  filter.add(new Option('Все статусы',''));
  for (const [id,label] of Object.entries(statuses)) filter.add(new Option(label,id));
  const search = node('input');
  search.type = 'search';
  search.placeholder = 'Имя или статик';
  const groups = node('div',null,'row');
  const allActions = checkbox('Показать все действия',false);
  const recipients = node('select');
  const recipientFor = person => data.recipients?.[person.reportId] || '—';
  recipients.add(new Option('Все адресаты',''));
  for (const recipient of new Set(data.people.filter(person => person.reportId).map(recipientFor))) recipients.add(new Option(recipient,recipient));
  const balance = node('p',null,'muted');
  const transfer = button('Перенести остаток в бюджет штаба',async () => {
   if (!allowed() || dirty) return;
   if(calculation.pointValue!==undefined)summary.textContent='90% по баллам · 10% топ-3 · Баллов к распределению: '+format(calculation.pointWeight)+' · За 1 балл: '+calculation.pointValue.toLocaleString('ru-RU',{maximumFractionDigits:2})+' ₽ · '+summary.textContent;
   if(calculation.penaltyImpossible)summary.textContent+=' · Нет сотрудников без штрафов для перераспределения';
   if(calculation.minimumImpossible)summary.textContent+=' · Фонда недостаточно для минимальной премии';
   const remainder = Math.max(0,calculation.remaining);
   if (!window.confirm('Записать в бюджет штаба остаток '+format(remainder)+' за эту неделю?')) return;
   await update(transfer,async () => {
    try {
     await call('portal_transfer_payroll_remainder',{selected_week:week,expected_stamp:data.stamp,
      expected_transfer:data.transfer ?? null,remainder});
     await view(week);
    } catch (error) {if (form.isConnected) notice.textContent = reportError(error);}
   });
  });
  const pendingInTime = data.people.some(person => person.status === 'pending' && Date.parse(person.submitted) <= deadlineTimestamp);
  groups.append(labeled('Статус',filter),labeled('Адресат',recipients),labeled('Поиск',search));
  const visibility=node('p',null,'muted');
  visibility.setAttribute('role','status');
  const resetFilters=button('Показать весь список',()=>{
   filter.value='';recipients.value='';search.value='';draw();
  });
  groups.append(resetFilters,visibility);
  let calculation;
  for (const p of data.people) {
   const extra = settings.adjustments[p.id] || zeroAdjustments;
   const field = node("fieldset");
   field.append(node("legend",p.name+(p.static ? " · "+p.static : "")));
   const manual = numberInput(extra.individual || 0);
   const participate = checkbox("Участвует в распределении остатка",extra.participates !== false);
   const apply = () => {
    if (!manual.validity.valid) {save.disabled=true;return;}
    settings.adjustments[p.id] = {...zeroAdjustments,...settings.adjustments[p.id],individual:manual.valueAsNumber,participates:participate.input.checked};
    dirty=true;draw();
   };
   manual.addEventListener("input",apply);
   participate.input.addEventListener("change",apply);
   field.append(labeled("Индивидуальная премия",manual),participate.label);
   individualRows.append(field);
  }
  const readFund = () => fund.validity.valid ? fund.valueAsNumber : 0;
  const draw = () => {
   settings.fund = readFund();
   calculation = calculatePayroll(data.people,{...cfg,payoutMinimum:minimum.validity.valid?minimum.valueAsNumber:100000},catalog,settings.fund,settings.adjustments,week);
   const query = search.value.trim().toLocaleLowerCase('ru');
   const rows = calculation.rows.filter(row => {
    const state = row.person.status || 'missing';
    return (!filter.value || (filter.value==='late'?row.late:state===filter.value)) && (!recipients.value || recipientFor(row.person) === recipients.value) &&
     [row.person.name,row.person.static].some(value => value?.toLocaleLowerCase('ru').includes(query));
   });
   rows.sort((a,b)=>b.total-a.total||String(a.person.name).localeCompare(String(b.person.name),'ru'));
   visibility.textContent='Показано: '+rows.length+' из '+calculation.rows.length+' · Отправили отчёт: '+data.people.filter(p=>p.reportId).length+' · Есть одобренный отчёт: '+data.people.filter(p=>p.approvedId).length;
   const roster=node('div',null,'bonusSimpleList');
   roster.append(node('h3','Ведомость премий'));
   for(const row of rows){
    const p=row.person;
    const line=node('div',null,'bonusSimpleRow');
    const person=node('div');
    const name=button(p.name,()=>edit(row));
    name.style.cssText='text-align:left;padding:0;border:0;background:transparent;color:inherit;font-weight:700;white-space:normal';
    const earned=p.combined?Number(p.manualPoints||0)+Number(p.reportPoints||0):row.points;
    person.append(name,node('small','Статик: '+(p.static||'—')+' · Зачтено: '+earned+' балл.'));
    if(earned!==row.points)person.append(node('small','К расчёту премии: '+row.points+' балл. · Одобренный отчёт сдан после срока','muted'));
    person.append(node('small','Отчёт: '+(statuses[p.status]||'Не сдали')+(row.late?' · После срока':''),'muted'));
    if(row.penalty)person.append(node('small','Штраф '+row.penalty+'% · −'+format(row.penaltyAmount)+' ₽','muted'));
    line.append(person,node('b',format(row.total)+' ₽'));
    roster.append(line);
   }
   output.replaceChildren(rows.length?roster:node('p','Сотрудники не найдены.'));
   drawPenalties();
   save.disabled = !!calculation.penaltyImpossible || !minimum.validity.valid || !!calculation.minimumImpossible || !fund.validity.valid || calculation.remaining < 0 || !!individualRows.querySelector('input:invalid');
   summary.textContent = 'Индивидуальные премии '+format(calculation.individual)+' · Базовые выплаты '+format(calculation.base)+' · Из фонда '+format(calculation.spent)+' · Остаток '+format(calculation.remaining)+' · Из отдельного бюджета '+format(calculation.other);
   const remainder = Math.max(0,calculation.remaining);
   const transferable = !!weekData && Date.now() > deadlineTimestamp && !pendingInTime;
   transfer.hidden = week >= '2026-11-30' || !transferable || (data.transfer ?? 0) === remainder;
   transfer.disabled = dirty;
   transfer.textContent = data.transfer == null ? 'Перенести остаток в бюджет штаба' : 'Обновить перенос остатка';
   balance.hidden = week >= '2026-11-30';
   balance.textContent = 'Баланс бюджета штаба: '+format(data.balance ?? 0);
   if (data.transfer != null) balance.textContent += ' · Перенесено за эту неделю: '+format(data.transfer);
   if (data.transfer != null && data.transfer !== remainder) balance.textContent += ' · Ведомость изменилась после переноса';
   if (pendingInTime) balance.textContent += ' · Остаток можно перенести после проверки отчётов, сданных в срок';
   if (calculation.remaining < 0) summary.textContent += ' · Средств на базовые выплаты не хватает';
  };
  function edit(row) {
   const p = row.person;
   const extra = settings.adjustments[p.id] || zeroAdjustments;
   const edit = node('fieldset');
   edit.append(node('legend',p.name+(p.static ? ' · '+p.static : '')));
   const role = node('select');
   role.add(new Option('Из профиля',''));
   for (const [id,label] of Object.entries(positions)) role.add(new Option(label,id));
   role.value = extra.position || '';
   const award = numberInput(extra.award,cfg.awardMax);
   const senior = numberInput(extra.senior,cfg.seniorMax);
   const budget = numberInput(extra.budget);
   edit.append(labeled('Роль для расчёта этой недели',role),labeled('Награда из фонда',award),labeled('Премия старшего состава',senior),...(week < '2026-11-30' ? [labeled('Награда из отдельного бюджета',budget)] : []));
   const penalty=node('select');for(const n of [0,10,20,30,40,50])penalty.add(new Option(n?n+'%':'Без штрафа',String(n)));penalty.value=String(extra.penalty||0);
   const reason=node('textarea');reason.value=extra.penaltyReason||'';reason.maxLength=500;
   if(week >= '2026-11-30')edit.append(labeled('Штраф',penalty),labeled('Причина штрафа',reason),node('p','До штрафа: '+format(row.beforePenalty??row.total)+' ₽','muted'));
   const missing = row.eligible && row.level !== 'normal'
    ? 'До нормы: '+Math.max(0,cfg.pointTarget-row.points)+' баллов, '+Math.max(0,cfg.actionTarget-row.actions)+' действий.'
    : '';
   if (p.reportId) edit.append(button('Открыть отчёт в проверке',() => openReport(week,p)));
   edit.append(node('p',missing,'muted'),button('Применить к ведомости',() => {
    if(Number(penalty.value)&&!reason.value.trim()){reason.setCustomValidity('Укажи причину штрафа');reason.reportValidity();reason.setCustomValidity('');return;}
    if (![award,senior,budget].every(input => input.reportValidity())) return;
    if (award.valueAsNumber > 0 && award.valueAsNumber < cfg.awardMin) {
     award.setCustomValidity('Минимальная награда: '+format(cfg.awardMin));
     award.reportValidity();
     award.setCustomValidity('');
     return;
    }
    settings.adjustments[p.id] = {...settings.adjustments[p.id],award:award.valueAsNumber,senior:senior.valueAsNumber,budget:budget.valueAsNumber,position:role.value,penalty:Number(penalty.value),penaltyReason:Number(penalty.value)?reason.value.trim():''};
    dirty = true;
    editor.replaceChildren();
    notice.textContent = 'Изменения внесены в ведомость. Сохрани, чтобы они сохранились после обновления.';
    draw();
   }),button('Закрыть',() => editor.replaceChildren()));
   editor.replaceChildren(edit);
   edit.scrollIntoView({block:'nearest'});
  }
  const penaltyPanel=node('fieldset');
  penaltyPanel.hidden=true;
  const penaltyList=node('div',null,'bonusSimpleList');
  const penaltyPerson=node('select');
  penaltyPerson.add(new Option('Выберите сотрудника',''));
  for(const p of [...data.people].sort((a,b)=>String(a.name).localeCompare(String(b.name),'ru')))penaltyPerson.add(new Option(p.name+' · '+(p.static||'—'),p.id));
  const penaltyRate=node('select');
  for(const n of [0,10,20,30,40,50])penaltyRate.add(new Option(n?n+'%':'Без штрафа',String(n)));
  const penaltyReason=node('textarea');penaltyReason.maxLength=500;
  const penaltyMessage=node('p',null,'muted');
  function loadPenalty(){const x=settings.adjustments[penaltyPerson.value]||{};penaltyRate.value=String(x.penalty||0);penaltyReason.value=x.penaltyReason||'';}
  penaltyPerson.addEventListener('change',loadPenalty);
  function setPenalty(id,rate,reason){if(!allowed()||!id)return;settings.adjustments[id]={...zeroAdjustments,...settings.adjustments[id],penalty:rate,penaltyReason:rate?reason:''};dirty=true;draw();loadPenalty();penaltyMessage.textContent='Изменения применены. Сохраните ведомость.';}
  penaltyPanel.append(node('legend','Штрафы сотрудников'),labeled('Сотрудник',penaltyPerson),labeled('Размер штрафа',penaltyRate),labeled('Причина',penaltyReason),button('Применить штраф',()=>{if(!penaltyPerson.value){penaltyMessage.textContent='Выберите сотрудника.';return;}const rate=Number(penaltyRate.value);if(rate&&!penaltyReason.value.trim()){penaltyMessage.textContent='Укажите причину штрафа.';return;}setPenalty(penaltyPerson.value,rate,penaltyReason.value.trim());}),penaltyMessage,penaltyList);
  function drawPenalties(){penaltyList.replaceChildren(node('h3','Назначенные штрафы'));const fined=calculation.rows.filter(r=>r.penalty);if(!fined.length)penaltyList.append(node('p','Штрафов нет.','muted'));for(const r of fined){const line=node('div',null,'bonusSimpleRow');const info=node('div');info.append(node('b',r.person.name),node('p',r.penalty+'% · −'+format(r.penaltyAmount)+' ₽'),node('small',settings.adjustments[r.person.id]?.penaltyReason||'—'));const actions=node('div',null,'row');actions.append(button('Изменить',()=>{penaltyPerson.value=r.person.id;loadPenalty();penaltyPerson.focus();}),button('Отменить',()=>{if(window.confirm('Отменить штраф сотрудника '+r.person.name+'?'))setPenalty(r.person.id,0,'');}));line.append(info,actions);penaltyList.append(line);}}
  const tabs=node('div',null,'row');
  const payrollTab=button('Ведомость',()=>{penaltyPanel.hidden=true;output.hidden=false;editor.hidden=false;groups.hidden=false;individualPanel.hidden=false;});
  const penaltyTab=button('Штрафы',()=>{editor.replaceChildren();penaltyPanel.hidden=false;output.hidden=true;editor.hidden=true;groups.hidden=true;individualPanel.hidden=true;drawPenalties();});
  tabs.append(payrollTab,penaltyTab);tabs.hidden=week<'2026-11-30';
  const controls = node('div',null,'row');
  const list = () => [['Имя Фамилия','Статик','Сумма премии'],...[...calculation.rows].sort((a,b)=>b.total-a.total||String(a.person.name).localeCompare(String(b.person.name),"ru")).map(row => [row.person.name,row.person.static,row.total])];
  controls.append(save,button('Копировать ведомость',async () => {
    const value = list().slice(1).filter(row=>row[2]>0).map(row => row.join(' | ')).join('\n');
    if (!value) {notice.textContent = 'Нет сотрудников для копирования.';return;}
    try {await navigator.clipboard.writeText(value);notice.textContent = 'Ведомость скопирована.';}
    catch {const field=node('textarea');field.value=value;field.readOnly=true;controls.append(field);field.select();notice.textContent='Выделенный список можно скопировать вручную.';}
   }),button('Скачать ведомость CSV',() => csv(list(),week)),
   button('Скачать список TXT',() => {
    const lines = list().slice(1).map(row => row.join(' | '));
    download(lines.join('\n'),'vedomost-'+week+'.txt','text/plain;charset=utf-8');
   }));
  form.append(node('p','Срок сдачи: '+deadline+' МСК','muted'),labeled('Общий фонд',fund),labeled('Минимальная премия',minimum),labeled('Примечание к ведомости',note),controls,notice,
   tabs,penaltyPanel,individualPanel,summary,balance,transfer,groups,editor,output);
  if (data.archive.length) {
   const archive = node('details');
   archive.append(node('summary','Удалённые отчёты · '+data.archive.length));
   const list = node('ul');
   for (const item of data.archive) list.append(node('li',(item.name || 'Сотрудник')+' · '+new Date(item.deletedAt).toLocaleString('ru-RU')+' · '+(statuses[item.status] || '—')));
   archive.append(list);
   form.append(archive);
  }
  form.addEventListener('submit',async event => {
   event.preventDefault();
   if (!allowed()) return;
   if(calculation.penaltyImpossible){notice.textContent='Нет получателей без штрафов для перераспределения.';return;}
   if(week >= '2026-11-30' && (fund.valueAsNumber%1000!==0 || (fund.valueAsNumber>0 && calculation.pointWeight===0))){notice.textContent='Для полного распределения нужен фонд, кратный 1000, и участники с баллами.';return;}
   if (!fund.validity.valid || individualRows.querySelector('input:invalid') || calculation.remaining < 0) {notice.textContent = 'Проверь суммы: фонд не должен быть превышен.';return;}
   if (editor.childElementCount) {notice.textContent = 'Примени или закрой открытое изменение сотрудника.';return;}
   if (settings.fund && (settings.fund < cfg.fundMin || settings.fund > cfg.fundMax)) {
    notice.textContent = 'Фонд должен быть от '+format(cfg.fundMin)+' до '+format(cfg.fundMax)+'.';
    return;
   }
   await update(save,async () => {
    try {
     await call('portal_save_payroll_week',{selected_week:week,expected_revision:weekData?.revision ?? null,
      new_fund:settings.fund,new_note:note.value,new_adjustments:settings.adjustments});
     await view(week);
     if (allowed() && date.value === week) status.textContent = 'Ведомость сохранена · '+formatPeriod(...period(week,0));
    } catch (error) {if (form.isConnected) notice.textContent = reportError(error);}
   });
  });
  minimum.addEventListener('input',()=>{if(minimum.validity.valid)localStorage.setItem('vkPayrollMinimum',String(minimum.valueAsNumber));draw();});
  fund.addEventListener('input',() => {dirty=true;draw();});
  note.addEventListener('input',() => {dirty=true;transfer.disabled=true;});
  search.addEventListener('input',draw);
  filter.addEventListener('change',draw);
  recipients.addEventListener('change',draw);
  allActions.input.addEventListener('change',draw);
  draw();
  workspace.replaceChildren(form);
 }
 function openWeek(week) {
  if (!allowed()) return;
  if (dirty && !window.confirm('Перейти к другой неделе без сохранения ведомости?')) return;
  panel.hidden = false;
  go(panel.id);
  view(week);
 }
 document.getElementById('portalOpenPayroll').addEventListener('click',() => openWeek(date.value || currentWeek()));
 document.getElementById('portalOpenPayrollConfig').addEventListener('click',viewConfig);
 document.getElementById('payrollDates').addEventListener('submit',event => {
  event.preventDefault();
  openWeek(period(date.value,0)[0]);
 });
 for (const step of panel.querySelectorAll('[data-payroll-week]')) step.addEventListener('click',() => {
  const offset = Number(step.dataset.payrollWeek);
  openWeek(offset ? period(date.value || currentWeek(),offset)[0] : currentWeek());
 });
 return {clear() {epoch++;dirty=false;date.value='';workspace.replaceChildren();setup.replaceChildren();}};
}

export function renderItemReview(container,items,review,save) {
 if (!Array.isArray(items) || !items.length) return;
 const detail = node('details',null,'payrollItemReview');
 detail.append(node('summary',save ? 'Проверить действия по отдельности' : 'Решение по каждому действию'));
 const form = node('form');
 const rows = table(['Действие','Заявлено','Зачтено','Комментарий']);
 const fields = items.map((item,index) => {
  const decision = review?.[index];
  const count = numberInput(decision?.count ?? item.count,item.count);
  count.setAttribute('aria-label','Зачтено — '+item.title);
  const note = node('input');
  note.maxLength = 500;
  note.value = decision?.note || '';
  note.setAttribute('aria-label','Комментарий — '+item.title);
  const choices=node('div');
  if(save){
   const accept=node('button','✓ Принять','action secondary'),reject=node('button','✕ Отклонить','action secondary');
   accept.type=reject.type='button';
   accept.onclick=()=>{count.value=item.count;note.value='';count.dispatchEvent(new Event('input',{bubbles:true}));};
   reject.onclick=()=>{count.value=0;count.dispatchEvent(new Event('input',{bubbles:true}));note.focus();};
   const reasons=node('select');
   reasons.append(new Option('Причина отказа…',''),...['Недостаточно доказательств','Некорректная ссылка','Работа не соответствует критерию','Повторное доказательство'].map(x=>new Option(x,x)));
   reasons.onchange=()=>{if(reasons.value)note.value=reasons.value;};
   choices.append(count,accept,reject);
   const comments=node('div');comments.append(note,reasons);
   rowOf(rows.body,[item.title,item.count,choices,comments]);
  }else rowOf(rows.body,[item.title,item.count,count.value,note.value]);
  return {count,note};
 });
 form.append(rows.wrap);
 if (save) {
  const submit = node('button','Одобрить с указанным количеством','action');
  submit.type = 'submit';
  const message = node('p',null,'muted');
  message.setAttribute('role','status');
  const preview=node('p',null,'muted');
  preview.setAttribute('aria-live','polite');
  const refresh=()=>{const valid=fields.every(({count})=>count.validity.valid&&Number.isInteger(count.valueAsNumber));preview.textContent=valid?'Будет зачтено: '+items.reduce((sum,item,i)=>sum+(Number(item.count)>0?Math.trunc(Number(item.points)*fields[i].count.valueAsNumber/Number(item.count)):0),0)+' баллов':'Проверьте количество принятых работ';submit.disabled=!valid;};
  form.addEventListener('input',refresh);
  form.append(preview,submit,message);
  refresh();
  form.onsubmit = async event => {
   event.preventDefault();
   if(fields.some(({count,note},i)=>count.valueAsNumber<Number(items[i].count)&&!note.value.trim())){message.textContent='Укажите причину для каждой отклонённой или частично принятой работы.';return;}
   if (!window.confirm('Одобрить отчёт с указанными количествами?')) return;
   submit.disabled = true;
   try {await save(fields.map(({count,note}) => ({count:count.valueAsNumber,note:note.value.trim()})));}
   catch (error) {message.textContent = reportError(error);}
   finally {submit.disabled = false;}
  };
 }
 detail.append(form);
 if(save)detail.open=true;
 container.append(detail);
}
