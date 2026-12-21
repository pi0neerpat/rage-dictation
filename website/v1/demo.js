(() => {
  const flow = document.querySelector("#onboarding");
  const steps = [...flow.querySelectorAll("[data-step]")];
  const panels = [...flow.querySelectorAll("[data-panel]")];
  const scratchpad = document.querySelector("#scratchpad");
  const hud = document.querySelector("#demo-hud");
  const status = document.querySelector("#demo-status");
  const keyButton = document.querySelector("#demo-key");
  const back = document.querySelector("#demo-back");
  const next = document.querySelector("#demo-next");
  const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
  const phrases = [
    "Here’s the plan. We’ll ship the first draft on Friday, then make it sharper on Monday.",
    "Open the terminal and check the logs from the last deploy. Start with the API server.",
    "Pick up coffee, call Alex, and add one more thing to the list: a keyboard that can keep up."
  ];
  const bars = Array.from({ length: 24 }, () => document.createElement("i"));
  const heights = bars.map(() => 2);
  hud.append(...bars);

  const holdDelay = 145;
  const tapDelay = 320;
  let step = 1;
  let phraseIndex = 0;
  let mode = "";
  let wordTimer;
  let waveTimer;
  let press;
  let lastTap;
  let spaceTimer;

  function insert(text) {
    scratchpad.setRangeText(text, scratchpad.selectionStart, scratchpad.selectionEnd, "end");
    scratchpad.scrollTop = scratchpad.scrollHeight;
  }

  function stop(message = "") {
    clearTimeout(wordTimer);
    clearInterval(waveTimer);
    mode = "";
    hud.hidden = true;
    hud.classList.remove("hands-free");
    status.textContent = message;
  }

  function start(kind) {
    stop();
    mode = kind;
    const handsFree = kind === "hands-free";
    hud.classList.toggle("hands-free", handsFree);
    hud.hidden = false;
    status.textContent = handsFree ? "Hands-free · tap to stop" : "Streaming sample";
    heights.fill(2);
    bars.forEach(bar => bar.style.removeProperty("--height"));
    const words = phrases[phraseIndex].split(" ");
    phraseIndex = (phraseIndex + 1) % phrases.length;
    let index = 0;

    function stream() {
      const before = scratchpad.value.slice(0, scratchpad.selectionStart);
      insert((before && !/\s$/.test(before) ? " " : "") + words[index]);
      index += 1;
      if (index < words.length) {
        wordTimer = setTimeout(stream, /[.!?,:]$/.test(words[index - 1]) ? 210 : 113);
      } else if (kind === "sample") {
        wordTimer = setTimeout(() => stop("Sample complete"), 200);
      } else if (handsFree) {
        wordTimer = setTimeout(() => start("hands-free"), 550);
      }
    }

    stream();
    if (!reducedMotion.matches) {
      let frame = 0;
      waveTimer = setInterval(() => {
        const amplitude = Math.abs(Math.sin(frame * .63) * Math.sin(frame * .34));
        frame += 1;
        heights.shift();
        heights.push(Math.round(2 + 24 * amplitude));
        bars.forEach((bar, i) => {
          const current = Number.parseInt(bar.style.getPropertyValue("--height"), 10) || 2;
          bar.style.transitionDuration = heights[i] > current ? "0ms" : "90ms";
          bar.style.setProperty("--height", `${heights[i]}px`);
        });
      }, 1000 / 14);
    }
  }

  function flushSpace() {
    if (spaceTimer === undefined) return;
    clearTimeout(spaceTimer);
    spaceTimer = undefined;
    insert(" ");
    lastTap = undefined;
  }

  function cancel() {
    clearTimeout(press?.timer);
    clearTimeout(spaceTimer);
    spaceTimer = undefined;
    press = lastTap = undefined;
    stop();
  }

  function pressKey(source, typesSpace = false) {
    if (press) return;
    if (lastTap?.source !== source) flushSpace();

    const doubleTap = lastTap?.source === source && performance.now() - lastTap.time < tapDelay;
    clearTimeout(spaceTimer);
    spaceTimer = undefined;
    lastTap = undefined;

    press = { source, typesSpace, used: mode === "hands-free" || doubleTap };
    if (mode === "hands-free") {
      stop("Hands-free stopped");
    } else if (doubleTap) {
      start("hands-free");
    } else {
      if (mode === "sample") stop();
      press.timer = setTimeout(() => {
        press.used = true;
        start("hold");
      }, holdDelay);
    }
  }

  function releaseKey(source) {
    if (press?.source !== source) return;
    clearTimeout(press.timer);
    if (mode === "hold") stop();
    if (!press.used) {
      lastTap = { source, time: performance.now() };
      if (press.typesSpace) spaceTimer = setTimeout(flushSpace, tapDelay);
    }
    press = undefined;
  }

  function showStep(newStep) {
    cancel();
    step = newStep;
    steps.forEach(button => {
      if (Number(button.dataset.step) === step) button.setAttribute("aria-current", "step");
      else button.removeAttribute("aria-current");
    });
    panels.forEach(panel => { panel.hidden = Number(panel.dataset.panel) !== step; });
    back.hidden = step === 1;
    next.hidden = step === 3;
    if (step === 3) scratchpad.focus();
  }

  steps.forEach(button => {
    button.addEventListener("click", () => showStep(Number(button.dataset.step)));
  });
  back.addEventListener("click", () => {
    showStep(step - 1);
    if (back.hidden) steps[0].focus();
  });
  next.addEventListener("click", () => showStep(step + 1));
  document.querySelector("#demo-start").addEventListener("click", event => {
    event.preventDefault();
    showStep(3);
    flow.scrollIntoView({ block: "nearest" });
  });

  document.querySelector("#demo-clear").addEventListener("click", () => {
    cancel();
    scratchpad.value = "";
    scratchpad.focus();
    status.textContent = "Scratchpad cleared";
  });
  function playSample() {
    cancel();
    start("sample");
  }
  document.querySelector("#demo-play").addEventListener("click", playSample);
  keyButton.addEventListener("click", event => {
    if (event.detail === 0) playSample();
  });
  keyButton.addEventListener("pointerdown", event => {
    if (!event.isPrimary || event.button !== 0) return;
    event.preventDefault();
    keyButton.setPointerCapture(event.pointerId);
    pressKey("pointer");
  });
  keyButton.addEventListener("pointerup", () => releaseKey("pointer"));
  keyButton.addEventListener("pointercancel", cancel);
  keyButton.addEventListener("lostpointercapture", () => {
    if (press?.source === "pointer") cancel();
  });

  document.addEventListener("keydown", event => {
    if (step !== 3) return;
    if (event.key === "Escape") {
      cancel();
      return;
    }
    const isSpace = event.code === "Space";
    const spaceOnControl = isSpace && event.target !== keyButton
      && event.target.closest?.("button, a, input, select, [contenteditable]");
    if ((event.code !== "MetaRight" && !isSpace) || spaceOnControl || event.altKey || event.ctrlKey || (isSpace && event.metaKey)) {
      if (!event.metaKey && event.key.length === 1) flushSpace();
      if (press?.source === "MetaRight" && event.key.length === 1) cancel();
      return;
    }
    event.preventDefault();
    if (!event.repeat) pressKey(event.code, isSpace && event.target === scratchpad);
  });
  document.addEventListener("keyup", event => releaseKey(event.code));
  scratchpad.addEventListener("blur", flushSpace);
  document.addEventListener("visibilitychange", () => { if (document.hidden) cancel(); });
  window.addEventListener("blur", cancel);
})();
