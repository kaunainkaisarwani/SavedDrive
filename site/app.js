{
const $ = s => document.querySelector(s);
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
const sleep = ms => new Promise(r => setTimeout(r, ms));

/* ---------- file look ---------- */
const kinds = [
  [/^pdf$/, '#e5483b'], [/^(heic|jpe?g|png|gif|webp|tiff?)$/, '#0f9f86'], [/^(mov|mp4|m4v|avi|mkv)$/, '#7a5af5'],
  [/^(zip|rar|7z|gz|tar|dmg)$/, '#6b7280'], [/^(docx?|pages|rtf|txt|md)$/, '#2b6be0'],
  [/^(xlsx?|csv|numbers)$/, '#1f9d55'], [/^(pptx?|key)$/, '#f08a24'], [/^(mp3|m4a|wav|flac)$/, '#d6409f'],
];
const extOf = name => { const m = /\.([a-z0-9]{1,5})$/i.exec(name); return m ? m[1].toLowerCase() : ''; };
const colorOf = name => (kinds.find(([re]) => re.test(extOf(name))) || [0, '#5b6b80'])[1];
const labelOf = name => (extOf(name) || 'file').slice(0, 4).toUpperCase();
const sizeText = n => n < 1024 * 1024 ? `${Math.max(1, Math.round(n / 1024))} KB` : n < 1024 ** 3 ? `${(n / 1024 / 1024).toFixed(1)} MB` : `${(n / 1024 ** 3).toFixed(2)} GB`;
const folderSVG = '<svg class="folder" viewBox="0 0 56 46" aria-hidden="true"><path d="M3 6a4 4 0 0 1 4-4h13l5 5h24a4 4 0 0 1 4 4v29a4 4 0 0 1-4 4H7a4 4 0 0 1-4-4z" fill="#4f9fef"/><path d="M3 14a4 4 0 0 1 4-4h42a4 4 0 0 1 4 4v26a4 4 0 0 1-4 4H7a4 4 0 0 1-4-4z" fill="#78bdfa"/><path d="M3 14a4 4 0 0 1 4-4h42a4 4 0 0 1 4 4v2H3z" fill="#a3d4fd"/></svg>';
const cloudSVG = '<svg viewBox="0 0 20 20" aria-hidden="true"><path d="M6 16h8.5a3.5 3.5 0 0 0 .4-7A5 5 0 0 0 5.3 8.6 3.7 3.7 0 0 0 6 16z" fill="none" stroke="#0a5ce0" stroke-width="1.8" stroke-linejoin="round"/></svg>';
const ringSVG = '<svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="7" fill="none" stroke="#cfd8e6" stroke-width="2.6"/><circle class="pr" cx="10" cy="10" r="7" fill="none" stroke="#0a5ce0" stroke-width="2.6" stroke-linecap="round" stroke-dasharray="44" stroke-dashoffset="44" transform="rotate(-90 10 10)"/></svg>';

function fileIcon(name) {
  const f = el('div', 'file');
  f.style.setProperty('--c', colorOf(name));
  f.append(el('b', null, labelOf(name)));
  return f;
}

/* ---------- the demo ---------- */
const grid = $('#fgrid'), chat = $('#pchat'), finder = $('#finder'), said = $('#said');
const stage = $('#stage'), sayBox = $('#say'), sayN = $('#sayn'), sayT = $('#sayt'), fcount = $('#fcount');
let nextId = 48250;
const items = new Map();      // id -> {name,size,folder,parent,cell,msg}
const caption = it => `${it.folder ? '📁 ' : ''}${it.name}\n#sdrive p${it.parent}`;

// The words under the demo: what just happened, one step at a time.
let sayToken = 0;
function say(text, n = '') {
  const t = ++sayToken;
  if (reduce) { sayN.textContent = n; sayT.textContent = text; return; }
  sayBox.classList.add('out');
  setTimeout(() => {
    if (t !== sayToken) return;
    sayN.textContent = n; sayT.textContent = text;
    sayBox.classList.remove('out');
  }, 180);
}
let auto = true;
const step = (n, text) => { if (auto) say(text, n); };

function count() {
  const n = grid.children.length;
  fcount.textContent = n === 1 ? '1 item' : `${n} items`;
}

function renderCaption(node, it) {
  node.textContent = '';
  const [first, tag] = caption(it).split('\n');
  node.append(document.createTextNode(first + '\n'), el('span', 'tag', tag));
}

function addCell(it, state) {
  const c = el('div', 'item');
  const ico = el('div', 'ico');
  if (it.folder) ico.innerHTML = folderSVG; else ico.append(fileIcon(it.name));
  const st = el('span', 'st');
  if (state === 'cloud') st.innerHTML = cloudSVG;
  else if (state === 'up') st.innerHTML = ringSVG;
  else st.hidden = true;
  ico.append(st);
  c.append(ico, el('span', 'lbl', it.name));
  grid.append(c);
  it.cell = c;
  while (grid.children.length > 9) grid.firstElementChild.remove();
  count();
  return c;
}

function addMsg(it) {
  const m = el('div', 'msg');
  if (!it.folder) {
    const d = el('div', 'doc');
    const ic = el('span', 'dico', labelOf(it.name));
    ic.style.setProperty('--c', colorOf(it.name));
    const t = el('span');
    t.append(el('div', 'dn', it.name), el('div', 'ds', sizeText(it.size)));
    d.append(ic, t);
    m.append(d);
  }
  const cap = el('div', 'cap');
  renderCaption(cap, it);
  m.append(cap, el('span', 'meta', '9:41'));
  chat.append(m);
  it.msg = m;
  while (chat.querySelectorAll('.msg').length > 7) chat.querySelector('.msg').remove();
}

function add(name, size, { folder = false, parent = 0, state = 'done' } = {}) {
  const it = { id: nextId++, name, size, folder, parent };
  items.set(it.id, it);
  if (parent === 0) addCell(it, state);
  return it;
}

let sending = 0;
async function upload(it, secs) {
  sending++; stage.classList.add('sending');
  const ring = it.cell.querySelector('.pr');
  if (ring) {
    ring.style.transition = `stroke-dashoffset ${secs}s linear`;
    requestAnimationFrame(() => requestAnimationFrame(() => { ring.style.strokeDashoffset = '0'; }));
  }
  await sleep(secs * 1000 + 150);
  if (--sending === 0) stage.classList.remove('sending');
  const st = it.cell && it.cell.querySelector('.st');
  if (st) st.hidden = true;
  addMsg(it);
}

// A file glides in from the left onto the Finder window.
async function drop(name, size) {
  const it = add(name, size, { state: 'up' });
  if (reduce) return it;
  const cell = it.cell;
  cell.style.visibility = 'hidden';
  const box = finder.parentElement.getBoundingClientRect();
  const target = cell.getBoundingClientRect();
  const g = el('div', 'ghost');
  g.append(fileIcon(name), el('span', 'lbl', name));
  g.style.left = (target.left - box.left) + 'px';
  g.style.top = (target.top - box.top) + 'px';
  g.style.transform = `translate(${-target.left + box.left - 140}px, ${-60}px) rotate(-8deg)`;
  g.style.opacity = '0';
  finder.parentElement.append(g);
  await sleep(40);
  g.style.opacity = '1';
  g.style.transform = 'none';
  await sleep(1150);
  g.remove();
  cell.style.visibility = '';
  return it;
}
const upTime = size => reduce ? 0 : Math.min(2.6, Math.max(1.4, size / 1.2e6));

async function rename(it, name) {
  it.cell.classList.add('renaming');
  await sleep(reduce ? 0 : 900);
  it.name = name;
  it.cell.querySelector('.lbl').textContent = name;
  await sleep(reduce ? 0 : 500);
  it.cell.classList.remove('renaming');
  edited(it);
}

function edited(it) {
  if (!it.msg) return;
  const cap = it.msg.querySelector('.cap');
  renderCaption(cap, it);
  const dn = it.msg.querySelector('.dn');
  if (dn) dn.textContent = it.name;
  it.msg.querySelector('.meta').textContent = 'edited 9:41';
  it.msg.classList.add('flash');
  setTimeout(() => it.msg.classList.remove('flash'), 1100);
}

async function moveInto(it, folder) {
  folder.cell.classList.add('target');
  await sleep(reduce ? 0 : 450);
  const from = it.cell.getBoundingClientRect(), to = folder.cell.getBoundingClientRect();
  it.cell.classList.add('moving');
  it.cell.style.transform = `translate(${to.left - from.left}px, ${to.top - from.top}px) scale(.35)`;
  await sleep(reduce ? 0 : 750);
  it.cell.remove();
  it.cell = null;
  it.parent = folder.id;
  count();
  folder.cell.classList.remove('target');
  edited(it);
}

function reset() {
  items.clear(); grid.textContent = ''; chat.querySelectorAll('.msg').forEach(m => m.remove());
  nextId = 48211;
  const taxes = add('Taxes', 0, { folder: true }); addMsg(taxes);
  nextId = 48230;
  const lease = add('Lease 2026.pdf', 1_420_000, { state: 'cloud' }); addMsg(lease);
  nextId = 48244;
  return { taxes, lease };
}

async function loop() {
  while (auto) {
    const { taxes, lease } = reset();
    step(1, 'This is the SavedDrive folder in Finder. Its files are kept in your Telegram Saved Messages.');
    await sleep(3000);
    if (!auto) return;
    step(2, 'Drop a file into the folder…');
    const pass = await drop('Passport scan.pdf', 2_100_000);
    if (!auto) return;
    step(2, '…and SavedDrive uploads it to your Telegram Saved Messages.');
    await upload(pass, 2.2);
    if (!auto) return;
    step(3, "It's on your phone now, and on any Mac with SavedDrive.");
    await sleep(2800);
    if (!auto) return;
    step(4, 'Add as many files as you like: photos, videos, anything up to 2 GB.');
    const photo = await drop('IMG_2048.HEIC', 1_780_000);
    await upload(photo, 1.8);
    await sleep(1600);
    if (!auto) return;
    step(5, 'Rename a file on your Mac, and the message in Telegram changes too.');
    await sleep(900);
    await rename(photo, 'Beach day.heic');
    await sleep(2000);
    if (!auto) return;
    step(6, 'Make folders and move files around. Telegram keeps up.');
    await sleep(700);
    await moveInto(lease, taxes);
    await sleep(2400);
    if (!auto) return;
    step(7, "No storage plan to buy, and no limit on how many files you keep.");
    await sleep(3600);
  }
}

if (reduce) {
  const { taxes, lease } = reset();
  (async () => {
    const pass = await drop('Passport scan.pdf', 2_100_000); await upload(pass, 0);
    const photo = await drop('Beach day.heic', 1_780_000); await upload(photo, 0);
    await moveInto(lease, taxes);
  })();
  say("Drop a file in the SavedDrive folder on your Mac, and it's in Telegram on your phone.");
} else {
  loop();
}

// Your own files: only the name and size are read, nothing is uploaded anywhere.
async function takeFiles(list) {
  const files = [...list].slice(0, 4);
  if (!files.length) return;
  auto = false;
  await sleep(50);
  for (const f of files) {
    const name = f.name || 'Untitled';
    say(`Uploading “${name}” to your Saved Messages…`);
    const it = await drop(name, f.size || 1);
    await upload(it, upTime(f.size || 1));
    say(`“${name}” is in Saved Messages on your phone now.`);
    said.textContent = `${name} uploaded to Saved Messages`;
  }
}
finder.addEventListener('dragover', e => { e.preventDefault(); finder.classList.add('over'); });
finder.addEventListener('dragleave', e => { if (!finder.contains(e.relatedTarget)) finder.classList.remove('over'); });
finder.addEventListener('drop', e => { e.preventDefault(); finder.classList.remove('over'); takeFiles(e.dataTransfer.files); });
$('#pickfile').addEventListener('change', e => { takeFiles(e.target.files); e.target.value = ''; });

/* ---------- a QR-like pattern for the login step ---------- */
{
  const qr = $('#qr'), n = 21;
  let seed = 7;
  const rnd = () => (seed = (seed * 9301 + 49297) % 233280) / 233280;
  const finderAt = (r, c) => [[0, 0], [0, 14], [14, 0]].some(([y, x]) => {
    const dy = r - y, dx = c - x;
    if (dy < 0 || dx < 0 || dy > 6 || dx > 6) return null;
    return dy === 0 || dx === 0 || dy === 6 || dx === 6 || (dy > 1 && dy < 5 && dx > 1 && dx < 5);
  });
  const inFinder = (r, c) => [[0, 0], [0, 14], [14, 0]].some(([y, x]) => r >= y && r <= y + 7 && c >= x && c <= x + 7);
  let html = '';
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) {
    const on = inFinder(r, c) ? finderAt(r, c) : rnd() > 0.52;
    html += on ? '<i></i>' : '<span></span>';
  }
  qr.innerHTML = html;
}

