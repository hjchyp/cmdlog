const $ = (s, r = document) => r.querySelector(s);

async function api(path, opts = {}) {
  const r = await fetch(path, opts);
  if (r.status === 401) {
    const p = location.pathname;
    if (p !== '/login' && p !== '/register') {
      location.href = '/login';
      throw new Error('未登录');
    }
  }
  if (!r.ok) {
    let msg = String(r.status);
    try {
      const d = (await r.json()).detail;
      if (typeof d === 'string') msg = d;
      else if (Array.isArray(d)) msg = d.map(x => x.msg || JSON.stringify(x)).join('；');
    } catch (e) { /* keep status */ }
    throw new Error(msg);
  }
  return r.json();
}

function el(tag, attrs, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') node.className = v;
    else if (k.startsWith('on') && typeof v === 'function') node.addEventListener(k.slice(2), v);
    else node.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat()) {
    if (c == null || c === false) continue;
    node.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return node;
}

function fmtTime(iso) {
  const d = new Date(iso);
  return isNaN(d) ? iso : d.toLocaleString();
}

function fmtShort(iso) {
  const d = new Date(iso);
  if (isNaN(d)) return iso;
  const p = n => String(n).padStart(2, '0');
  return `${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
}

function fmtOneLine(cmd) {
  return String(cmd || '').replace(/\r?\n/g, ' ⏎ ');
}

function metaItem(k, v) {
  return el('span', { class: 'mi' }, el('span', { class: 'k' }, k + ': '), v == null || v === '' ? '—' : v);
}

function drawerHead(title, onClose) {
  return el('div', { class: 'drawer-head' },
    el('div', { class: 'drawer-title' }, title),
    el('button', { class: 'xbtn', title: '关闭 (Esc)', onclick: onClose }, '×'));
}

function isTyping(e) {
  const t = e.target;
  return !!(t && (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA' || t.tagName === 'SELECT' || t.isContentEditable));
}

let toastTimer;
function toast(msg) {
  let t = $('#toast');
  if (!t) { t = el('div', { id: 'toast' }); document.body.append(t); }
  t.textContent = msg;
  t.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => t.classList.remove('show'), 1600);
}

async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
  } catch (e) {
    const ta = el('textarea', { style: 'position:fixed;left:-9999px' });
    ta.value = text;
    document.body.append(ta);
    ta.select();
    document.execCommand('copy');
    ta.remove();
  }
  toast('已复制');
}

async function logout() {
  try { await api('/api/v1/auth/logout', { method: 'POST' }); } catch (e) { /* ignore */ }
  location.href = '/login';
}

async function loadMe() {
  const box = $('#user');
  if (!box) return;
  try {
    const { user } = await api('/api/v1/auth/me');
    box.innerHTML = '';
    box.append(
      el('a', { href: '/account', title: '账号与邀请码' }, user.username),
      el('button', { class: 'linkbtn', title: '退出登录', onclick: logout }, '退出'));
  } catch (e) { /* 401 already redirects */ }
}

async function loadStats() {
  const box = $('#stats');
  if (!box) return;
  try {
    const s = await api('/api/v1/stats');
    box.innerHTML = '';
    box.append('今日 ', el('b', {}, s.today_utc), ' · 本周 ', el('b', {}, s.week_utc), ' · 累计 ', el('b', {}, s.total));
  } catch (e) { /* stats are optional */ }
}