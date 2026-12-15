"use strict";
const $ = id => document.getElementById(id);
let token = "", offset = 0, selected = "", epoch = 0, timer;
let imageURL = "";
function element(tag, text, cls) {
  const el = document.createElement(tag);
  el.textContent = text;
  if (cls) el.className = cls;
  return el;
}
function notice(text = "") {
  $("notice").hidden = !text;
  $("notice").textContent = text;
}
function run(fn) {
  return async event => {
    event?.preventDefault();
    notice();
    try { await fn(); } catch (error) {
      notice(error instanceof TypeError ? "连接失败，请检查网络后重试。" : error.message);
    }
  };
}
function clearDetail(...nodes) {
  if (imageURL) URL.revokeObjectURL(imageURL);
  imageURL = "";
  $("detail").replaceChildren(...nodes);
}
function reset() {
  epoch++;
  clearTimeout(timer);
  token = selected = "";
  offset = 0;
  $("list").replaceChildren();
  clearDetail();
  $("filters").reset();
  $("inbox").hidden = $("exit").hidden = true;
  $("login").hidden = false;
  $("password").value = "";
}
async function api(path, method = "GET", data) {
  const current = token;
  const headers = {};
  if (token) headers.Authorization = "Bearer " + token;
  if (data) headers["Content-Type"] = "application/json";
  const r = await fetch(path, {method, headers, body:JSON.stringify(data), cache:"no-store",
    credentials:"omit", redirect:"error", signal:AbortSignal.timeout(20000)});
  if (current !== token) throw Error("登录状态已变化。");
  if (r.status === 401) {
    reset();
    throw Error(path === "login" ? "管理口令不正确。" : "登录已过期，请重新登录。");
  }
  if (r.status === 429) throw Error("操作过于频繁，请稍后重试。");
  if (!r.ok) throw Error("请求未完成，请刷新后再试。");
  if (r.status !== 204) return r.json();
}
function badge(item) {
  return element("span", item.status === "new" ? "待处理" : "已处理", "badge " + item.status);
}
const date = item => new Date(item.created * 1000).toLocaleString("zh-CN", {hour12:false});
function action(text, fn, cls) {
  const button = element("button", text, cls);
  button.onclick = run(fn);
  return button;
}
function showScreenshot(base64) {
  const bytes = Uint8Array.fromBase64 ? Uint8Array.fromBase64(base64)
    : Uint8Array.from(atob(base64), c => c.charCodeAt(0));
  imageURL = URL.createObjectURL(new Blob([bytes], {type:"image/jpeg"}));
  const image = element("img", "");
  image.alt = "用户提交的问题截图";
  image.src = imageURL;
  const row = element("div", "", "row");
  const view = element("div", "", "screenshot");
  const zoom = action("查看原尺寸", () => {
    zoom.textContent = view.classList.toggle("original") ? "适应宽度" : "查看原尺寸";
  });
  row.append(element("h2", "问题截图"), zoom);
  view.append(image);
  $("detail").append(row, view);
}
async function show(id) {
  const seq = ++epoch;
  selected = id;
  for (const btn of $("list").children) btn.setAttribute("aria-current", String(btn.dataset.id === id));
  const detail = $("detail");
  clearDetail(element("p", "正在读取…"));
  const item = await api("reports/" + id);
  if (seq !== epoch || !token) return;
  const row = element("div", "", "row");
  row.append(element("h2", "问题描述"), badge(item));
  detail.replaceChildren(row, element("small", date(item) + " · " + id), element("div", item.message, "message"));
  const actions = element("div", "", "actions");
  const pending = item.status === "new";
  actions.append(action(pending ? "标记已处理" : "重新打开", async () => {
    await api("reports/" + id, "PATCH", {status:pending ? "resolved" : "new"});
    await load();
  }));
  if (item.attached) actions.append(action("下载报告", () => {
    const url = URL.createObjectURL(new Blob([item.diagnostics], {type:"text/plain;charset=utf-8"}));
    const a = element("a", "");
    a.href = url;
    a.download = "Volisle-" + id + ".txt";
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }));
  actions.append(action("删除", async () => {
    if (!confirm("永久删除这条反馈及其所有附件？此操作无法撤销。")) return;
    await api("reports/" + id, "DELETE");
    if (selected === id) clearDetail();
    await load();
  }, "danger"));
  detail.append(actions);
  if (item.screenshot) showScreenshot(item.screenshot);
  detail.append(element("h2", "诊断报告"),
    item.attached ? element("pre", item.diagnostics) : element("p", "用户没有附带诊断报告。"));
}
async function load() {
  const seq = ++epoch;
  const query = new URLSearchParams({offset, ref:$("ref").value.trim(), status:$("status").value});
  const items = await api("reports?" + query);
  if (seq !== epoch || !token) return;
  if (!items.length && offset) {offset -= 25; return load();}
  $("list").replaceChildren();
  $("page").textContent = "第 " + (offset / 25 + 1) + " 页";
  $("prev").disabled = offset === 0;
  $("next").disabled = items.length < 25;
  if (!items.length) {
    $("list").append(element("p", "暂无匹配的反馈"));
    clearDetail(element("p", "收到反馈后，问题描述、截图和诊断报告会显示在这里。"));
    return;
  }
  for (const item of items) {
    const row = element("span", "", "row");
    row.append(badge(item), element("small", date(item)));
    const btn = action("", () => show(item.id));
    btn.dataset.id = item.id;
    btn.append(row, element("strong", item.message),
      element("small", item.id.slice(0, 12) + " · " + (item.attached ? "含诊断" : "未附带诊断")));
    $("list").append(btn);
  }
  await show(items.some(i => i.id === selected) ? selected : items[0].id);
}
$("login").onsubmit = run(async () => {
  const password = $("password").value;
  $("password").value = "";
  const auth = await api("login", "POST", {password});
  token = auth.token;
  timer = setTimeout(reset, 3600000);
  $("login").hidden = true;
  $("inbox").hidden = $("exit").hidden = false;
  await load();
});
$("exit").onclick = run(async () => {try {await api("logout","POST");} finally {reset();}});
$("reload").onclick = run(load);
$("status").onchange = $("filters").onsubmit = run(() => {offset = 0; return load();});
$("prev").onclick = run(() => {offset -= 25; return load();});
$("next").onclick = run(() => {offset += 25; return load();});
window.addEventListener("pagehide", reset);