/* ---------- where files go ---------- */
const rows = [
  { path: ['Taxes'], dir: true, kind: 'Text message 48211', cap: '📁 Taxes\n#sdrive p0' },
  { path: ['Taxes', 'Lease 2026.pdf'], kind: 'File message 48230', cap: 'Lease 2026.pdf\n#sdrive p48211' },
  { path: ['Beach day.heic'], kind: 'File message 48244', cap: 'Beach day.heic\n#sdrive p0' },
];
$('#maprows').innerHTML = rows.map(r => {
  const name = r.path[r.path.length - 1];
  const icon = r.dir ? '<span class="mini dir"></span>' : `<span class="mini" style="--c:${colorOf(name)}">${labelOf(name)}</span>`;
  const path = r.path.length > 1 ? `<span class="ind">${r.path[0]} ›</span> ` : '';
  const [first, tag] = r.cap.split('\n');
  return `<div class="mrow"><div class="path">${icon}${path}${name}</div><div class="mcap"><small>${r.kind}</small>${first}\n<span class="tag">${tag}</span></div></div>`;
}).join('') + '<div class="mrow"><div class="path"></div><div class="mcap" style="background:none;padding:0;color:var(--muted)"><span class="tag">p48211</span> means “inside the folder whose message is 48211”. <span class="tag">p0</span> is the top of the folder.</div></div>';

