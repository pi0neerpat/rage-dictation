const DESIGNS = ["v1", "v2", "v3"];
const DESIGN_LABELS = {
  v1: "Design 1",
  v2: "Design 2",
  v3: "Design 3",
  general: "General",
};
const STORAGE_KEY = "rage-design-review-feedback-v1";
const AUTHOR_STORAGE_KEY = "rage-design-review-author";
const COMPARE_VIRTUAL_WIDTH = 1280;

const state = {
  view: readInitialView(), // "v1" | "v2" | "v3" | "compare"
  viewport: "desktop", // "desktop" | "tablet" | "mobile"
  filter: "design", // "design" | "all" | "open"
  pinMode: false,
  sidebarOpen: window.innerWidth >= 1080,
  offline: false,
  comments: [],
  votes: { v1: false, v2: false, v3: false },
  draftPin: null, // { xPct, yPx, viewport, design }
  editingId: null,
  confirmDeleteId: null,
  highlightedId: null,
  pulsingPinId: null,
  pendingScrollCommentId: null,
  lastAuthor: loadSavedAuthor(),
  scrollY: 0,
  iframeWin: null,
  iframeCleanup: null,
};

// DOM references
const el = {
  viewButtons: Array.from(document.querySelectorAll("[data-view]")),
  viewportButtons: Array.from(document.querySelectorAll("[data-viewport]")),
  singleOnlyControls: document.getElementById("single-only-controls"),
  openStandaloneLink: document.getElementById("open-standalone-link"),
  pinModeBtn: document.getElementById("pin-mode-btn"),
  favoriteActiveBtn: document.getElementById("favorite-active-btn"),
  copyFeedbackBtn: document.getElementById("copy-feedback-btn"),
  copyFeedbackLabel: document.getElementById("copy-feedback-label"),
  commentsToggleBtn: document.getElementById("comments-toggle-btn"),
  toolbarCommentsCount: document.getElementById("toolbar-comments-count"),

  singleStage: document.getElementById("single-stage"),
  compareStage: document.getElementById("compare-stage"),
  viewportFrame: document.getElementById("viewport-frame"),
  iframeStage: document.getElementById("iframe-stage"),
  previewIframe: document.getElementById("preview-iframe"),
  pinsLayer: document.getElementById("pins-layer"),
  pinOverlay: document.getElementById("pin-overlay"),

  pinComposer: document.getElementById("pin-composer"),
  pinComposerBadge: document.getElementById("pin-composer-badge"),
  pinComposerMeta: document.getElementById("pin-composer-meta"),
  pinComposerInput: document.getElementById("pin-composer-input"),
  pinCancelBtn: document.getElementById("pin-cancel-btn"),
  pinSaveBtn: document.getElementById("pin-save-btn"),

  sidebar: document.getElementById("comments-sidebar"),
  sidebarCloseBtn: document.getElementById("sidebar-close-btn"),
  sidebarScrim: document.getElementById("sidebar-scrim"),
  syncStatus: document.getElementById("sync-status"),
  syncStatusLabel: document.getElementById("sync-status-label"),

  filterDesignBtn: document.getElementById("filter-design-btn"),
  filterAllBtn: document.getElementById("filter-all-btn"),
  filterOpenBtn: document.getElementById("filter-open-btn"),

  generalComposer: document.getElementById("general-composer"),
  generalDesignSelect: document.getElementById("general-design-select"),
  authorInput: document.getElementById("author-input"),
  generalCommentInput: document.getElementById("general-comment-input"),
  commentsList: document.getElementById("comments-list"),
  toast: document.getElementById("toast"),
};

let toastTimer = null;
let pulseTimer = null;
let highlightTimer = null;
let copyTimer = null;

function readInitialView() {
  const hash = window.location.hash.replace(/^#/, "").toLowerCase();
  if (DESIGNS.includes(hash) || hash === "compare") return hash;
  return "v1";
}

function loadSavedAuthor() {
  try {
    return localStorage.getItem(AUTHOR_STORAGE_KEY) || "Reviewer";
  } catch {
    return "Reviewer";
  }
}

function saveAuthor(author) {
  const clean = (author || "").trim() || "Reviewer";
  state.lastAuthor = clean;
  try {
    localStorage.setItem(AUTHOR_STORAGE_KEY, clean);
  } catch {
    // ignore storage failures
  }
  return clean;
}

function showToast(message) {
  el.toast.textContent = message;
  el.toast.hidden = false;
  if (toastTimer) clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    el.toast.hidden = true;
  }, 2200);
}

function getLocalStore() {
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    if (!raw) return { comments: [], votes: { v1: false, v2: false, v3: false } };
    const parsed = JSON.parse(raw);
    return {
      comments: Array.isArray(parsed?.comments) ? parsed.comments : [],
      votes: {
        v1: Boolean(parsed?.votes?.v1),
        v2: Boolean(parsed?.votes?.v2),
        v3: Boolean(parsed?.votes?.v3),
      },
    };
  } catch {
    return { comments: [], votes: { v1: false, v2: false, v3: false } };
  }
}

