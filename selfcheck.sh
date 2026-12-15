#!/bin/bash
set -eu
source "$(dirname "$0")/dictate.sh"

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
