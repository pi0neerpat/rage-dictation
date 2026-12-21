const stage = document.querySelector('.demo-stage');
const transcript = document.querySelector('.terminal-text');
const bars = Array.from(document.querySelectorAll('.waveform i'));
const sentence = transcript.textContent;
const words = sentence.split(' ');
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');

const idle = 700;
const release = 3700;
const fade = 7500;
const duration = 8200;
const wordInterval = 200;
const speechHeights = [
  3, 7, 15, 26, 13, 6, 2, 9, 18, 10, 4, 2, 3, 11, 21,
  16, 7, 2, 7, 14, 23, 13, 4, 2, 2, 5, 14, 26, 17, 10,
  4, 7, 13, 19, 9, 4, 2, 6, 16, 24, 15, 8, 3
];

let start = 0;
let frame = 0;
let lastSample = -1;

function render(now) {
  const elapsed = (now - start) % duration;
  const speaking = elapsed - idle;
  let phase = 'idle';
  let text = '';

  if (elapsed >= fade) {
    phase = 'clearing';
    text = sentence;
  } else if (elapsed >= release) {
    phase = 'holding';
    text = sentence;
  } else if (speaking >= 0) {
    phase = 'dictating';
    text = words.slice(0, 1 + Math.floor(speaking / wordInterval)).join(' ');
    const sample = Math.floor(speaking * 14 / 1000);
    if (sample !== lastSample) {
      bars.forEach((bar, index) => {
        const height = speechHeights[sample - bars.length + 1 + index] ?? 2;
        bar.toggleAttribute('data-decay', height < parseFloat(bar.style.height || '2'));
        bar.style.height = `${height}px`;
      });
      lastSample = sample;
    }
  }

  if (stage.dataset.phase !== phase) stage.dataset.phase = phase;
  if (transcript.textContent !== text) transcript.textContent = text;
}

function tick(now) {
  render(now);
  frame = requestAnimationFrame(tick);
}

function sync() {
  cancelAnimationFrame(frame);
  if (document.hidden || reducedMotion.matches) {
    stage.dataset.phase = 'static';
    transcript.textContent = sentence;
    bars.forEach(bar => { bar.style.height = '2px'; });
    return;
  }

  start = performance.now();
  lastSample = -1;
  render(start);
  frame = requestAnimationFrame(tick);
}

document.addEventListener('visibilitychange', sync);
reducedMotion.addEventListener('change', sync);
sync();
