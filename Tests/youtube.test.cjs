const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const template = fs.readFileSync('Resources/youtube.js', 'utf8');
function video(overrides = {}) {
  return {currentTime:75, duration:300, paused:true, ended:false, seekable:{length:0},
    play(){this.paused=false;return Promise.resolve()}, pause(){this.paused=true}, ...overrides};
}
function run(v, action) {
  const code = template.replace('/*REQUEST*/', JSON.stringify({action}));
  return JSON.parse(vm.runInNewContext(code, {document:{title:'Тест - YouTube', querySelector:()=>v}}));
}
let v = video();
assert.equal(run(v,'seekForward').position,90);
assert.equal(run(v,'seekBack').position,75);
v.currentTime=4; assert.equal(run(v,'seekBack').position,0);
v.currentTime=292; assert.equal(run(v,'seekForward').position,300);
assert.equal(run(v,'toggle').playing,true);
assert.equal(run(v,'toggle').playing,false);
assert.equal(run(v,'play').playing,true);
assert.equal(run(v,'play').playing,true);
assert.equal(run(v,'pause').playing,false);
assert.equal(run(v,'pause').playing,false);
assert.equal(run(v,'status').title,'Тест');
assert.match(run(null,'toggle').error,/нет видеоплеера/);
const live = video({currentTime:95,duration:Infinity,seekable:{length:1,start:()=>40,end:()=>100}});
assert.equal(run(live,'seekForward').position,100);
live.currentTime=42; assert.equal(run(live,'seekBack').position,40);
const noDVR = video({duration:Infinity});
assert.match(run(noDVR,'seekBack').error,/не поддерживает перемотку/);
console.log('YouTube: exact 15-second seeks, bounds, live DVR and play/pause passed');