function setLocalStore() {
  try {
    localStorage.setItem(
      STORAGE_KEY,
      JSON.stringify({ comments: state.comments, votes: state.votes })
    );
  } catch {
    // ignore storage failures
  }
}

function generateId() {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID();
  }
  return `local-${Date.now()}-${Math.random().toString(16).slice(2, 10)}`;
}

async function loadData() {
  try {
    const res = await fetch("/api/comments", { cache: "no-store" });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const contentType = res.headers.get("content-type") || "";
    if (!contentType.includes("application/json")) {
      throw new Error("Non-JSON response");
    }
    const data = await res.json();
    state.comments = Array.isArray(data.comments) ? data.comments : [];
    state.votes = {
      v1: Boolean(data.votes?.v1),
      v2: Boolean(data.votes?.v2),
      v3: Boolean(data.votes?.v3),
    };
    state.offline = false;
  } catch {
    const local = getLocalStore();
    state.comments = local.comments;
    state.votes = local.votes;
    state.offline = true;
  }
  renderAll();
}

async function createComment({ design, text, pin = null }) {
  const author = saveAuthor(el.authorInput.value);
  const payload = { design, author, text: text.trim(), pin };

  if (!state.offline) {
    try {
      const res = await fetch("/api/comments", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload),
      });
      if (!res.ok) {
        const err = await res.json().catch(() => ({}));
        throw new Error(err.error || `HTTP ${res.status}`);
      }
      const created = await res.json();
      state.comments.push(created);
      renderAll();
      return created;
    } catch (err) {
      if (err instanceof TypeError) {
        state.offline = true;
      } else {
        showToast(err.message || "Could not save comment");
        return null;
      }
    }
  }

  const created = {
    id: generateId(),
    design: payload.design,
    author: payload.author,
    text: payload.text,
    pin: payload.pin,
    resolved: false,
    createdAt: new Date().toISOString(),
  };
  state.comments.push(created);
  setLocalStore();
  renderAll();
  return created;
}

async function patchComment(id, updates) {
  const target = state.comments.find((c) => c.id === id);
  if (!target) return null;

  if (!state.offline) {
    try {
      const res = await fetch(`/api/comments/${encodeURIComponent(id)}`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(updates),
      });
      if (!res.ok) {
        const err = await res.json().catch(() => ({}));
        throw new Error(err.error || `HTTP ${res.status}`);
      }
      const updated = await res.json();
      const idx = state.comments.findIndex((c) => c.id === id);
      if (idx !== -1) state.comments[idx] = updated;
      renderAll();
      return updated;
    } catch (err) {
      if (err instanceof TypeError) {
        state.offline = true;
      } else {
        showToast(err.message || "Could not update comment");
        return null;
      }
    }
  }

  Object.assign(target, updates);
  setLocalStore();
  renderAll();
  return target;
}

async function deleteComment(id) {
  if (!state.offline) {
    try {
      const res = await fetch(`/api/comments/${encodeURIComponent(id)}`, {
        method: "DELETE",
      });
      if (!res.ok && res.status !== 404) {
        const err = await res.json().catch(() => ({}));
        throw new Error(err.error || `HTTP ${res.status}`);
      }
    } catch (err) {
      if (err instanceof TypeError) {
        state.offline = true;
      } else {
        showToast(err.message || "Could not delete comment");
        return false;
      }
    }
  }

  state.comments = state.comments.filter((c) => c.id !== id);
  if (state.editingId === id) state.editingId = null;
  if (state.confirmDeleteId === id) state.confirmDeleteId = null;
  if (state.offline) setLocalStore();
  renderAll();
  return true;
}

async function toggleVote(design) {
  if (!DESIGNS.includes(design)) return;
  const nextVal = !state.votes[design];

  if (!state.offline) {
    try {
      const res = await fetch("/api/votes", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ design, value: nextVal }),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const data = await res.json();
      state.votes = {
        v1: Boolean(data.votes?.v1),
        v2: Boolean(data.votes?.v2),
        v3: Boolean(data.votes?.v3),
      };
      renderAll();
      return;
    } catch (err) {
      if (err instanceof TypeError) {
        state.offline = true;
      } else {
        showToast("Could not update favorite");
        return;
      }
    }
  }

  state.votes[design] = nextVal;
  setLocalStore();
  renderAll();
}

// ── Pin Numbering ──
function getPinNumberMap() {
  const map = new Map();
  let n = 1;
  for (const c of state.comments) {
    if (c.pin) {
      map.set(c.id, n++);
    }
  }
  return map;
}

function getNextPinNumber() {
  let count = 0;
  for (const c of state.comments) {
    if (c.pin) count++;
  }
  return count + 1;
}

