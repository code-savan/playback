// Playback landing page: small, dependency-free motion. Without script the page is complete and still.
const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
const fine = matchMedia('(hover: hover) and (pointer: fine)').matches;
const root = document.documentElement;

// Reveals: each element fades up once as it enters; siblings in a group are staggered.
const revealed = new IntersectionObserver((entries) => {
  for (const e of entries) {
    if (!e.isIntersecting) continue;
    e.target.classList.add('is-in');
    revealed.unobserve(e.target);
  }
}, { rootMargin: '0px 0px -8% 0px', threshold: 0.12 });
for (const el of document.querySelectorAll('.reveal')) {
  const sibs = [...el.parentElement.children].filter((c) => c.classList.contains('reveal'));
  el.style.setProperty('--d', `${Math.min(sibs.indexOf(el), 5) * 90}ms`);
  if (reduce) el.classList.add('is-in'); else revealed.observe(el);
}

// Counters: count up once when seen.
const counted = new IntersectionObserver((entries) => {
  for (const e of entries) {
    if (!e.isIntersecting) continue;
    counted.unobserve(e.target);
    const el = e.target, to = +el.dataset.count, from = +(el.dataset.from || 0), t0 = performance.now(), dur = 1600;
    const step = (t) => {
      const p = Math.min((t - t0) / dur, 1), k = 1 - Math.pow(1 - p, 4);
      el.textContent = Math.round(from + (to - from) * k);
      if (p < 1) requestAnimationFrame(step);
    };
    el.textContent = from;
    requestAnimationFrame(step);
  }
}, { threshold: 0.6 });
if (!reduce) document.querySelectorAll('[data-count]').forEach((el) => counted.observe(el));

// Volume meter bars get their index for the wave.
document.querySelectorAll('.meter i').forEach((b, i) => b.style.setProperty('--i', i));

// Hero: the window leans back at first and straightens as you scroll; the pointer tilts it a little.
const stage = document.querySelector('[data-stage]');
const tilt = document.querySelector('[data-tilt]');
if (stage && tilt && !reduce) {
  let ry = 0, rxPointer = 0, raf = 0;
  const paint = () => {
    raf = 0;
    const r = stage.getBoundingClientRect(), vh = innerHeight;
    const p = Math.min(Math.max((vh - r.top) / (vh * 0.9), 0), 1); // 0 when the stage starts below the fold, 1 once it is well up
    tilt.style.setProperty('--rx', `${(1 - p) * 20 + rxPointer}deg`);
    tilt.style.setProperty('--ry', `${ry}deg`);
    tilt.style.setProperty('--sc', (0.9 + p * 0.1).toFixed(4));
  };
  const ask = () => { if (!raf) raf = requestAnimationFrame(paint); };
  addEventListener('scroll', ask, { passive: true });
  addEventListener('resize', ask);
  if (fine) {
    stage.addEventListener('pointermove', (e) => {
      const r = tilt.getBoundingClientRect();
      ry = ((e.clientX - r.left) / r.width - 0.5) * 6;
      rxPointer = -((e.clientY - r.top) / r.height - 0.5) * 4;
      ask();
    });
    stage.addEventListener('pointerleave', () => { ry = 0; rxPointer = 0; ask(); });
  }
  paint();
}

// Living light: one soft glow trails the pointer; cards light up where the pointer is.
if (fine && !reduce) {
  let x = innerWidth / 2, y = innerHeight / 3, gx = x, gy = y, moving = 0;
  const loop = () => {
    gx += (x - gx) * 0.08; gy += (y - gy) * 0.08;
    root.style.setProperty('--px', `${gx.toFixed(1)}px`);
    root.style.setProperty('--py', `${gy.toFixed(1)}px`);
    moving = Math.abs(x - gx) + Math.abs(y - gy) > 0.5 ? requestAnimationFrame(loop) : 0;
  };
  addEventListener('pointermove', (e) => {
    x = e.clientX; y = e.clientY;
    root.classList.add('has-pointer');
    if (!moving) moving = requestAnimationFrame(loop);
  }, { passive: true });
  document.addEventListener('pointerleave', () => root.classList.remove('has-pointer'));
}
if (fine) {
  for (const card of document.querySelectorAll('.spot')) {
    card.addEventListener('pointermove', (e) => {
      const r = card.getBoundingClientRect();
      card.style.setProperty('--mx', `${e.clientX - r.left}px`);
      card.style.setProperty('--my', `${e.clientY - r.top}px`);
    });
  }
}

// Subtitle languages: the same line from the file's own tracks.
const line = document.querySelector('[data-subline]');
const langs = [...document.querySelectorAll('[data-langs] .lang')];
let swap = 0;
const show = (btn) => {
  for (const b of langs) b.setAttribute('aria-pressed', String(b === btn));
  const put = () => {
    line.replaceChildren(...btn.dataset.text.split('|').flatMap((t, i) => (i ? [document.createElement('br'), t] : [t])));
    line.lang = btn.lang;
    line.dir = btn.dir || 'ltr';
    line.classList.remove('is-swapping');
  };
  if (reduce) return put();
  line.classList.add('is-swapping');
  clearTimeout(swap);
  swap = setTimeout(put, 200);
};
langs.forEach((b) => b.addEventListener('click', () => { show(b); auto = false; }));
// Until someone picks one, the languages cycle while the frame is on screen.
let auto = !reduce, i = 0, timer = 0;
if (line && langs.length) {
  new IntersectionObserver(([e]) => {
    clearInterval(timer);
    if (e.isIntersecting && auto) timer = setInterval(() => { if (!auto) return clearInterval(timer); i = (i + 1) % langs.length; show(langs[i]); }, 2400);
  }, { threshold: 0.5 }).observe(line.parentElement);
}

// Keyboard tile: hover, focus or press a key to hear what it does; real key presses light it while it is on screen.
const say = document.querySelector('[data-keys-say]');
const keys = [...document.querySelectorAll('[data-keys] .key')];
const tell = (k) => { say.textContent = k.dataset.say; };
for (const k of keys) {
  k.addEventListener('pointerenter', () => tell(k));
  k.addEventListener('focus', () => tell(k));
  k.addEventListener('click', () => tell(k));
}
let keysOnScreen = false;
if (say) new IntersectionObserver(([e]) => { keysOnScreen = e.isIntersecting; }).observe(say.closest('.tile'));
addEventListener('keydown', (e) => {
  if (!keysOnScreen || e.metaKey || e.ctrlKey || e.altKey || e.target.closest('input, textarea, button, a')) return;
  const k = keys.find((b) => b.dataset.key === (e.key.length === 1 ? e.key.toLowerCase() : e.key));
  if (!k) return;
  tell(k);
  k.classList.add('is-down');
  setTimeout(() => k.classList.remove('is-down'), 160);
});
