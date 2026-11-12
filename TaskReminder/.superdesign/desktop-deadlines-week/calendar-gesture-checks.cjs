// Dependency-free checks of the prototype's actual wheel/pointer handlers.
// Browser scrolling, visual layout and real hardware still require rendered review.
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
let now=0,nextID=0;const timers=new Map();
function advance(ms){const target=now+ms;while(true){const next=[...timers].filter(([,t])=>t.at<=target).sort((a,b)=>a[1].at-b[1].at)[0];if(!next)break;now=next[1].at;timers.delete(next[0]);next[1].fn();}now=target;}
const elements=new Map();
function element(id){
  const node={id,style:{},dataset:{},listeners:{},hidden:false,scrollTop:0,clientWidth:248,textContent:'Nov 11–17',tabIndex:0,
    classList:{toggle(){}},setAttribute(){},contains(){return false;},focus(){},querySelectorAll(){return [];},
    addEventListener(type,fn){this.listeners[type]=fn;},hasPointerCapture(){return false;},setPointerCapture(){},releasePointerCapture(){}};
  elements.set(id,node);return node;
}
for(const id of ['calendar-pane','cal-scroll','cal-pages','tab-deadlines','tab-calendar','drawer','days','range','cal-all-day','task-count','footer-context','cal-today','cal-detail','cal-announcement','cal-prev','cal-next','reset','day-keyboard-help'])element(id);
const context={console,URLSearchParams,Date,Intl,Math,Map,Set,
  setTimeout:(fn,delay)=>{const id=++nextID;timers.set(id,{fn,at:now+delay});return id;},clearTimeout:id=>timers.delete(id),
  document:{getElementById:id=>elements.get(id)||null,querySelector:()=>element('navigation'),addEventListener(){},activeElement:null},
  location:{search:'?view=calendar'},matchMedia:()=>({matches:false}),
  tasks:[{id:1,title:'A task',day:0,time:'23:59',progress:50,color:'#6b96b8'},{id:2,title:'All-day task',day:0,time:'',progress:0,color:'#6b96b8'}],
  dayAt:offset=>new Date(2026,10,11+offset,12),labels:['星期日','星期一','星期二','星期三','星期四','星期五','星期六'],
  esc:value=>String(value),svg:()=>'',drawer:elements.get('drawer'),days:elements.get('days'),
  clearDayHoverTimers(){},expandedDays:new Set(),renderDays(){},startTask(){},openDrawer(){}};
vm.runInNewContext(fs.readFileSync(__dirname+'/calendar.js','utf8'),context);
const pane=elements.get('calendar-pane'),scroll=elements.get('cal-scroll'),track=elements.get('cal-pages');
const day=()=>pane.dataset.day;
function wheel(x,y,extra={}){const e={deltaX:x,deltaY:y,deltaMode:0,ctrlKey:false,shiftKey:false,cancelable:true,prevented:false,preventDefault(){this.prevented=true;},stopPropagation(){},...extra};pane.listeners.wheel(e);return e;}
assert.equal(day(),'2026-11-11');
assert.equal(wheel(2,120).prevented,false);advance(300);assert.equal(day(),'2026-11-11','Vertical wheel must not navigate');
wheel(9,1);assert.match(track.style.transform,/9px/,'Small horizontal input must follow the gesture before committing');
wheel(30,1);wheel(30,1);
for(let i=0;i<20;i++){advance(35);wheel(16,0);}
assert.equal(day(),'2026-11-12','A continuous momentum stream must change exactly one day');advance(300);
wheel(-90,0);advance(300);assert.equal(day(),'2026-11-11','Reverse wheel returns to the preceding day');
wheel(10,0);advance(300);assert.equal(day(),'2026-11-11','Short gestures settle back without changing days');
assert.equal(wheel(160,0,{ctrlKey:true}).prevented,false);advance(300);assert.equal(day(),'2026-11-11','Pinch/zoom input is not day navigation');
wheel(0,90,{shiftKey:true});advance(300);assert.equal(day(),'2026-11-12','Shift-wheel is a desktop fallback');
const target={closest:()=>null};
pane.listeners.keydown({key:'ArrowLeft',target,preventDefault(){}});advance(300);assert.equal(day(),'2026-11-11','Arrow keys retain day navigation');
scroll.listeners.pointerdown({button:0,pointerId:1,clientX:180,clientY:100,target});
scroll.listeners.pointermove({pointerId:1,clientX:90,clientY:102,preventDefault(){}});
scroll.listeners.pointerup({pointerId:1,clientX:90});advance(300);assert.equal(day(),'2026-11-12','Left drag reveals the next day');
scroll.listeners.pointerdown({button:0,pointerId:2,clientX:100,clientY:100,target});
scroll.listeners.pointermove({pointerId:2,clientX:190,clientY:102,preventDefault(){}});
scroll.listeners.pointerup({pointerId:2,clientX:190});advance(300);assert.equal(day(),'2026-11-11','Right drag reveals the preceding day');
scroll.listeners.pointerdown({button:0,pointerId:3,clientX:180,clientY:100,target});
scroll.listeners.pointermove({pointerId:3,clientX:120,clientY:102,preventDefault(){}});
scroll.listeners.pointercancel();advance(300);assert.equal(day(),'2026-11-11','Cancelled pointer gestures do not navigate');
assert.match(track.innerHTML,/23:59/);assert.match(track.innerHTML,/24:00/);
console.log('PASS: axis separation, following preview, momentum lock, reverse/short/pinch/shift gestures, keyboard, left/right drag, cancellation and day-end deadline rendering.');