// ── Iframe Scroll Binding ──
function getIframeScrollY() {
  try {
    const win = el.previewIframe.contentWindow;
    if (!win) return 0;
    return (
      win.scrollY ||
      win.pageYOffset ||
      win.document?.documentElement?.scrollTop ||
      0
    );
  } catch {
    return 0;
  }
}

function detachIframeListeners() {
  if (state.iframeCleanup) {
    state.iframeCleanup();
    state.iframeCleanup = null;
  }
  state.iframeWin = null;
}

function attachIframeListeners() {
  detachIframeListeners();
  try {
    const win = el.previewIframe.contentWindow;
    const doc = el.previewIframe.contentDocument;
    if (!win || !doc) return;
    state.iframeWin = win;

    const onScroll = () => {
      state.scrollY = getIframeScrollY();
      updatePinPositions();
    };

    const onKeyDown = (e) => {
      if (e.key === "Escape" && (state.pinMode || state.draftPin)) {
        e.preventDefault();
        handleEscape();
      }
    };

    win.addEventListener("scroll", onScroll, { passive: true });
    win.addEventListener("resize", onScroll, { passive: true });
    doc.addEventListener("keydown", onKeyDown);

    state.iframeCleanup = () => {
      try {
        win.removeEventListener("scroll", onScroll);
        win.removeEventListener("resize", onScroll);
        doc.removeEventListener("keydown", onKeyDown);
      } catch {
        // iframe may already be unloaded
      }
    };

    state.scrollY = getIframeScrollY();
    updatePinPositions();
  } catch {
    // Same-origin access unavailable
    state.scrollY = 0;
  }
}

function scrollIframeToPin(comment) {
  if (!comment?.pin) return;
  try {
    const win = el.previewIframe.contentWindow;
    if (!win) return;
    const frameH = el.iframeStage.clientHeight || 600;
    const targetTop = Math.max(0, comment.pin.yPx - frameH * 0.3);
    win.scrollTo({ top: targetTop, behavior: "smooth" });
  } catch {
    // ignore
  }
}

function pulsePin(commentId) {
  state.pulsingPinId = commentId;
  renderPins();
  if (pulseTimer) clearTimeout(pulseTimer);
  pulseTimer = setTimeout(() => {
    state.pulsingPinId = null;
    renderPins();
  }, 1550);
}

function highlightComment(commentId) {
  state.highlightedId = commentId;
  renderCommentsList();
  const card = el.commentsList.querySelector(`[data-comment-id="${CSS.escape(commentId)}"]`);
  if (card) {
    card.scrollIntoView({ behavior: "smooth", block: "nearest" });
  }
  if (highlightTimer) clearTimeout(highlightTimer);
  highlightTimer = setTimeout(() => {
    if (state.highlightedId === commentId) {
      state.highlightedId = null;
      renderCommentsList();
    }
  }, 2200);
}

function jumpToComment(comment) {
  if (!comment) return;
  if (!state.sidebarOpen) {
    setSidebarOpen(true);
  }
  if (comment.design !== "general" && comment.design !== state.view) {
    state.pendingScrollCommentId = comment.pin ? comment.id : null;
    setView(comment.design);
    if (comment.pin) {
      state.highlightedId = comment.id;
    }
    return;
  }
  if (comment.pin) {
    scrollIframeToPin(comment);
    pulsePin(comment.id);
  }
  highlightComment(comment.id);
}

// ── View & Mode Transitions ──
function setView(nextView) {
  if (!DESIGNS.includes(nextView) && nextView !== "compare") return;
  const changed = state.view !== nextView;
  state.view = nextView;
  window.history.replaceState(null, "", `#${nextView}`);

  closeDraftPin();
  setPinMode(false);

  if (nextView === "compare") {
    state.filter = "all";
    el.generalDesignSelect.value = "general";
  } else {
    el.generalDesignSelect.value = nextView;
    if (changed) {
      const targetSrc = `./${nextView}/`;
      if (el.previewIframe.getAttribute("src") !== targetSrc) {
        detachIframeListeners();
        state.scrollY = 0;
        el.previewIframe.src = targetSrc;
      }
      el.previewIframe.title = `${DESIGN_LABELS[nextView]} preview`;
      el.openStandaloneLink.href = targetSrc;
    }
  }

  renderAll();
  if (nextView === "compare") {
    requestAnimationFrame(scaleCompareIframes);
  }
}

function setViewport(vp) {
  if (!["desktop", "tablet", "mobile"].includes(vp)) return;
  state.viewport = vp;
  el.viewportFrame.classList.remove("is-desktop", "is-tablet", "is-mobile");
  el.viewportFrame.classList.add(`is-${vp}`);
  renderToolbar();
  setTimeout(updatePinPositions, 280);
}

function setPinMode(enabled) {
  if (state.view === "compare") enabled = false;
  state.pinMode = enabled;
  el.pinOverlay.hidden = !enabled;
  el.pinModeBtn.classList.toggle("is-active", enabled);
  el.pinModeBtn.setAttribute("aria-pressed", String(enabled));
  if (!enabled) {
    closeDraftPin();
  }
}

