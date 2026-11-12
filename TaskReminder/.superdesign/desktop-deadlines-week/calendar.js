(() => {
  'use strict';
  const $ = id => document.getElementById(id);
  const pane = $('calendar-pane'), scroll = $('cal-scroll'), track = $('cal-pages');
  const tabs = [$('tab-deadlines'), $('tab-calendar')];
  const weekRange = $('range').textContent;
  const minutes = time => { const [h,m] = time.split(':').map(Number); return h * 60 + m; };
  const timeText = value => `${String(Math.floor(value / 60)).padStart(2,'0')}:${String(value % 60).padStart(2,'0')}`;
  const dateKey = offset => { const d=dayAt(offset); return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`; };
  const dateText = offset => { const d=dayAt(offset); return `${d.getMonth()+1}月${d.getDate()}日 ${labels[d.getDay()].replace('星期','周')}`; };
  const kindText = kind => ({event:'日历事件',task:'已安排任务',deadline:'截止时间'}[kind]);
  const fixtures = [
    {id:'orientation',day:0,allDay:true,title:'选课开放',color:'#9b91b7',kind:'event'},
    {id:'lecture',day:0,start:570,end:645,title:'ECON 400 · 课堂',color:'#8a9fbb',kind:'event'},
    {id:'meeting',day:0,start:615,end:660,title:'小组讨论 · 项目提纲',color:'#a68ea9',kind:'event'},
    {id:'lunch',day:0,start:735,end:780,title:'午餐 / 与同学碰面',color:'#99a58b',kind:'event'},
    {id:'evening',day:0,start:1200,end:1245,title:'线上读书小组',color:'#a68ea9',kind:'event'},
    {id:'consultation',day:1,start:600,end:645,title:'选课咨询',color:'#9b91b7',kind:'event'},
    {id:'office-hours',day:1,start:630,end:690,title:'Office hours · Statistics',color:'#8a9fbb',kind:'event'},
    {id:'all-day-tomorrow',day:1,allDay:true,title:'图书馆预约开放',color:'#99a58b',kind:'event'},
    {id:'overnight-start',day:1,start:1410,end:1440,title:'跨日出行 · 去程',color:'#99a58b',kind:'event'},
    {id:'overnight-end',day:2,start:0,end:45,title:'跨日出行 · 续',color:'#99a58b',kind:'event'},
    {id:'philosophy',day:2,start:840,end:915,title:'PHIL 163H · Seminar',color:'#b49b78',kind:'event'},
    {id:'project',day:3,start:660,end:720,title:'项目讨论',color:'#a68ea9',kind:'event'},
    ...['课程选课窗口','学生社团活动','图书馆展览','校园工作坊'].map((title,i)=>({id:`busy-all-day-${i}`,day:3,allDay:true,title,color:['#8a9fbb','#99a58b','#b49b78','#a68ea9'][i],kind:'event'})),
    {id:'yesterday',day:-1,start:660,end:720,title:'课程复习',color:'#8a9fbb',kind:'event'},
    {id:'next-week',day:7,start:540,end:600,title:'下周小组会议',color:'#a68ea9',kind:'event'}
  ];
  // Two independent sessions of the same task are intentional.
  const sessions = [
    {id:'work-am',day:0,start:525,end:570,taskID:1},
    {id:'work-pm',day:0,start:840,end:900,taskID:1},
    {id:'python-session',day:1,start:900,end:960,taskID:3},
    {id:'statistics-session',day:3,start:900,end:960,taskID:5}
  ];
  let activeTab='deadlines', selectedDay=0, firstCalendar=true, allDayExpanded=false;
  let busy=false, navigationTimer, wheelIdle, wheelGesture=null, pointerGesture=null, activeDetail=null;
  let itemsByKey=new Map();
  const reducedMotion=()=>matchMedia('(prefers-reduced-motion: reduce)').matches;

  function itemsOn(offset) {
    const events=fixtures.filter(e=>e.day===offset).map(e=>({...e}));
    const planned=sessions.filter(s=>s.day===offset).flatMap(s=>{
      const task=tasks.find(t=>t.id===s.taskID && !t.done);
      return task ? [{...s,kind:'task',title:task.title,color:task.color,progress:task.progress}] : [];
    });
    const deadlines=tasks.filter(t=>t.day===offset && !t.done).map(t=>({
      id:`due-${t.id}`,taskID:t.id,day:offset,kind:'deadline',title:t.title,color:t.color,
      allDay:!t.time,...(t.time ? {start:minutes(t.time),end:minutes(t.time)+25} : {})
    }));
    return [...events,...planned,...deadlines];
  }

  // Partition overlapping intervals without changing their actual start/end times.
  function columns(entries) {
    const sorted=entries.map(e=>({...e})).sort((a,b)=>a.start-b.start || a.end-b.end || a.id.localeCompare(b.id));
    let group=[], ends=[], groupEnd=-1;
    const finish=()=>{group.forEach(e=>e.columns=ends.length);group=[];ends=[];};
    for(const entry of sorted) {
      if(entry.start>=groupEnd) finish();
      let column=ends.findIndex(end=>end<=entry.start);
      if(column<0) column=ends.length;
      ends[column]=entry.end;entry.column=column;group.push(entry);groupEnd=Math.max(groupEnd,entry.end);
    }
    finish();return sorted;
  }

  function itemButton(item,offset,allDay=false) {
    const key=`${offset}:${item.id}`;itemsByKey.set(key,item);
    const color=`--event-color:${item.color}`;
    const label=`${dateText(offset)}，${kindText(item.kind)}，${item.title}，${allDay?'全天':item.kind==='deadline'?timeText(item.start):`${timeText(item.start)}至${timeText(item.end)}`}`;
    if(allDay) return `<button class="cal-all-day-item" data-cal-item="${esc(key)}" style="${color}" aria-label="${esc(label)}" title="${esc(label)}"><span class="cal-kind">${item.kind==='deadline'?'截止':'日历'}</span><span>${esc(item.title)}</span></button>`;
    const columnsCount=item.columns||1, column=item.column||0;
    const height=item.kind==='deadline'?23:Math.max(19,(Math.min(1440,item.end)-item.start)*56/60-1);
    const position=`top:${item.start*56/60}px;left:calc(37px + (100% - 42px) * ${column/columnsCount});width:calc((100% - 42px) / ${columnsCount} - 3px);height:${height}px`;
    const time=item.kind==='deadline'?`截止 ${timeText(item.start)}`:`${timeText(item.start)} – ${timeText(item.end)}`;
    return `<button class="cal-item is-${item.kind}" data-cal-item="${esc(key)}" style="${color};${position}" aria-label="${esc(label)}" title="${esc(label)}">${item.kind==='task'?`<span class="cal-progress" aria-hidden="true" style="width:${Math.max(0,Math.min(100,item.progress))}%"></span>`:''}<span class="cal-item-title">${item.kind==='deadline'?`${timeText(item.start)} · `:''}${esc(item.title)}</span>${item.kind!=='deadline'&&height>=32?`<span class="cal-item-time">${time}</span>`:''}${height>=66?`<span class="cal-item-kind">${kindText(item.kind)}</span>`:''}</button>`;
  }

  function pageHTML(offset) {
    const all=itemsOn(offset), timed=columns(all.filter(i=>!i.allDay));
    const now=new Intl.DateTimeFormat('en-US',{timeZone:'America/New_York',hour:'2-digit',minute:'2-digit',hourCycle:'h23'}).formatToParts(new Date());
    const currentMinutes=Number(now.find(p=>p.type==='hour').value)*60+Number(now.find(p=>p.type==='minute').value);
    return `<div class="cal-page" data-calendar-date="${dateKey(offset)}" role="group" aria-label="${dateText(offset)}" ${offset!==selectedDay?'inert aria-hidden="true"':''}><div class="cal-gutter"></div>${Array.from({length:25},(_,h)=>`<div class="cal-hour" aria-hidden="true" style="top:${h*56}px"><span class="cal-hour-label">${String(h).padStart(2,'0')}:00</span></div>`).join('')}${timed.map(i=>itemButton(i,offset)).join('')}${offset===0?`<div class="cal-now" style="top:${currentMinutes*56/60}px" aria-hidden="true"></div>`:''}${!all.length?'<div class="cal-empty">这一天没有事件或截止任务</div>':''}</div>`;
  }

  function renderAllDay() {
    const items=itemsOn(selectedDay).filter(i=>i.allDay), visible=allDayExpanded?items:items.slice(0,2);
    $('cal-all-day').hidden=!items.length;
    $('cal-all-day').innerHTML=`<span class="cal-all-day-label">全天</span><div class="cal-all-day-items">${visible.map(i=>itemButton(i,selectedDay,true)).join('')}${items.length>2?`<button class="cal-more" id="cal-all-day-more" aria-expanded="${allDayExpanded}">${allDayExpanded?'收起全天事项':`还有 ${items.length-2} 项`}</button>`:''}</div>`;
    $('cal-all-day-more')?.addEventListener('click',()=>{allDayExpanded=!allDayExpanded;renderAllDay();});
  }

  function updateHeader() {
    const isCalendar=activeTab==='calendar';
    drawer.classList.toggle('is-calendar',isCalendar);
    tabs.forEach((tab,index)=>{const selected=(index===1)===isCalendar;tab.setAttribute('aria-selected',selected);tab.tabIndex=selected?0:-1;});
    days.hidden=isCalendar;pane.hidden=!isCalendar;$('day-keyboard-help').hidden=isCalendar;document.querySelector('.cal-navigation').hidden=!isCalendar;
    if(isCalendar) {
      const entries=itemsOn(selectedDay), count=kind=>entries.filter(i=>i.kind===kind).length;
      $('range').textContent=dateText(selectedDay);
      $('task-count').textContent=`${count('event')} 事件 · ${count('task')} 安排 · ${count('deadline')} 截止`;
      $('footer-context').textContent=selectedDay===0?'今天':labels[dayAt(selectedDay).getDay()].replace('星期','周');
      $('cal-today').disabled=selectedDay===0;
    } else {
      $('range').textContent=weekRange;$('task-count').textContent=`${tasks.filter(t=>!t.done).length} 个待办`;$('footer-context').textContent='未来 7 天';
    }
  }

  function renderCalendar(keepScroll=true) {
    const top=keepScroll?scroll.scrollTop:8*56;
    const focusInPages=track.contains(document.activeElement);
    itemsByKey=new Map();track.style.transition='none';track.style.transform='translateX(-100%)';
    track.innerHTML=[selectedDay-1,selectedDay,selectedDay+1].map(pageHTML).join('');
    renderAllDay();scroll.scrollTop=top;pane.dataset.day=dateKey(selectedDay);updateHeader();
    if(focusInPages) scroll.focus({preventScroll:true});
  }

  function closeDetail(restoreFocus=false) {
    const previous=activeDetail;activeDetail=null;$('cal-detail').hidden=true;
    if(restoreFocus) {
      const item=[...pane.querySelectorAll('[data-cal-item]')].find(b=>b.dataset.calItem===previous);
      (item||scroll).focus({preventScroll:true});
    }
  }

  function showDetail(key) {
    const item=itemsByKey.get(key);if(!item)return;
    activeDetail=key;
    const time=item.allDay?'全天':item.kind==='deadline'?`截止于 ${timeText(item.start)}`:`${timeText(item.start)} – ${timeText(item.end)}`;
    $('cal-detail').innerHTML=`<div class="cal-detail-head"><span>${kindText(item.kind)}</span><button aria-label="关闭事项详情" id="cal-detail-close">×</button></div><h3>${esc(item.title)}</h3><p>${dateText(selectedDay)} · ${time}</p>${item.taskID?'<button class="detail-start" id="cal-detail-start">▷ 开始任务</button>':''}`;
    $('cal-detail').hidden=false;$('cal-detail-close').onclick=()=>closeDetail(true);
    if(item.taskID) $('cal-detail-start').onclick=()=>startTask(item.taskID);
  }

  function selectTab(value) {
    if(value===activeTab)return;
    cancelGesture();closeDetail();activeTab=value;
    if(value==='calendar') {
      clearDayHoverTimers();expandedDays.clear();renderDays();
      updateHeader();renderCalendar(!firstCalendar);firstCalendar=false;
    } else updateHeader();
  }

  function resetTranslation() {
    track.style.transition=reducedMotion()?'none':'transform 180ms cubic-bezier(.22,1,.36,1)';
    track.style.transform='translateX(-100%)';
  }
  function dragTranslation(delta) {
    track.style.transition='none';
    const amount=Math.max(-scroll.clientWidth*.70,Math.min(scroll.clientWidth*.70,delta));
    track.style.transform=`translateX(calc(-100% + ${amount}px))`;
  }
  function changeDay(direction,animate=true) {
    if(busy||!direction)return;
    busy=true;closeDetail();allDayExpanded=false;
    track.style.transition=animate&&!reducedMotion()?'transform 220ms cubic-bezier(.22,1,.36,1)':'none';
    track.style.transform=direction>0?'translateX(-200%)':'translateX(0%)';
    navigationTimer=setTimeout(()=>{
      selectedDay+=direction;renderCalendar(true);busy=false;
      $('cal-announcement').textContent=dateText(selectedDay);
    },animate&&!reducedMotion()?225:0);
  }
  function threshold(){return Math.max(42,Math.min(76,scroll.clientWidth*.22));}
  function cancelGesture() {
    clearTimeout(wheelIdle);wheelGesture=null;
    if(pointerGesture&&scroll.hasPointerCapture(pointerGesture.id))scroll.releasePointerCapture(pointerGesture.id);
    pointerGesture=null;
    if(!busy)resetTranslation();
  }

  // Trackpad and Magic Mouse horizontal wheel events. One gesture gets one day;
  // momentum is consumed until the input stream has gone quiet.
  pane.addEventListener('wheel',event=>{
    if(activeTab!=='calendar'||event.ctrlKey)return;
    let x=event.deltaX,y=event.deltaY;
    if(event.shiftKey&&Math.abs(x)<1){x=y;y=0;}
    const scale=event.deltaMode===1?16:event.deltaMode===2?scroll.clientWidth:1;
    x*=scale;y*=scale;
    if(wheelGesture?.axis==='x'&&Math.abs(y)>Math.abs(x)*1.8&&Math.abs(y)>12){cancelGesture();return;}
    if(!wheelGesture)wheelGesture={axis:null,x:0,y:0,committed:false};
    const gesture=wheelGesture;gesture.x+=x;gesture.y+=y;
    if(!gesture.axis&&Math.abs(gesture.x)+Math.abs(gesture.y)>6){
      if(Math.abs(gesture.x)>Math.abs(gesture.y)*1.25)gesture.axis='x';
      else if(Math.abs(gesture.y)>Math.abs(gesture.x)*1.15)gesture.axis='y';
    }
    clearTimeout(wheelIdle);
    wheelIdle=setTimeout(()=>{if(gesture===wheelGesture){if(!gesture.committed)resetTranslation();wheelGesture=null;}},200);
    if(gesture.axis!=='x')return;
    if(event.cancelable)event.preventDefault();event.stopPropagation();
    if(gesture.committed||busy)return;
    dragTranslation(-gesture.x);
    if(Math.abs(gesture.x)>=threshold()){gesture.committed=true;changeDay(gesture.x>0?1:-1);}
  },{passive:false});

  // Dragging empty timeline space is a direct fallback for prototype review.
  scroll.addEventListener('pointerdown',event=>{
    if(event.button!==0||busy||event.target.closest('button'))return;
    cancelGesture();pointerGesture={id:event.pointerId,x:event.clientX,y:event.clientY,axis:null};
  });
  scroll.addEventListener('pointermove',event=>{
    const gesture=pointerGesture;if(!gesture||gesture.id!==event.pointerId)return;
    const x=event.clientX-gesture.x,y=event.clientY-gesture.y;
    if(!gesture.axis&&Math.abs(x)+Math.abs(y)>8){
      gesture.axis=Math.abs(x)>Math.abs(y)*1.2?'x':'y';
      if(gesture.axis==='x')scroll.setPointerCapture(gesture.id);
    }
    if(gesture.axis==='x'){event.preventDefault();dragTranslation(x);}
  });
  scroll.addEventListener('pointerup',event=>{
    const gesture=pointerGesture;if(!gesture||gesture.id!==event.pointerId)return;
    const x=event.clientX-gesture.x;pointerGesture=null;
    if(scroll.hasPointerCapture(gesture.id))scroll.releasePointerCapture(gesture.id);
    if(gesture.axis==='x'&&Math.abs(x)>=threshold())changeDay(x<0?1:-1);else resetTranslation();
  });
  scroll.addEventListener('pointercancel',()=>{pointerGesture=null;resetTranslation();});
  pane.addEventListener('keydown',event=>{
    if(event.target.closest('#cal-detail'))return;
    if(event.key==='ArrowLeft'||event.key==='ArrowRight'){
      event.preventDefault();cancelGesture();changeDay(event.key==='ArrowRight'?1:-1);
    }
  });
  pane.addEventListener('click',event=>{
    const button=event.target.closest('[data-cal-item]');if(button)showDetail(button.dataset.calItem);
  });
  document.addEventListener('keydown',event=>{
    if(event.key==='Escape'&&activeDetail){event.preventDefault();event.stopImmediatePropagation();closeDetail(true);}
  },true);
  tabs.forEach((tab,index)=>{
    tab.onclick=()=>selectTab(index===0?'deadlines':'calendar');
    tab.onkeydown=event=>{
      if(['ArrowLeft','ArrowRight','Home','End'].includes(event.key)){
        event.preventDefault();const next=event.key==='Home'?0:event.key==='End'?1:1-index;
        selectTab(next===0?'deadlines':'calendar');tabs[next].focus();
      }
    };
  });
  $('cal-prev').innerHTML=svg('left');$('cal-next').innerHTML=svg('left');
  $('cal-prev').onclick=()=>{cancelGesture();changeDay(-1);};
  $('cal-next').onclick=()=>{cancelGesture();changeDay(1);};
  $('cal-today').onclick=()=>{if(busy)return;cancelGesture();closeDetail();selectedDay=0;allDayExpanded=false;renderCalendar(false);};
  $('reset').addEventListener('click',()=>{
    clearTimeout(navigationTimer);busy=false;cancelGesture();closeDetail();selectedDay=0;firstCalendar=true;allDayExpanded=false;
    if(activeTab!=='deadlines')selectTab('deadlines');else updateHeader();
  });
  drawer.addEventListener('edge-open',()=>updateHeader());
  drawer.addEventListener('edge-close',()=>{cancelGesture();closeDetail();});
  scroll.tabIndex=0;scroll.setAttribute('aria-label','当天时间轴，双指左右滑动切换日期');
  const params=new URLSearchParams(location.search);
  if(params.get('appearance')==='dark')document.documentElement.classList.add('dark');
  if(params.get('view')==='calendar')selectTab('calendar');
  if(params.get('open')==='1')openDrawer();
})();
