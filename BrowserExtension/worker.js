chrome.runtime.onMessage.addListener((msg, sender, reply) => {
  if (sender.id !== chrome.runtime.id || msg?.type !== "translate" ||
      typeof msg.text !== "string" || msg.text.length > 6000 ||
      !["英 → 中", "中 → 英"].includes(msg.direction)) return;
  (async () => {
    try {
      const { token } = await chrome.storage.session.get("token");
      if (!token) throw new Error("请先在扩展面板填写连接令牌");
      const res = await fetch("http://127.0.0.1:18765/translate", {
        method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer " + token },
        body: JSON.stringify({ text: msg.text, direction: msg.direction }), cache: "no-store",
        signal: AbortSignal.timeout(45000)
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || "翻译失败");
      reply(data);
    } catch (error) { reply({ error: String(error.message || error) }); }
  })();
  return true;
});