function closeDraftPin() {
  state.draftPin = null;
  el.pinComposer.hidden = true;
  el.pinComposerInput.value = "";
  renderPins();
}

function setSidebarOpen(open) {
  state.sidebarOpen = open;
  renderSidebarShell();
  setTimeout(() => {
    updatePinPositions();
    if (state.view === "compare") scaleCompareIframes();
  }, 240);
}

function handleEscape() {
  if (state.editingId) {
    state.editingId = null;
    renderCommentsList();
    return;
  }
  if (state.draftPin) {
    closeDraftPin();
    return;
  }
  if (state.pinMode) {
    setPinMode(false);
    return;
  }
}

// ── Pin Placement ──
function openPinComposer(xPct, yPx, clickClientX, clickClientY) {
  const rect = el.iframeStage.getBoundingClientRect();
  state.draftPin = {
    xPct: Math.max(0, Math.min(100, Math.round(xPct * 100) / 100)),
    yPx: Math.max(0, Math.round(yPx)),
    viewport: state.viewport,
    design: state.view,
  };

  const pinNum = getNextPinNumber();
  el.pinComposerBadge.textContent = `#${pinNum}`;
  el.pinComposerMeta.textContent = `${DESIGN_LABELS[state.view]} · y=${state.draftPin.yPx}px · ${state.viewport}`;
  el.pinComposer.hidden = false;

  // Position composer beside the clicked pin without clipping
  const popW = Math.min(280, rect.width - 24);
  const popH = 152;
  const relX = clickClientX - rect.left;
  const relY = clickClientY - rect.top;

  let left = relX + 20;
  if (left + popW > rect.width - 12) {
    left = relX - popW - 20;
  }
  left = Math.max(12, Math.min(left, rect.width - popW - 12));

  let top = relY - 18;
  if (top + popH > rect.height - 12) {
    top = rect.height - popH - 12;
  }
  top = Math.max(12, top);

  el.pinComposer.style.left = `${left}px`;
  el.pinComposer.style.top = `${top}px`;

  renderPins();
  el.pinComposerInput.focus();
}

async function saveDraftPin() {
  if (!state.draftPin) return;
  const text = el.pinComposerInput.value.trim();
  if (!text) {
    el.pinComposerInput.focus();
    return;
  }

  const draft = state.draftPin;
  const created = await createComment({
    design: draft.design,
    text,
    pin: {
      xPct: draft.xPct,
      yPx: draft.yPx,
      viewport: draft.viewport,
    },
  });

  if (created) {
    closeDraftPin();
    setPinMode(false);
    if (!state.sidebarOpen) setSidebarOpen(true);
    highlightComment(created.id);
    showToast("Pinned comment saved");
  }
}

// ── Relative Time ──
function formatRelativeTime(iso) {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return "";
  const diffSec = Math.max(0, Math.floor((Date.now() - date.getTime()) / 1000));
  if (diffSec < 45) return "just now";
  const diffMin = Math.floor(diffSec / 60);
  if (diffMin < 60) return `${diffMin}m ago`;
  const diffHr = Math.floor(diffMin / 60);
  if (diffHr < 24) return `${diffHr}h ago`;
  const diffDay = Math.floor(diffHr / 24);
  if (diffDay < 7) return `${diffDay}d ago`;
  return date.toLocaleDateString(undefined, { month: "short", day: "numeric" });
}

// ── Markdown Export ──
function buildFeedbackMarkdown() {
  const pinNumbers = getPinNumberMap();
  const lines = ["# Rage Dictation — Design Review Feedback", ""];

  lines.push("## Favorites");
  const favored = DESIGNS.filter((d) => state.votes[d]);
  if (favored.length === 0) {
    lines.push("- None selected yet");
  } else {
    for (const d of favored) {
      lines.push(`- ★ ${DESIGN_LABELS[d]} (\`./${d}/\`)`);
    }
  }
  lines.push("");

  const groups = ["v1", "v2", "v3", "general"];
  let totalComments = 0;

  for (const group of groups) {
    const groupComments = state.comments.filter((c) => c.design === group);
    if (groupComments.length === 0) continue;
    totalComments += groupComments.length;
    const star = DESIGNS.includes(group) && state.votes[group] ? " ★" : "";
    lines.push(`## ${DESIGN_LABELS[group]}${star}`);

    for (const c of groupComments) {
      const box = c.resolved ? "[x]" : "[ ]";
      const pinNum = pinNumbers.get(c.id);
      const pinPrefix = pinNum
        ? `**#${pinNum}** (x=${c.pin.xPct}%, y=${c.pin.yPx}px, ${c.pin.viewport}) — `
        : "";
      const when = formatRelativeTime(c.createdAt);
      const text = c.text.replace(/\r?\n/g, " ");
      lines.push(`- ${box} ${pinPrefix}${text} _(${c.author}${when ? `, ${when}` : ""})_`);
    }
    lines.push("");
  }

  if (totalComments === 0) {
    lines.push("_No comments yet._");
  }

  return lines.join("\n").trim() + "\n";
}

