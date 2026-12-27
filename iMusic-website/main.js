/* Paste the real addresses here. Until then the buttons answer "Coming soon". */
const LINKS = { download: 'https://github.com/Wissem-Sahli-Engineer/iMusic/releases/latest/download/iMusic-1.0.dmg', github: 'https://github.com/Wissem-Sahli-Engineer/iMusic' };
/* The choices under Settings > General > App Color. */
const COLORS = [['Pink', '#fa2e54'], ['Red', '#eb3333'], ['Orange', '#ff9500'], ['Yellow', '#f2b800'], ['Green', '#33bf59'], ['Mint', '#00c7be'], ['Teal', '#30b0c7'], ['Blue', '#007aff'], ['Indigo', '#5856d6'], ['Purple', '#af52de'], ['Graphite', '#8e8e93']];

{
const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
const calm = matchMedia('(prefers-reduced-motion:reduce)').matches;
const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x)), mix = (a, b, t) => a + (b - a) * t;
const ease = t => t * t * (3 - 2 * t);

/* ---------- download and GitHub buttons ---------- */
$$('[data-to]').forEach(b => {
  const url = LINKS[b.dataset.to], name = b.textContent;
  if (url) { b.href = url; return; }
  b.setAttribute('role', 'button'); b.tabIndex = 0;
  b.onclick = () => { b.textContent = 'Coming soon'; clearTimeout(b.t); b.t = setTimeout(() => b.textContent = name, 1600); };
  b.onkeydown = e => { if (e.key == 'Enter' || e.key == ' ') { e.preventDefault(); b.onclick(); } };
});

/* ---------- lyrics ---------- */
const WORDS = ['Press a song.', 'Words appear.', 'Tap a line,', 'jump to it.'];
$('#lines').innerHTML = WORDS.map(w => `<button type="button">${w}</button>`).join('');
const lines = $$('#lines button');
lines.forEach((b, i) => b.onclick = () => { const s = $('#lyrics'); scrollTo({ top: s.offsetTop + (s.offsetHeight - innerHeight) * (i + .5) / lines.length, behavior: calm ? 'auto' : 'smooth' }); });

/* ---------- dark, light, color ---------- */
const [dark, light, color] = $$('.lay'), dots = $('#dots');
dots.innerHTML = COLORS.map(([n, c]) => `<button type="button" style="--c:${c}" aria-label="${n}"></button>`).join('');
let picked = -1, wipe = 0;
function pick(i) { if (picked === i) return; picked = i; color.style.setProperty('--app', COLORS[i][1]); $$('button', dots).forEach((b, k) => b.setAttribute('aria-pressed', k == i)); }
$$('button', dots).forEach((b, i) => b.onclick = () => { pick(i); dots.held = scrollY; });
function look(p) {
  wipe = ease(clamp((p - .16) / .24)); const up = ease(clamp((p - .5) / .16));
  light.style.clipPath = `inset(0 0 0 ${(1 - wipe) * 100}%)`;
  color.style.clipPath = `inset(${(1 - up) * 100}% 0 0 0)`;
  if (dots.held === undefined || Math.abs(dots.held - scrollY) > 60) { dots.held = undefined; pick(Math.min(COLORS.length - 1, Math.floor(clamp((p - .6) / .38) * COLORS.length))); }
}

/* ---------- playlists: scattered bars fall into order ---------- */
const BARS = [['Road Trip', -34, -46, -13], ['Sunday', 42, -20, 9], ['Gym', -22, 34, 16], ['Late', 38, 30, -11], ['New one', -8, 64, 7]];
$('#bars').innerHTML = BARS.map(b => `<li>${b[0]}</li>`).join('');
const bars = $$('#bars li');
function lists(p) { bars.forEach((b, i) => { const k = calm ? 0 : 1 - ease(clamp((p - .08 - i * .09) / .34)), [, x, y, r] = BARS[i]; b.style.transform = k ? `translate(${x * k * vw / 100}px,${y * k * vh / 100}px) rotate(${r * k}deg)` : ''; }); }

