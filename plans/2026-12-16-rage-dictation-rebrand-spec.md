# Rebrand: Best Dictation -> Rage Dictation

Date: 2026-12-16.

## Feel
"Rage" = urgency and intensity: I say it and it's sent NOW, no waiting. The icon is still subtle:
one colour, no red alarm, no blinking. The design says speed, action, forward motion (e.g. a mic
leaning forward with speed lines/a slash, a mic punching through a chevron, a sound wave shaped like
a lightning bolt). Not a generic mic. Must read at 16-18 pt in the menubar.

## Selling points (README hero + copy are built around these, in this order)
1. One key. Hold it, talk, let go: it's typed where your cursor is.
2. Extremely fast: text lands while you speak. No waiting for it.
3. One-time quick setup: everything downloads once, then you're done.
4. Free, local, always there: runs on your Mac, no account, no cloud, always works.
5. You can see it working: a live waveform shows it's hearing you.

## Phase A (now; another agent is editing this repo at the same time)
Create NEW files only. Do not edit, move or delete existing files. Do not commit or run git
commands that change state.
- docs/icons/rage-dictation.svg: app icon, single colour (one hue; tints/shades of it allowed, plus
  transparency), 1024 canvas, macOS rounded-square.
- docs/icons/rage-menu-template.svg: monochrome template glyph, same idea, 18pt.
- docs/rage-hero.svg: README hero image built around the five selling points above, same canvas size
  as docs/hero.svg.
- Rendered previews in docs/rage-previews/ (render with `qlmanage -t -s <size>`, which supports
  gradients): icon 1024 and 128, menubar glyph at 1x/2x on light AND dark backgrounds (white glyph on
  dark), hero. Look at every PNG yourself and iterate until it looks right.
- plans/2026-12-16-rage-readme-draft.md: the new README top section (title, tagline, the five
  points), short and punchy, honest (no claims the app doesn't meet).

## Phase B (later, after the native-app work is committed)
Rename everywhere: app name, bundle (RageDictation.app, bundle id), menus, installer, README, docs;
wire the new icons (.icns at all sizes, template tiff) and hero; remove old Best Dictation assets.

## Hero v2 (review of docs/rage-hero.svg: rejected)
Rejected: far too much text, reads like a notes app, misses the point.
The point: I'm talking to an AI. I need my thoughts in the prompt RIGHT NOW. Rage, effort, urgency,
caveman-brain simple. Hold one key, yell your thought, it's in the AI prompt box instantly.
- Generate it with the best available OpenAI image model (Codex's built-in image generation tool,
  e.g. gpt-image). Do not hand-draw it in SVG.
- Apple-style marketing look: clean, lots of space, one strong visual idea. Mostly imagery and symbols
  (a key being slammed, a burst of speech flying straight into an AI chat prompt box, speed lines),
  at most the name "Rage Dictation" and one 2-4 word line (e.g. "Talk. It's in."). No paragraphs, no
  feature columns. Palette matches the acid-green-on-dark icon.
- Output: docs/rage-hero.png (wide, ~2400x1260). Generate several, pick the best, view it yourself.
- Any text in the image must be spelled exactly right; regenerate if not.
