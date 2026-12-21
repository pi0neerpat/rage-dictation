const demo = document.querySelector('#demo');
const steps = [...demo.querySelectorAll('[data-step]')];
const panels = [...demo.querySelectorAll('[data-panel]')];
const scratchpad = document.querySelector('#scratchpad');
const talk = document.querySelector('#push-to-talk');
const handsFree = document.querySelector('#hands-free');
const status = document.querySelector('#demo-status');
const waveform = document.querySelector('#waveform');
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');

const phrases = [
  'The build is green. Ship the patch and drop a note in the release channel.',
  'Remind me to add a regression test before I merge the fix.',
  'All right team, the new docs are up and ready for a second pair of eyes.'
];

const bars = Array.from({ length: 24 }, () => document.createElement('span'));
waveform.append(...bars);
let heights = Array(24).fill(2);
let mode = '';
let wordTimer;
let waveTimer;
let phraseIndex = 0;
let press;
let lastTap;
let spaceTimer;

function insertText(text) {
  scratchpad.setRangeText(text, scratchpad.selectionStart, scratchpad.selectionEnd, 'end');
  scratchpad.scrollTop = scratchpad.scrollHeight;
}

function stop(message = 'Ready') {
  clearTimeout(wordTimer);
  clearInterval(waveTimer);
  mode = '';
  handsFree.setAttribute('aria-pressed', 'false');
  talk.dataset.active = 'false';
  waveform.hidden = true;
  status.textContent = message;
}

function drawWave() {
  const next = reducedMotion.matches ? bars.map((_, i) => 5 + (i % 5) * 2) : [...heights.slice(1), 2 + Math.round(Math.random() * 24)];
  bars.forEach((bar, i) => {
    bar.toggleAttribute('data-decreasing', next[i] < heights[i]);
    bar.style.height = `${next[i]}px`;
  });
  heights = next;
}

function streamPhrase() {
  const words = phrases[phraseIndex++ % phrases.length].split(' ');
  let index = 0;

  function streamWord() {
    const beforeCursor = scratchpad.value.slice(0, scratchpad.selectionStart);
    const space = beforeCursor && !/\s$/.test(beforeCursor) ? ' ' : '';
    insertText(space + words[index++]);
    if (index < words.length) {
      wordTimer = setTimeout(streamWord, 39 + (index % 4) * 9);
    } else if (mode === 'hands-free' || press) {
      wordTimer = setTimeout(streamPhrase, 360);
    } else {
      wordTimer = setTimeout(() => {
        if (mode === 'hands-free' || press) streamPhrase();
        else stop('Sample complete');
      }, 220);
    }
  }

  streamWord();
}

function start(nextMode) {
  if (mode === nextMode) return;
  const alreadyRecording = Boolean(mode);
  mode = nextMode;
  handsFree.setAttribute('aria-pressed', String(mode === 'hands-free'));
  talk.dataset.active = String(mode === 'push');
  waveform.dataset.mode = mode;
  waveform.hidden = false;
  status.textContent = mode === 'hands-free' ? 'Hands-free dictation' : 'Dictating sample';
  if (alreadyRecording) return;
  heights = Array(24).fill(2);
  drawWave();
  if (!reducedMotion.matches) waveTimer = setInterval(drawWave, 1000 / 14);
  streamPhrase();
}

function toggleHandsFree() {
  if (mode === 'hands-free') stop();
  else start('hands-free');
}

function resetGesture() {
  clearTimeout(press?.timer);
  clearTimeout(spaceTimer);
  press = undefined;
  lastTap = undefined;
}

function showStep(step) {
  resetGesture();
  stop();
  steps.forEach(button => {
    if (button.dataset.step === step) button.setAttribute('aria-current', 'step');
    else button.removeAttribute('aria-current');
  });
  panels.forEach(panel => { panel.hidden = panel.dataset.panel !== step; });
  const current = panels.find(panel => panel.dataset.panel === step);
  const target = step === '3' ? scratchpad : current.querySelector('h2');
  target.focus({ preventScroll: true });
}

demo.querySelectorAll('[data-step], [data-go]').forEach(button => {
  button.addEventListener('click', () => showStep(button.dataset.step || button.dataset.go));
});
document.querySelector('#try-demo').addEventListener('click', event => {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  if (location.hash !== '#demo') history.pushState(null, '', '#demo');
  demo.scrollIntoView({ block: 'nearest' });
  showStep('3');
});
document.querySelector('#clear').addEventListener('click', () => {
  resetGesture();
  stop('Scratchpad cleared');
  scratchpad.value = '';
  scratchpad.focus({ preventScroll: true });
});
handsFree.addEventListener('click', toggleHandsFree);

function beginPress(key) {
  if (press) return;
  const now = performance.now();
  press = { key, at: now };
  if (mode === 'hands-free') {
    stop();
    lastTap = undefined;
  } else if (lastTap?.key === key && now - lastTap.at < 330) {
    clearTimeout(spaceTimer);
    lastTap = undefined;
    start('hands-free');
  } else if (key === 'MetaRight') {
    press.timer = setTimeout(() => start('push'), 100);
  } else if (key !== 'editor-space') {
    start('push');
  } else {
    press.timer = setTimeout(() => start('push'), 210);
  }
}

function endPress(key, cancelled = false) {
  if (press?.key !== key) return;
  const held = performance.now() - press.at >= 210;
  clearTimeout(press.timer);
  press = undefined;
  if (cancelled || (held && mode === 'push')) {
    if (mode === 'push') stop();
    lastTap = undefined;
  } else if (!held && mode !== 'hands-free') {
    lastTap = { key, at: performance.now() };
    if (key === 'editor-space') {
      clearTimeout(spaceTimer);
      spaceTimer = setTimeout(() => insertText(' '), 330);
    } else if (key === 'MetaRight' && !mode) {
      start('push');
    }
  }
}

talk.addEventListener('pointerdown', event => {
  if (event.button !== 0 || !event.isPrimary) return;
  talk.setPointerCapture(event.pointerId);
  beginPress('pointer');
});
talk.addEventListener('pointerup', () => endPress('pointer'));
talk.addEventListener('pointercancel', () => endPress('pointer', true));
talk.addEventListener('click', event => {
  if (event.detail === 0) {
    if (mode === 'hands-free') stop();
    else start('push');
  }
});

document.addEventListener('keydown', event => {
  if (panels[2].hidden || event.altKey || event.ctrlKey || event.isComposing) return;
  const bounds = demo.getBoundingClientRect();
  const demoInView = bounds.top < innerHeight && bounds.bottom > 0;
  const acceptsSpace = event.target === scratchpad || event.target === talk || (event.target === document.body && demoInView);
  if (event.code === 'MetaRight') {
    if (!event.repeat) beginPress(event.code);
  } else if (event.code === 'Space' && acceptsSpace && !event.metaKey && !event.shiftKey) {
    event.preventDefault();
    if (!event.repeat) beginPress(event.target === scratchpad ? 'editor-space' : event.code);
  } else {
    if (press?.key === 'MetaRight') endPress('MetaRight', true);
    if (lastTap?.key === 'editor-space') {
      clearTimeout(spaceTimer);
      lastTap = undefined;
      insertText(' ');
    }
  }
});
document.addEventListener('keyup', event => {
  if (event.code === 'Space' && (press?.key === 'editor-space' || press?.key === 'Space')) {
    event.preventDefault();
    endPress(press.key);
  } else if (event.code === 'MetaRight') {
    endPress(event.code);
  }
});
window.addEventListener('blur', () => {
  if (lastTap?.key === 'editor-space') insertText(' ');
  resetGesture();
  stop();
});