/* ---------- features ---------- */
const icons = {
  cloud: '<path d="M8 23h13.5a5.5 5.5 0 0 0 .6-11A7.5 7.5 0 0 0 7.6 11.5 5.8 5.8 0 0 0 8 23z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="M15 13v7m-3-3 3 3 3-3" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  apps: '<rect x="3" y="5" width="24" height="19" rx="3" fill="none" stroke="currentColor" stroke-width="2"/><path d="M3 10h24" stroke="currentColor" stroke-width="2"/><circle cx="6.5" cy="7.5" r="1" fill="currentColor"/><circle cx="9.5" cy="7.5" r="1" fill="currentColor"/>',
  bar: '<rect x="3" y="4" width="24" height="5" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M7 14h16M7 19h11M7 24h7" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
  shield: '<path d="M15 3 5 7v7c0 6 4.3 10.6 10 13 5.7-2.4 10-7 10-13V7z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="m10.5 15 3 3 6-6.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  code: '<path d="m10 9-6 6 6 6m10-12 6 6-6 6M17 6l-4 18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  inf: '<path d="M8.5 19.5c-2.5 0-4.5-2-4.5-4.5s2-4.5 4.5-4.5c4.5 0 8.5 9 13 9 2.5 0 4.5-2 4.5-4.5s-2-4.5-4.5-4.5c-4.5 0-8.5 9-13 9z" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linejoin="round"/>',
  big: '<rect x="4" y="4" width="22" height="22" rx="4" fill="none" stroke="currentColor" stroke-width="2"/><path d="M10 20 20 10m-7 0h7v7" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
};
const feats = [
  ['inf', 'Unlimited storage', "Keep as many files as you like. Telegram doesn't cap Saved Messages, and each file can be up to 2 GB, or 4 GB with Premium."],
  ['cloud', "Doesn't fill your Mac either", "Files download only when you open them, and ones you haven't opened for a month go back to the cloud by themselves."],
  ['apps', 'Works in every app', "It's a real Finder folder: open and save from any app, preview with Quick Look, drag and drop."],
  ['bar', 'Stays out of the way', 'Lives in the menu bar, opens at login, and stays logged in through restarts and updates.'],
  ['shield', 'No servers, no tracking', 'SavedDrive talks to Telegram straight from your Mac, plus a daily update check with GitHub. No SavedDrive account, no analytics.'],
  ['code', 'Free and open source', 'MIT licensed. Read every line on GitHub, or build it yourself without Xcode.'],
];
$('#feats').innerHTML = feats.map(([i, t, d]) =>
  `<div class="feat"><svg viewBox="0 0 30 30" aria-hidden="true">${icons[i]}</svg><h3>${t}</h3><p>${d}</p></div>`).join('');