async function copyFeedback() {
  const md = buildFeedbackMarkdown();
  let ok = false;
  if (navigator.clipboard && navigator.clipboard.writeText) {
    try {
      await navigator.clipboard.writeText(md);
      ok = true;
    } catch {
      ok = false;
    }
  }
  if (!ok) {
    const ta = document.createElement("textarea");
    ta.value = md;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    try {
      ok = document.execCommand("copy");
    } catch {
      ok = false;
    }
    document.body.removeChild(ta);
  }

  if (ok) {
    el.copyFeedbackLabel.textContent = "Copied";
    el.copyFeedbackBtn.classList.add("is-copied");
    if (copyTimer) clearTimeout(copyTimer);
    copyTimer = setTimeout(() => {
      el.copyFeedbackLabel.textContent = "Copy Feedback";
      el.copyFeedbackBtn.classList.remove("is-copied");
    }, 1800);
  } else {
    showToast("Clipboard unavailable");
  }
}

// ── Rendering ──
function renderToolbar() {
  const isCompare = state.view === "compare";
  el.singleOnlyControls.hidden = isCompare;
  el.singleStage.hidden = isCompare;
  el.compareStage.hidden = !isCompare;

  for (const btn of el.viewButtons) {
    const active = btn.dataset.view === state.view;
    btn.classList.toggle("is-active", active);
    btn.setAttribute("aria-pressed", String(active));
  }

  for (const d of DESIGNS) {
    const starEl = document.querySelector(`[data-star-for="${d}"]`);
    const countEl = document.querySelector(`[data-count-for="${d}"]`);
    if (starEl) starEl.hidden = !state.votes[d];
    const openCount = state.comments.filter((c) => c.design === d && !c.resolved).length;
    if (countEl) {
      countEl.hidden = openCount === 0;
      countEl.textContent = String(openCount);
    }
  }

  for (const btn of el.viewportButtons) {
    const active = btn.dataset.viewport === state.viewport;
    btn.classList.toggle("is-active", active);
    btn.setAttribute("aria-pressed", String(active));
  }

  if (!isCompare) {
    const fav = Boolean(state.votes[state.view]);
    el.favoriteActiveBtn.classList.toggle("is-favorited", fav);
    el.favoriteActiveBtn.setAttribute("aria-pressed", String(fav));
    const glyph = el.favoriteActiveBtn.querySelector(".fav-glyph");
    if (glyph) glyph.textContent = fav ? "★" : "☆";
    el.openStandaloneLink.href = `./${state.view}/`;
  }

  el.toolbarCommentsCount.textContent = String(state.comments.length);
  el.syncStatus.classList.toggle("is-offline", state.offline);
  el.syncStatusLabel.textContent = state.offline ? "Local only" : "Saved";
  el.syncStatus.title = state.offline
    ? "API unreachable — stored in browser localStorage"
    : "Persisted to website/feedback.json";
}

function renderCompareHeaders() {
  for (const d of DESIGNS) {
    const voteBtn = document.querySelector(`[data-vote-design="${d}"]`);
    if (voteBtn) {
      const fav = Boolean(state.votes[d]);
      voteBtn.classList.toggle("is-favorited", fav);
      voteBtn.setAttribute("aria-pressed", String(fav));
      const glyph = voteBtn.querySelector(".fav-glyph");
      if (glyph) glyph.textContent = fav ? "★" : "☆";
    }
    const countBtn = document.querySelector(`[data-open-comments-for="${d}"]`);
    if (countBtn) {
      const count = state.comments.filter((c) => c.design === d).length;
      countBtn.textContent = String(count);
    }
  }
}

function renderSidebarShell() {
  el.sidebar.classList.toggle("is-collapsed", !state.sidebarOpen);
  el.commentsToggleBtn.setAttribute("aria-expanded", String(state.sidebarOpen));
  const isNarrow = window.innerWidth < 1080;
  el.sidebarScrim.hidden = !(state.sidebarOpen && isNarrow);
}

function renderFilterTabs() {
  const isCompare = state.view === "compare";
  el.filterDesignBtn.disabled = isCompare;
  el.filterDesignBtn.textContent = isCompare ? "This Design" : DESIGN_LABELS[state.view];
  el.filterAllBtn.textContent = `All (${state.comments.length})`;
  const openCount = state.comments.filter((c) => !c.resolved).length;
  el.filterOpenBtn.textContent = openCount > 0 ? `Open (${openCount})` : "Open";

  const map = {
    design: el.filterDesignBtn,
    all: el.filterAllBtn,
    open: el.filterOpenBtn,
  };
  for (const [key, btn] of Object.entries(map)) {
    const active = state.filter === key;
    btn.classList.toggle("is-active", active);
    btn.setAttribute("aria-selected", String(active));
  }
}

