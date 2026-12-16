#!/bin/bash
set -eu
source "$(dirname "$0")/dictate.sh"

backend_test_dir=$(mktemp -d)
trap 'rm -rf "$backend_test_dir"' EXIT
DICTATE_DIR="$backend_test_dir" bash "$(dirname "$0")/dictate.sh" backend remote
[[ $(DICTATE_DIR="$backend_test_dir" bash "$(dirname "$0")/dictate.sh" backend) == remote ]]
DICTATE_DIR="$backend_test_dir" bash "$(dirname "$0")/dictate.sh" backend local
mkdir -p "$backend_test_dir/models"
: >"$backend_test_dir/models/ggml-base.en.bin"
menu=$(DICTATE_DIR="$backend_test_dir" bash "$(dirname "$0")/dictate.sh" models --menu)
[[ $menu == $'local\nggml-base.en\nggml-base.en' ]]
echo "PASS backend configuration and model menu"
rm -rf "$backend_test_dir"
trap - EXIT

python3 -B - "$host_script" <<'PY'
import importlib.util
import os
import sys
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("dictate", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    state = root / "state"
    (state / "models").mkdir(parents=True)
    (state / "models/ggml-base.en.bin").touch()
    log = root / "args"
    cli = root / "whisper-cli"
    cli.write_text("#!/usr/bin/env python3\nimport pathlib, sys\n"
                   f"pathlib.Path({str(log)!r}).open('a').write(' '.join(sys.argv[1:]) + '\\n')\n"
                   "if '-ng' not in sys.argv: sys.exit(134)\n"
                   "pathlib.Path(sys.argv[sys.argv.index('-f') + 1] + '.txt').write_text('[BLANK_AUDIO] Ready')\n")
    cli.chmod(0o755)
    os.environ["PATH"] = f"{root}:{os.environ['PATH']}"
    text, _ = module.transcribe_local(state, "ggml-base.en", b"\0" * 3200, sample_rate=16000)
    calls = log.read_text().splitlines()
    assert text == "Ready" and len(calls) == 2, (text, calls)
    assert all(flag in calls[0] for flag in ("-bs 1", "-bo 1", "-nf")) and "-ng" not in calls[0], calls
    assert calls[1].endswith("-ng"), calls
print("PASS Whisper SIGABRT CPU retry")
PY

filtered=$(printf '%s\n' '- Turn  on' '[BLANK_AUDIO]' '[no audio]' '[INAUDIBLE]' '(silence)' \
  '[music] (applause)' ' the living room (scoffs) lights *breathes* please (laughs).' '♪ la la ♪' '- ' | python3 "$host_script" --filter)
[[ $filtered == 'Turn on the living room lights please.' ]] || { echo "Tag filter failed" >&2; exit 1; }
echo "PASS non-speech tag filter"

if [[ ${1:-} == --filter-only ]]; then exit 0; fi

temp_dir=$(mktemp -d)
trap 'rm -rf "$temp_dir"' EXIT

duration() {
  ffprobe -v error -show_entries format=duration -of csv=p=0 "$1"
}

if [[ ${1:-} == --stream ]]; then
  phrases=(
    'Please turn on the living room lights this evening.'
    'The train station is across the street from the library.'
    'I wrote a short note about our afternoon meeting.'
    'Leave the fresh apples on the kitchen counter for breakfast.'
    'The lighthouse will be open until six on Saturday.'
  )
  for i in "${!phrases[@]}"; do
    say -r 145 -o "$temp_dir/$i.aiff" "${phrases[i]}"
    pad=1.65
    [[ $i != 4 ]] || pad=0
    ffmpeg -loglevel error -i "$temp_dir/$i.aiff" -af "apad=pad_dur=$pad" \
      -ar 16000 -ac 1 -f f32le - >>"$temp_dir/sample.f32"
  done
  printf 'Synthesized sample %.2f s\n' "$(awk -v bytes="$(wc -c <"$temp_dir/sample.f32")" 'BEGIN {print bytes / 64000}')"
  python3 "$host_script" --stream-check ggml-base.en "$temp_dir/sample.f32" | tee "$temp_dir/segments"
  python3 - "$temp_dir/segments" <<'PY'
import sys
from pathlib import Path

segments = [line.split("\t", 5) for line in Path(sys.argv[1]).read_text().splitlines()]
assert all(row[0] == "SEGMENT" and int(row[1]) == index for index, row in enumerate(segments, 1)), segments
assert len(segments) >= 3, segments
text = " ".join(row[5] for row in segments if row[5])
assert "\n" not in text
start = 0
for phrase in ("living room lights", "train station", "afternoon meeting", "kitchen counter", "lighthouse"):
    start = text.lower().index(phrase, start) + len(phrase)
for _, number, duration, host, latency, _ in segments:
    print(f"Segment {number}: {duration} s audio, {host} s host round trip, {latency} s pause/release to transcript")
print(f"PASS ordered host transcription: {text}")
PY
  exit 0
fi

check_capture() {
  local stop_pid actual=""
  bash "$(dirname "$0")/dictate.sh" stop >"$temp_dir/transcript" &
  stop_pid=$!
  while kill -0 "$stop_pid" 2>/dev/null; do
    if [[ -s "$capture/result" && -f "$capture/mic.caf" ]]; then
      actual=$(duration "$capture/mic.caf")
      break
    fi
    sleep 0.05
  done
  wait "$stop_pid"
  awk -v actual="$actual" -v expected="$1" 'BEGIN {
    printf "Capture %.3f s, expected %.3f s\n", actual, expected
    exit (actual - expected > 0.5 || expected - actual > 0.5)
  }'
}

