const $ = id => document.getElementById(id);
chrome.storage.session.get("token").then(({token}) => $("token").value = token || "");
async function onTab(fn, args = []) {
  const [tab] = await chrome.tabs.query({active: true, currentWindow: true});
  if (!tab?.id) throw new Error("没有可用网页");
  return chrome.scripting.executeScript({target:{tabId:tab.id},func:fn,args});
}
$("translate").onclick = async () => {
  try {
    const token = $("token").value.trim();
    if (!token) throw new Error("请填写 Mac 应用中的令牌");
    await chrome.storage.session.set({token});
    await onTab(direction => {
      const controls = globalThis.__personalTranslator ??= { generation: 0 };
      const generation = ++controls.generation;
      document.querySelectorAll("[data-personal-translator]").forEach(n=>n.remove());
      const root = document.querySelector("article, main, [role=main]") || document.body;
      // Avoid translating code, equations, table structure, editable content, and nested blocks.
      const blocks = [...root.querySelectorAll("p,h1,h2,h3,h4,li,blockquote")].filter(n =>
        !n.closest("pre,code,math,svg,script,style,textarea,input,[contenteditable],.katex,.MathJax,nav,footer,header,table") &&
        !n.querySelector("pre,code,math,svg,.katex,.MathJax,p,li,table") &&
        n.getClientRects().length && n.innerText.trim().length >= 8 && n.innerText.length <= 6000
      ).slice(0,60);
      const status = document.createElement("div");
      status.dataset.personalTranslator = "status";
      Object.assign(status.style, {position:"fixed",bottom:"14px",right:"14px",zIndex:"2147483647",padding:"10px 14px",borderRadius:"8px",background:"#18345d",color:"white",font:"13px system-ui"});
      status.textContent = "Translator · 0 / " + blocks.length; document.body.append(status);
      (async () => {
        for(let i=0; i<blocks.length && controls.generation===generation; i++) {
          const node = blocks[i], original = node.innerText.trim();
          try {
            const response=await chrome.runtime.sendMessage({type:"translate",text:original,direction});
            if(controls.generation!==generation) break;
            if(response?.error) {status.textContent="Translator · "+response.error;return;}
            if(!node.isConnected || node.innerText.trim()!==original) continue;
            const translated=document.createElement("div");translated.dataset.personalTranslator="translation";
            translated.textContent=response.translation;
            Object.assign(translated.style,{borderLeft:"2px solid #3972c8",padding:"0 0 0 12px",margin:"6px 0 12px",lineHeight:"1.65",fontSize:"0.95em",whiteSpace:"pre-wrap",opacity:"0.95"});
            node.insertAdjacentElement("afterend",translated);
            status.textContent="Translator · "+(i+1)+" / "+blocks.length;
          }catch(e){status.textContent="Translator · "+String(e.message||e);return;}
        }
        if(controls.generation===generation) status.textContent="Translator · 已完成";
      })();
    },[$("direction").value]);
    $("status").textContent="已启动，网页内显示进度。";
  } catch(error) { $("status").textContent=error.message; }
};
$("clear").onclick=async()=>{
  try {
    await onTab(()=>{if(globalThis.__personalTranslator) globalThis.__personalTranslator.generation++;document.querySelectorAll("[data-personal-translator]").forEach(n=>n.remove());});
    $("status").textContent="已清除。";
  }catch(e){$("status").textContent=e.message;}
};