function getFilteredComments() {
  let items = [...state.comments];
  if (state.filter === "design" && state.view !== "compare") {
    items = items.filter((c) => c.design === state.view);
  } else if (state.filter === "open") {
    items = items.filter((c) => !c.resolved);
  }
  // Newest first in sidebar? Keep newest on top so new notes appear immediately
  return items.sort((a, b) => (a.createdAt < b.createdAt ? 1 : -1));
}

function renderCommentsList() {
  const pinNumbers = getPinNumberMap();
  const items = getFilteredComments();
  el.commentsList.textContent = "";

  if (items.length === 0) {
    const empty = document.createElement("div");
    empty.className = "empty-state";
    if (state.filter === "open" && state.comments.length > 0) {
      empty.textContent = "All comments are resolved.";
    } else if (state.filter === "design" && state.view !== "compare") {
      empty.textContent = `No comments on ${DESIGN_LABELS[state.view]} yet. Press C to pin directly on the page, or post a note above.`;
    } else {
      empty.textContent = "No comments yet. Pick a design and press C to drop a pinned note, or post a general comment above.";
    }
    el.commentsList.appendChild(empty);
    return;
  }

  for (const comment of items) {
    const card = document.createElement("article");
    card.className = "comment-card";
    card.dataset.commentId = comment.id;
    card.setAttribute("role", "listitem");
    if (comment.resolved) card.classList.add("is-resolved");
    if (state.highlightedId === comment.id) card.classList.add("is-highlighted");

    // Top metadata row
    const top = document.createElement("div");
    top.className = "comment-top";

    const pinNum = pinNumbers.get(comment.id);
    if (pinNum && comment.pin) {
      const badge = document.createElement("button");
      badge.type = "button";
      badge.className = "pin-badge";
      badge.textContent = `#${pinNum}`;
      badge.title = `Jump to pin #${pinNum} (${comment.pin.yPx}px)`;
      badge.addEventListener("click", () => jumpToComment(comment));
      top.appendChild(badge);
    }

    const designTag = document.createElement("span");
    designTag.className = "design-tag";
    designTag.textContent = DESIGN_LABELS[comment.design] || comment.design;
    top.appendChild(designTag);

    if (comment.pin && comment.pin.viewport && comment.pin.viewport !== "desktop") {
      const vpTag = document.createElement("span");
      vpTag.className = "viewport-tag";
      vpTag.textContent = comment.pin.viewport;
      top.appendChild(vpTag);
    }

    const meta = document.createElement("span");
    meta.className = "comment-meta";
    meta.textContent = formatRelativeTime(comment.createdAt);
    meta.title = new Date(comment.createdAt).toLocaleString();
    top.appendChild(meta);

    card.appendChild(top);

    const author = document.createElement("div");
    author.className = "comment-author";
    author.textContent = comment.author || "Reviewer";
    card.appendChild(author);

    if (state.editingId === comment.id) {
      const editBox = document.createElement("div");
      editBox.className = "edit-box";

      const ta = document.createElement("textarea");
      ta.className = "edit-textarea";
      ta.rows = 3;
      ta.value = comment.text;

      const editActions = document.createElement("div");
      editActions.className = "edit-actions";

      const cancelBtn = document.createElement("button");
      cancelBtn.type = "button";
      cancelBtn.className = "mini-btn";
      cancelBtn.textContent = "Cancel";
      cancelBtn.addEventListener("click", () => {
        state.editingId = null;
        renderCommentsList();
      });

      const saveBtn = document.createElement("button");
      saveBtn.type = "button";
      saveBtn.className = "mini-btn is-primary";
      saveBtn.textContent = "Save";
      const submitEdit = async () => {
        const nextText = ta.value.trim();
        if (!nextText) {
          ta.focus();
          return;
        }
        const updated = await patchComment(comment.id, { text: nextText });
        if (updated) {
          state.editingId = null;
          renderCommentsList();
        }
      };
      saveBtn.addEventListener("click", submitEdit);

      ta.addEventListener("keydown", (e) => {
        if ((e.metaKey || e.ctrlKey) && e.key === "Enter") {
          e.preventDefault();
          submitEdit();
        } else if (e.key === "Escape") {
          e.preventDefault();
          state.editingId = null;
          renderCommentsList();
        }
      });

      editActions.append(cancelBtn, saveBtn);
      editBox.append(ta, editActions);
      card.appendChild(editBox);
      requestAnimationFrame(() => {
        ta.focus();
        ta.setSelectionRange(ta.value.length, ta.value.length);
      });
    } else {
      const body = document.createElement("p");
      body.className = "comment-body";
      body.textContent = comment.text;
      card.appendChild(body);

      const actions = document.createElement("div");
      actions.className = "comment-actions";

      const editBtn = document.createElement("button");
      editBtn.type = "button";
      editBtn.className = "text-action-btn";
      editBtn.textContent = "Edit";
      editBtn.addEventListener("click", () => {
        state.editingId = comment.id;
        state.confirmDeleteId = null;
        renderCommentsList();
      });

      const resolveBtn = document.createElement("button");
      resolveBtn.type = "button";
      resolveBtn.className = "text-action-btn";
      if (comment.resolved) resolveBtn.classList.add("is-resolve-active");
      resolveBtn.textContent = comment.resolved ? "Reopen" : "Resolve";
      resolveBtn.addEventListener("click", () => {
        patchComment(comment.id, { resolved: !comment.resolved });
      });

      const deleteBtn = document.createElement("button");
      deleteBtn.type = "button";
      deleteBtn.className = "text-action-btn";
      if (state.confirmDeleteId === comment.id) {
        deleteBtn.classList.add("is-danger");
        deleteBtn.textContent = "Confirm delete";
        deleteBtn.addEventListener("click", () => deleteComment(comment.id));
      } else {
        deleteBtn.textContent = "Delete";
        deleteBtn.addEventListener("click", () => {
          state.confirmDeleteId = comment.id;
          renderCommentsList();
          setTimeout(() => {
            if (state.confirmDeleteId === comment.id) {
              state.confirmDeleteId = null;
              renderCommentsList();
            }
          }, 3000);
        });
      }

      actions.append(editBtn, resolveBtn, deleteBtn);
      card.appendChild(actions);
    }

    el.commentsList.appendChild(card);
  }
}