/* ---------- search ---------- */
const QUERY = 'that one song', typed = $('#typed'), [no, yes] = $$('.r span');
function find(p) {
  typed.textContent = QUERY.slice(0, Math.round(clamp(p / .36) * QUERY.length));
  const a = clamp((p - .42) / .08), b = ease(clamp((p - .62) / .12));
  no.style.opacity = a * (1 - b); no.style.transform = `translateY(${(1 - a) * 40 - b * 60}%)`;
  yes.style.opacity = b; yes.style.transform = `translateY(${(1 - b) * 60}%)`;
}

/* ---------- hero: the letters lean toward the pointer ---------- */
const big = $('#big');
$('.paper').addEventListener('pointermove', e => { if (e.pointerType == 'mouse') letters(e.clientX); });
$('.paper').addEventListener('pointerleave', () => letters(null));
const word = $$('#word span'), W = word.map(() => 100), goal = word.map(() => 100);
let base = 100, prevW = '';
function letters(mx) {
  if (calm) return;
  const raw = word.map(l => { if (mx === null) return 1; const r = l.getBoundingClientRect(), d = (mx - r.left - r.width / 2) / innerWidth * 5; return .55 + 1.3 * Math.exp(-d * d); });
  raw.forEach((v, i) => goal[i] = mx === null ? base : clamp(v * base, 50, 150));
}
const wordBox = $('#word');
function fit() {
  wordBox.style.fontSize = '100px'; word.forEach(l => l.style.fontVariationSettings = "'wdth' 100");
  const w = word.reduce((a, l) => a + l.getBoundingClientRect().width, 0), g = parseFloat(getComputedStyle($('.say')).left) || 20;
  const room = document.documentElement.clientWidth - g * 2, size = Math.min(100 * room / w, innerHeight * .36);
  base = clamp(room / (w * size / 100) * 100, 100, 138);          // short windows get wider letters instead of a gap
  wordBox.style.fontSize = size + 'px'; goal.fill(base); W.fill(base); prevW = '';
}