/* ---------- questions ---------- */
const qs = [
  ['Is the storage really unlimited?', "Telegram doesn't cap how many files you keep. Its FAQ says you can share an unlimited number of photos, videos and files of up to 2 GB each (4 GB with Telegram Premium) and keep your media in the cloud. Each single file has that size limit, and Telegram sets these rules."],
  ['Is it really free?', "Yes. SavedDrive is free and open source, Telegram doesn't charge for Saved Messages, and there's no storage plan to buy."],
  ['Is this allowed by Telegram?', "SavedDrive uses Telegram's official API and follows its API Terms of Service. It isn't made by Telegram or affiliated with it."],
  ['Can anyone else see my files?', "There's no SavedDrive server: the app talks straight to Telegram from your Mac, and its code is public. Your files are as private as your Saved Messages: encrypted between your Mac and Telegram, but not end-to-end."],
  ['What happens if I log out or uninstall?', 'Your files stay in Saved Messages. Logging out removes the copies on your Mac. To uninstall, choose Remove Folder and Quit from the menu bar icon, then delete the app.'],
  ['Why does macOS ask me to turn on the folder?', 'macOS asks you to approve every new cloud folder once, Dropbox and Google Drive included. Apps are not allowed to do it for you.'],
  ['Why Terminal, or “Open Anyway”?', "SavedDrive isn't signed with a paid Apple developer account, so macOS warns about it once when it's downloaded in a browser. The Terminal installer avoids that warning, because macOS only adds it to browser downloads."],
  ['Can I add files from my phone?', "Yes. In Telegram, send a photo, video or file to your Saved Messages and end the caption with #sdrive. It appears in the SavedDrive folder on your Mac within a few minutes. Write a name before the tag, like “Holiday #sdrive”, to choose what it's called."],
  ['Does it work on Windows, Linux, iPhone or Intel Macs?', 'Not right now. It needs an Apple silicon Mac (M1 or newer) with macOS 13 Ventura or newer.'],
];
$('#qs').innerHTML = qs.map(([q, a]) => `<details><summary>${q}</summary><p>${a}</p></details>`).join('');
}