function renderPins() {
  el.pinsLayer.textContent = "";
  if (state.view === "compare") return;

  const pinNumbers = getPinNumberMap();
  const designComments = state.comments.filter(
    (c) => c.design === state.view && c.pin
  );

  for (const comment of designComments) {
    const marker = document.createElement("button");
    marker.type = "button";
    marker.className = "pin-marker";
    marker.dataset.pinId = comment.id;
    marker.dataset.xPct = String(comment.pin.xPct);
    marker.dataset.yPx = String(comment.pin.yPx);
    if (comment.resolved) marker.classList.add("is-resolved");
    if (state.pulsingPinId === comment.id) marker.classList.add("is-pulsing");

    const num = pinNumbers.get(comment.id) || "?";
    marker.textContent = String(num);
    marker.title = `#${num}: ${comment.text.slice(0, 80)}`;
    marker.setAttribute("aria-label", `Pin ${num}: ${comment.text.slice(0, 60)}`);
    marker.addEventListener("click", (e) => {
      e.stopPropagation();
      if (!state.sidebarOpen) setSidebarOpen(true);
      highlightComment(comment.id);
    });

    el.pinsLayer.appendChild(marker);
  }

  if (state.draftPin && state.draftPin.design === state.view) {
    const draftMarker = document.createElement("div");
    draftMarker.className = "pin-marker is-draft";
    draftMarker.dataset.xPct = String(state.draftPin.xPct);
    draftMarker.dataset.yPx = String(state.draftPin.yPx);
    draftMarker.textContent = String(getNextPinNumber());
    el.pinsLayer.appendChild(draftMarker);
  }

  updatePinPositions();
}

function updatePinPositions() {
  const scrollY = getIframeScrollY();
  const stageH = el.iframeStage.clientHeight || 0;
  const markers = el.pinsLayer.querySelectorAll(".pin-marker");

  for (const marker of markers) {
    const xPct = Number(marker.dataset.xPct);
    const yPx = Number(marker.dataset.yPx);
    const topPx = yPx - scrollY;
    marker.style.left = `${xPct}%`;
    marker.style.top = `${topPx}px`;
    const offscreen = topPx < -32 || topPx > stageH + 32;
    marker.style.visibility = offscreen ? "hidden" : "visible";
  }
}

function scaleCompareIframes() {
  const hosts = document.querySelectorAll("[data-scale-host]");
  for (const host of hosts) {
    const iframe = host.querySelector("iframe");
    if (!iframe) continue;
    const width = host.clientWidth;
    const height = host.clientHeight;
    if (width <= 0 || height <= 0) continue;
    const scale = width / COMPARE_VIRTUAL_WIDTH;
    iframe.style.transform = `scale(${scale})`;
    iframe.style.width = `${COMPARE_VIRTUAL_WIDTH}px`;
    iframe.style.height = `${Math.ceil(height / scale)}px`;
  }
}

function renderAll() {
  renderToolbar();
  renderCompareHeaders();
  renderSidebarShell();
  renderFilterTabs();
  renderCommentsList();
  renderPins();
}

// ── Event Wiring ──
for (const btn of el.viewButtons) {
  btn.addEventListener("click", () => setView(btn.dataset.view));
}

for (const btn of el.viewportButtons) {
  btn.addEventListener("click", () => setViewport(btn.dataset.viewport));
}

el.favoriteActiveBtn.addEventListener("click", () => {
  if (DESIGNS.includes(state.view)) toggleVote(state.view);
});

el.pinModeBtn.addEventListener("click", () => {
  setPinMode(!state.pinMode);
});

el.copyFeedbackBtn.addEventListener("click", copyFeedback);