/* ---------- one loop drives everything that scrolls ---------- */
const win = $('#win'), hero = $('.hero'), ink = $('.ink'), appS = $('#app'), lyr = $('#lyrics'), end = $('.end'), sheet = $('.sheet'), sheetN = $('.sheet svg'), endText = $$('.desk h2,.two'), nav = $('#nav');
const secs = $$('main>section');
let box = {}, vw, vh;
function measure() {
  vw = document.documentElement.clientWidth; vh = innerHeight; fit();
  for (const [k, el] of Object.entries({ hero, appS, lyr, end, look: $('#look'), lists: $('#lists'), find: $('#find') })) box[k] = [el.offsetTop, el.offsetHeight];
  box.secs = secs.map(s => [s.offsetTop, s.offsetTop + s.offsetHeight, s]);
  const g = big; box.big = [g.getBoundingClientRect().left, g.offsetTop || parseFloat(getComputedStyle(g).top), parseFloat(getComputedStyle(g).height)];
  const m = $('.desk .me'); box.me = [m.offsetLeft, m.offsetTop, m.offsetWidth];
}
const seen = (k, y) => y + vh > box[k][0] && y < box[k][0] + box[k][1];
const prog = (k, y) => clamp((y - box[k][0]) / (box[k][1] - vh));
let y = scrollY, intro = !calm && scrollY < 20 ? performance.now() : 0;
if (intro) $('.paper').style.clipPath = 'inset(50%)';
function frame(now) {
  y += (scrollY - y) * (calm ? 1 : .22); if (Math.abs(scrollY - y) < .4) y = scrollY;
  if (seen('hero', y)) {
    const p = prog('hero', y), H = box.big[2], hw = H * 400 / 420, z = 1 + 1.9 * p * p;
    const cx = vw / 2 - hw / 2 + hw * 78 / 400, cy = box.big[1] + H * 354 / 420;
    let pop = 1;
    if (intro) {
      const t = (now - intro) / 1000, a = clamp(t / .55), b = clamp((t - .75) / .95), k = 1 - (1 - b) ** 4, bounce = 1 + 2.2 * (a - 1) ** 3 + 1.2 * (a - 1) ** 2;
      const s = Math.min(vw, vh) * .32 * bounce * (1 - k), hx = vw / 2 * (1 - k) - s / 2 * 1, hy = vh / 2 * (1 - k) - s / 2;
      $('.paper').style.clipPath = b >= 1 ? '' : `inset(${Math.max(0, hy)}px ${Math.max(0, hx)}px round ${mix(s * .24, 0, k)}px)`;
      const small = Math.min(vw, vh) * .32 * .5 / H; pop = mix(small * bounce, 1, k);
      const ty = mix(vh / 2 - (box.big[1] + H / 2), 0, k); big.style.transform = `translate(-50%,${ty}px) scale(${pop})`;
      if (b >= 1) intro = 0;
    } else { big.style.transformOrigin = '19.5% 84.3%'; big.style.transform = `translateX(-50%) scale(${z})`; }
    const q = clamp((p - .06) / .74), far = Math.hypot(Math.max(cx, vw - cx), Math.max(cy, vh - cy)) * 1.3;
    const rx = q <= 0 ? 0 : mix(H * .085, far, q ** 2.6);
    ink.style.clipPath = `ellipse(${rx}px ${mix(rx * .8, rx, q)}px at ${cx}px ${cy}px)`;
    if (p < .8) {
      const sum = goal.reduce((a, b) => a + b), n = word.length * base / sum;
      word.forEach((l, i) => { W[i] += (clamp(goal[i] * n, 50, 150) - W[i]) * .14; });
      const key = W.map(v => v.toFixed(1)).join(); if (key !== prevW) { prevW = key; word.forEach((l, i) => l.style.fontVariationSettings = `'wdth' ${W[i].toFixed(1)}`); }
    }
  }
  if (seen('appS', y) && !calm) { const p = clamp((y + vh - box.appS[0]) / (vh * .85)), k = 1 - ease(p); win.style.transform = k > .001 ? `rotateX(${k * 32}deg) translateY(${k * 60}px) scale(${1 - k * .14})` : ''; }
  if (seen('lyr', y)) { const i = Math.min(lines.length - 1, Math.floor(prog('lyr', y) * lines.length)); if (lines.now !== i) { lines.now = i; lines.forEach((l, j) => { l.classList.toggle('on', j == i); j == i ? l.setAttribute('aria-current', 'true') : l.removeAttribute('aria-current'); }); } }
  if (seen('look', y)) look(prog('look', y));
  if (seen('lists', y)) lists(prog('lists', y));
  if (seen('find', y)) find(prog('find', y));
  if (seen('end', y)) {
    const k = ease(clamp(prog('end', y) / .72)), [mx, my, ms] = box.me, done = k >= 1;
    sheet.style.clipPath = `inset(${my * k}px ${(vw - mx - ms) * k}px ${(vh - my - ms) * k}px ${mx * k}px round ${ms * .24 * k}px)`; sheet.style.visibility = done ? 'hidden' : '';
    endText.forEach(t => t.style.opacity = clamp((k - .75) * 4));
    const s0 = Math.min(vw * .8 / 400, vh * .72 / 420), s1 = ms * .54 / 420, s = mix(s0, s1, k);
    sheetN.style.transform = `translate(${mix(vw / 2, mx + ms / 2, k) - 200 * s}px,${mix(vh / 2, my + ms / 2, k) - 210 * s}px) scale(${s})`;
  }
  /* nav colour */
  const at = box.secs.find(b => y + 36 < b[1]) || box.secs.at(-1);
  const pale = at[2].dataset.nav == 'light' || at[2].id == 'look' && wipe < .5 || at[2] === hero && prog('hero', y) > .72 || at[2] === end && ease(clamp(prog('end', y) / .72)) * box.me[1] > 40;
  nav.classList.toggle('light', pale);
  nav.classList.toggle('away', at[2].id == 'look' && wipe > .02 && wipe < .98);
  nav.classList.toggle('top', at[2] === hero && prog('hero', y) < .3 || at[2] === end && prog('end', y) > .5);
  requestAnimationFrame(frame);
}
measure();
const ro = new ResizeObserver(measure); ro.observe(document.body); addEventListener('resize', measure);
document.fonts?.ready.then(measure);
requestAnimationFrame(frame);
}
