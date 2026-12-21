const demo = document.querySelector('#demo');
const panels = ['welcome', 'setup', 'try'].map((id) => document.getElementById(id));
const steps = [...demo.querySelectorAll('.steps button')];
const scratchpad = document.querySelector('#scratchpad');
const mode = document.querySelector('#mode');
const hud = document.querySelector('#hud');
const hold = document.querySelector('#hold');
const handsFree = document.querySelector('#hands-free');
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const bars = Array.from({ length: 24 }, () => hud.appendChild(document.createElement('i')));
const phrases = [
  'Quick update. The build is green. Ship it before the coffee gets cold.',
  'Note to self. Replace the meeting with three sentences and get back to work.',
  'I can talk faster than I can type. Especially before the first coffee.',
  'Open the terminal. Run the tests. Take the rest of the afternoon off.',
];

let currentStep = 0;
let recording = '';
let wordTimer;
let waveTimer;
let phraseIndex = 0;
let trigger = '';
let pressedAt = 0;
let lastTap = null;

function stop() {
  clearTimeout(wordTimer);
  clearInterval(waveTimer);
  recording = '';
  lastTap = null;
  mode.textContent = 'Simulated input';
  hud.classList.remove('hands-free');
  handsFree.setAttribute('aria-pressed', 'false');
  bars.forEach((bar) => { bar.style.height = '2px'; });
}

function streamPhrase() {
  const words = phrases[phraseIndex].split(' ');
  phraseIndex = (phraseIndex + 1) % phrases.length;

  function streamWord() {
    const word = words.shift();
    const separator = scratchpad.value && !/\s$/.test(scratchpad.value) ? ' ' : '';
    scratchpad.value += separator + word;
    scratchpad.scrollTop = scratchpad.scrollHeight;

    if (words.length) {
      wordTimer = setTimeout(streamWord, /[.!?]$/.test(word) ? 176 : 48 + Math.random() * 38);
    } else if (recording === 'hands-free' || recording === 'hold') {
      wordTimer = setTimeout(streamPhrase, 650);
    } else {
      stop();
    }
  }

  wordTimer = setTimeout(streamWord, 125);
}

function start(kind) {
  stop();
  recording = kind;
  const latched = kind === 'hands-free';
  mode.textContent = latched ? 'Hands-free · simulated' : 'Dictating · simulated';
  hud.classList.toggle('hands-free', latched);
  handsFree.setAttribute('aria-pressed', String(latched));

  if (!reducedMotion.matches) {
    const heights = bars.map(() => 2);
    waveTimer = setInterval(() => {
      if (reducedMotion.matches) {
        bars.forEach((bar) => { bar.style.height = '2px'; });
        return;
      }

      heights.shift();
      const beat = Math.sin(performance.now() / 190) ** 2;
      heights.push(Math.round(2 + 24 * beat * Math.random()));
      bars.forEach((bar, index) => {
        const height = heights[index];
        bar.style.transitionDuration = height > parseFloat(bar.style.height) ? '0ms' : '90ms';
        bar.style.height = height + 'px';
      });
    }, 1000 / 14);
  }

  streamPhrase();
}

function showStep(index) {
  stop();
  trigger = '';
  currentStep = index;
  panels.forEach((panel, position) => {
    panel.hidden = position !== index;
    if (position === index) steps[position].setAttribute('aria-current', 'step');
    else steps[position].removeAttribute('aria-current');
  });
  const focusTarget = index === 2 ? scratchpad : panels[index].querySelector('h2');
  focusTarget.focus();
}

function press(input) {
  if (trigger) return;
  trigger = input;
  pressedAt = performance.now();

  if (recording === 'hands-free') {
    stop();
    return;
  }

  if (lastTap?.input === input && pressedAt - lastTap.time < 320) {
    start('hands-free');
    return;
  }

  start('hold');
}

function release(input, cancelled = false) {
  if (trigger !== input) return;
  trigger = '';
  if (cancelled) {
    stop();
  } else if (recording === 'hold') {
    const now = performance.now();
    stop();
    if (now - pressedAt < 225) lastTap = { input, time: now };
  }
}

demo.querySelectorAll('[data-step]').forEach((button) => {
  button.addEventListener('click', () => showStep(Number(button.dataset.step)));
});
demo.querySelector('[data-go="try"]').addEventListener('click', () => showStep(2));
document.querySelector('#hero-play').addEventListener('click', () => {
  showStep(2);
  start('sample');
});

demo.addEventListener('keydown', (event) => {
  if (currentStep !== 2) return;
  const isTrigger = event.code === 'MetaRight' || (event.code === 'Space' && (event.target === scratchpad || event.target === hold));
  if (isTrigger) {
    event.preventDefault();
    if (!event.repeat && !event.altKey && !event.ctrlKey) press(event.code);
  }
});

window.addEventListener('keyup', (event) => release(event.code));
window.addEventListener('blur', () => {
  trigger = '';
  stop();
});

demo.addEventListener('focusout', (event) => {
  if (event.relatedTarget && !demo.contains(event.relatedTarget)) {
    trigger = '';
    stop();
  }
});

hold.addEventListener('pointerdown', (event) => {
  if (event.button !== 0 || !event.isPrimary || trigger) return;
  hold.setPointerCapture(event.pointerId);
  press('pointer');
});
hold.addEventListener('pointerup', (event) => {
  if (event.isPrimary) release('pointer');
});
hold.addEventListener('lostpointercapture', () => release('pointer', true));
hold.addEventListener('pointercancel', () => release('pointer', true));
hold.addEventListener('click', (event) => {
  // Keyboard activation through Enter or assistive technology plays a sample.
  if (event.detail === 0 && !trigger) start('sample');
});
handsFree.addEventListener('click', () => {
  if (recording === 'hands-free') stop();
  else start('hands-free');
});
document.querySelector('#clear').addEventListener('click', () => {
  stop();
  scratchpad.value = '';
  scratchpad.focus();
});