el.commentsToggleBtn.addEventListener("click", () => {
  setSidebarOpen(!state.sidebarOpen);
});

el.sidebarCloseBtn.addEventListener("click", () => setSidebarOpen(false));
el.sidebarScrim.addEventListener("click", () => setSidebarOpen(false));

// Compare card buttons
document.querySelectorAll("[data-vote-design]").forEach((btn) => {
  btn.addEventListener("click", () => toggleVote(btn.dataset.voteDesign));
});

document.querySelectorAll("[data-focus-design]").forEach((btn) => {
  btn.addEventListener("click", () => setView(btn.dataset.focusDesign));
});

document.querySelectorAll("[data-open-comments-for]").forEach((btn) => {
  btn.addEventListener("click", () => {
    const design = btn.dataset.openCommentsFor;
    setView(design);
    state.filter = "design";
    setSidebarOpen(true);
    renderAll();
  });
});

// Filter tabs
el.filterDesignBtn.addEventListener("click", () => {
  if (state.view === "compare") return;
  state.filter = "design";
  renderFilterTabs();
  renderCommentsList();
});

el.filterAllBtn.addEventListener("click", () => {
  state.filter = "all";
  renderFilterTabs();
  renderCommentsList();
});

el.filterOpenBtn.addEventListener("click", () => {
  state.filter = "open";
  renderFilterTabs();
  renderCommentsList();
});

// Pin overlay click
el.pinOverlay.addEventListener("click", (e) => {
  if (!state.pinMode || state.view === "compare") return;
  const rect = el.iframeStage.getBoundingClientRect();
  if (rect.width <= 0) return;
  const xPct = ((e.clientX - rect.left) / rect.width) * 100;
  const yPx = e.clientY - rect.top + getIframeScrollY();
  openPinComposer(xPct, yPx, e.clientX, e.clientY);
});

// Pin composer actions
el.pinCancelBtn.addEventListener("click", closeDraftPin);
el.pinSaveBtn.addEventListener("click", saveDraftPin);
el.pinComposerInput.addEventListener("keydown", (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key === "Enter") {
    e.preventDefault();
    saveDraftPin();
  } else if (e.key === "Escape") {
    e.preventDefault();
    closeDraftPin();
  }
});

// General comment composer
el.generalComposer.addEventListener("submit", async (e) => {
  e.preventDefault();
  const text = el.generalCommentInput.value.trim();
  if (!text) {
    el.generalCommentInput.focus();
    return;
  }
  const design = el.generalDesignSelect.value;
  const created = await createComment({ design, text, pin: null });
  if (created) {
    el.generalCommentInput.value = "";
    highlightComment(created.id);
    showToast("Comment posted");
  }
});

el.generalCommentInput.addEventListener("keydown", (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key === "Enter") {
    e.preventDefault();
    el.generalComposer.requestSubmit();
  }
});

// Iframe load
el.previewIframe.addEventListener("load", () => {
  attachIframeListeners();
  if (state.pendingScrollCommentId) {
    const target = state.comments.find((c) => c.id === state.pendingScrollCommentId);
    state.pendingScrollCommentId = null;
    if (target?.pin) {
      setTimeout(() => {
        scrollIframeToPin(target);
        pulsePin(target.id);
        highlightComment(target.id);
      }, 120);
    }
  }
});

// Global keyboard shortcuts
document.addEventListener("keydown", (e) => {
  const tag = e.target?.tagName?.toLowerCase();
  const isTyping =
    tag === "input" ||
    tag === "textarea" ||
    tag === "select" ||
    Boolean(e.target?.isContentEditable);

  if (e.key === "Escape") {
    handleEscape();
    return;
  }

  if (
    !isTyping &&
    !e.metaKey &&
    !e.ctrlKey &&
    !e.altKey &&
    e.key.toLowerCase() === "c"
  ) {
    if (state.view === "compare") {
      showToast("Focus a design to drop a pinned comment");
      return;
    }
    e.preventDefault();
    setPinMode(!state.pinMode);
  }
});

// Resize observers
const resizeObserver = new ResizeObserver(() => {
  updatePinPositions();
  if (state.view === "compare") {
    scaleCompareIframes();
  }
});
resizeObserver.observe(el.iframeStage);
document.querySelectorAll("[data-scale-host]").forEach((h) => resizeObserver.observe(h));

window.addEventListener("resize", () => {
  renderSidebarShell();
  updatePinPositions();
  if (state.view === "compare") scaleCompareIframes();
});

// Initialize
el.authorInput.value = state.lastAuthor === "Reviewer" ? "" : state.lastAuthor;
if (state.view === "compare") {
  el.generalDesignSelect.value = "general";
  state.filter = "all";
} else {
  const initialSrc = `./${state.view}/`;
  el.previewIframe.src = initialSrc;
  el.previewIframe.title = `${DESIGN_LABELS[state.view]} preview`;
  el.openStandaloneLink.href = initialSrc;
  el.generalDesignSelect.value = state.view;
}

renderAll();
loadData();
