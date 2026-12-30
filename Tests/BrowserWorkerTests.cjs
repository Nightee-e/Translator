const vm = require('node:vm');
const fs = require('node:fs');
const assert = require('node:assert/strict');
let handler;
let token = 'fixture-token-not-real';
let fetchCalls = [];
let replyPayload = { translation:'你好世界', provider:'Fixture' };
let status = 200;
let error = null;
const chrome = {
  runtime: { id:'fixture-extension', onMessage:{addListener(fn){handler=fn;}} },
  storage: { session:{ async get(key){ return {[key]:token}; } } }
};
const context = {
  chrome,
  AbortSignal,
  fetch: async (url, options)=>{
    fetchCalls.push({url,options});
    if(error) throw error;
    return {ok:status===200,async json(){return replyPayload;}};
  }
};
vm.runInNewContext(fs.readFileSync('BrowserExtension/worker.js','utf8'),context,{filename:'worker.js'});
const valid = { type:'translate',text:'Hello world',direction:'英 → 中' };
const sender = { id:'fixture-extension' };
let count=0;
function check(condition,label){assert.ok(condition,label);console.log('PASS: '+label);count++}
function invoke(msg=valid,source=sender){
  return new Promise((resolve,reject)=>{
    const result=handler(msg,source,resolve);
    if(result!==true) resolve(undefined);
  });
}
(async()=>{
  check(typeof handler==='function','extension registered its message listener');
  let out=await invoke(valid,{id:'other-extension'});
  check(out===undefined && fetchCalls.length===0,'foreign extension rejected');
  out=await invoke({...valid,type:'unknown'});
  check(out===undefined && fetchCalls.length===0,'invalid message type rejected');
  out=await invoke({...valid,text:'x'.repeat(6001)});
  check(out===undefined && fetchCalls.length===0,'oversized message rejected');
  out=await invoke({...valid,direction:'English'});
  check(out===undefined && fetchCalls.length===0,'invalid direction rejected');
  token='';out=await invoke();
  check(out.error.includes('令牌') && fetchCalls.length===0,'missing token stops dispatch');
  token='fixture-token-not-real';out=await invoke();
  check(out.translation==='你好世界' && fetchCalls.length===1,'worker returns fixture translation');
  let call=fetchCalls[0],body=JSON.parse(call.options.body);
  check(call.url==='http://127.0.0.1:18765/translate' && call.options.method==='POST' && call.options.headers.Authorization==='Bearer fixture-token-not-real' && body.text==='Hello world' && body.direction==='英 → 中' && !('token' in body),'only required text and direction forwarded to localhost with token in header');
  status=403;replyPayload={error:'未授权'};out=await invoke();
  check(out.error==='未授权','bridge HTTP failure displayed');
  error=new Error('fixture connection refused');out=await invoke();
  check(out.error==='fixture connection refused','bridge transport failure displayed');
  console.log(count+' worker checks passed (mock Chrome and transport, not actual browser)');
  const html=fs.readFileSync('BrowserExtension/popup.html','utf8');
  const directions=[...html.matchAll(/<option value="([^"]+)"/g)].map(m=>m[1]);
  assert.deepEqual(directions,['英 → 中','中 → 英']);
  assert.match(html,/<input[^>]+type="password"/);
  const fields=Object.fromEntries([...html.matchAll(/id="([^"]+)"/g)].map(m=>[m[1],{}]));
  const scripts=[];
  const popupChrome={
    storage:{session:{get:async()=>({token}),set:async()=>{}}},
    tabs:{query:async()=>[{id:1}]},
    scripting:{executeScript:async request=>scripts.push(request)}
  };
  vm.runInNewContext(fs.readFileSync('BrowserExtension/popup.js','utf8'),{
    chrome:popupChrome,document:{getElementById:id=>fields[id]}
  });
  await Promise.resolve();
  for (const direction of directions) {
    fields.direction.value=direction;
    await fields.translate.onclick();
    assert.equal(scripts.at(-1)?.args[0],direction);
  }
  await fields.clear.onclick();
  assert.equal(scripts.length,3);
  assert.ok(fields.status.textContent.includes('已清除'));
  console.log('Popup controls and both language directions passed (mock Chrome).');
})().catch(e=>{console.error(e);process.exitCode=1;});