if [[ ${1:-} == --levels || ${1:-} == --live ]]; then
  hold=1
  [[ ${1:-} != --live ]] || hold=45
  echo "Speak during the $hold-second capture."
  bash "$(dirname "$0")/dictate.sh" record
  sleep "$hold"
  check_capture "$hold"
  cat "$temp_dir/transcript"
  printf '\n'
  grep -Eq '^lavfi\.astats\.Overall\.RMS_level=-?[0-9]+(\.[0-9]+)?$' "$dir/level.log"
  echo "PASS microphone capture"
  exit 0
fi

say -o "$temp_dir/sample.aiff" "Turn on the living room lights"
sample_duration=$(duration "$temp_dir/sample.aiff")
if [[ $sample_duration == N/A || -z $sample_duration ]]; then
  echo "say did not produce audio" >&2
  exit 1
fi
transcribe "$temp_dir/sample.aiff" >"$temp_dir/transcript"
[[ $(wc -l <"$temp_dir/transcript") -eq 0 ]] || { echo "Transcript contains a newline" >&2; exit 1; }
text=$(<"$temp_dir/transcript")
printf 'Transcript: %s\n' "$text"
printf '%s\n' "$text" | grep -Eiq '(^|[^[:alpha:]])living room lights([^[:alpha:]]|$)'
printf 'PASS host transcription with %s\n' "$(selected_model)"

if [[ ${1:-} == --long ]]; then
  say -r 125 -o "$temp_dir/long.aiff" "
The morning started at the train station. I brought a notebook, a jacket, and a bottle of water.
Across the platform, the conductor checked his watch while the passengers waited for the doors to open.
We traveled past several farms and a wide river. I spent part of the journey reading a few chapters.
At midday we reached the old library. The side entrance was unlocked, so we walked up the narrow staircase.
We found a quiet room overlooking the town square and took our time looking through the shelves.
There was a map of the coast between two books. It showed where ships used to stop on their way north.
After lunch the sun came out and the streets grew busier. A woman played music beside the bridge.
We stayed for a few more minutes, then stopped to pick up postcards for our friends back home.
On the way to the harbor we passed a market where vendors were setting out baskets of apples and bread.
We bought a loaf for the trip, followed the road past the fishing boats, and stopped for a photograph.
Finally we reached the lighthouse. I watched the waves for a moment before we turned around and went back."
  input_duration=$(duration "$temp_dir/long.aiff")
  awk -v duration="$input_duration" 'BEGIN {
    printf "Synthesized input %.3f s\n", duration
    exit (duration < 60 || duration > 90)
  }'
  DICTATE_TEST_INPUT="$temp_dir/long.aiff" bash "$(dirname "$0")/dictate.sh" record
  sleep "$input_duration"
  check_capture "$input_duration"
  [[ $(wc -l <"$temp_dir/transcript") -eq 0 ]] || { echo "Transcript contains a newline" >&2; exit 1; }
  text=$(<"$temp_dir/transcript")
  for phrase in 'train station' 'old library' 'lighthouse' 'went back'; do
    printf '%s\n' "$text" | grep -Fqi "$phrase" || { echo "Missing phrase: $phrase" >&2; exit 1; }
  done
  echo "PASS long capture and transcription"
fi
