#!/usr/bin/env node
// Склейка видео App Preview 1.2 из сцен tools/appstore_preview_12.sh: подписи (playwright → PNG), 30 к/с, беззвучная стерео-дорожка.
//   node tools/appstore_preview_compose12.js <iphone|ipad> <en|es> <папка сцен> <out.mp4>
const fs = require('fs'), path = require('path'), cp = require('child_process');
const { chromium } = require('playwright-core');
const [dev, lang, dir, out] = process.argv.slice(2);
const [W, H] = { iphone: [886, 1920], ipad: [1200, 1600] }[dev];
// сцена, сколько секунд взять с начала сцены
const PLAN = [['world', 3.5], ['crypto', 5], ['replay', 12], ['smart', 3], ['tax', 3], ['portfolio', 3]];
const CAP = {
  en: { world: '40 world indices on one map', crypto: 'Live crypto + Fear & Greed', replay: 'Replay the market like a video',
        smart: 'Smart money: insider trades', tax: 'Portfolio taxes for 12 countries', portfolio: 'Your portfolio as a heatmap' },
  es: { world: '40 índices del mundo en un mapa', crypto: 'Cripto en vivo + miedo y codicia', replay: 'Revive el mercado como un vídeo',
        smart: 'Smart money: operaciones de insiders', tax: 'Impuestos de tu cartera en 12 países', portfolio: 'Tu cartera como mapa de calor' },
}[lang];
const tmp = fs.mkdtempSync(path.join(path.dirname(out), '.cap-'));
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: W, height: H } });
  for (const [name] of PLAN) {
    await p.setContent(`<html><body style="margin:0;background:transparent">
      <div style="position:absolute;left:0;right:0;top:${dev === 'iphone' ? 8 : 6}px;display:flex;justify-content:center">
      <div style="font:600 ${dev === 'iphone' ? 34 : 30}px -apple-system,'SF Pro Display','Helvetica Neue',sans-serif;color:#fff;
        background:rgba(12,12,14,.94);border:2px solid #d4af37;border-radius:40px;padding:14px 30px;white-space:nowrap">${CAP[name]}</div></div></body></html>`);
    await p.screenshot({ path: path.join(tmp, name + '.png'), omitBackground: true });
  }
  await b.close();
  const args = ['-nostdin', '-loglevel', 'error', '-y'];
  let fc = '';
  PLAN.forEach(([name, d], i) => {
    args.push('-t', String(d), '-i', path.join(dir, name + '.mp4'), '-i', path.join(tmp, name + '.png'));
    fc += `[${2 * i}:v]fps=30,scale=${W}:-2,crop=${W}:${H}:0:0,setsar=1[v${i}];[v${i}][${2 * i + 1}:v]overlay=0:0[o${i}];`;
  });
  const total = PLAN.reduce((s, [, d]) => s + d, 0);
  args.push('-f', 'lavfi', '-t', String(total), '-i', 'anullsrc=channel_layout=stereo:sample_rate=44100');
  fc += PLAN.map((_, i) => `[o${i}]`).join('') + `concat=n=${PLAN.length}:v=1:a=0[v]`;
  args.push('-filter_complex', fc, '-map', '[v]', '-map', `${2 * PLAN.length}:a`, '-c:v', 'libx264', '-profile:v', 'high',
    '-pix_fmt', 'yuv420p', '-r', '30', '-b:v', '10M', '-c:a', 'aac', '-b:a', '256k', '-movflags', '+faststart', '-shortest', out);
  cp.execFileSync('ffmpeg', args, { stdio: 'inherit' });
  fs.rmSync(tmp, { recursive: true });
})();
