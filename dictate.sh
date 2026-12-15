#!/bin/bash
set -eu
export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH

umask 077
dir=${DICTATE_DIR:-$HOME/.local/share/dictate}
capture=$dir/capture
recorder=$dir/live/record-mic
host_script=$(dirname "${BASH_SOURCE[0]}")/host-transcribe.py

# Whisper ALWAYS runs on the host (host-media :8781). base.en/tiny.en live in VMShare/.dictate/models,
# which the host reads; turbo/small.en live in the host's own models dir.
host_models() {
  printf '%s\n' ggml-base.en ggml-tiny.en ggml-small.en ggml-large-v3-turbo-q5_0
}

valid_model() {
  case $1 in
    ggml-base.en|ggml-tiny.en|ggml-small.en|ggml-large-v3-turbo-q5_0) return 0 ;;
    *) return 1 ;;
  esac
}

selected_model() {
  local name
  if [[ -s "$dir/model" ]]; then
    name=$(<"$dir/model")
    if valid_model "$name"; then
      printf '%s\n' "$name"
      return
    fi
  fi
  printf '%s\n' ggml-base.en
}

transcribe() {
  python3 "$host_script" "$dir" "$(selected_model)" "$1"
}

record_capture() {
  local result=0
  if [[ -n ${DICTATE_TEST_INPUT:-} ]]; then
    touch "$capture/ready"
    ffmpeg -loglevel error -re -i "$DICTATE_TEST_INPUT" -c:a pcm_f32le "$capture/mic.caf" || result=$?
  else
    "$recorder" "$capture" "$@" || result=$?
  fi
  if [[ ! -s "$capture/result" ]]; then
    printf '%s\n' "$result" >"$capture/result.tmp" &&
      mv "$capture/result.tmp" "$capture/result" || return 1
  fi
  return "$result"
}

wait_for_capture() {
  local i
  for ((i = 0; i < 100; i++)); do
    [[ -d "$capture" ]] || return 1
    [[ ! -s "$capture/result" ]] || return 1
    [[ ! -f "$capture/ready" ]] || return 0
    sleep 0.05
  done
  return 1
}

# The selfcheck sources this file to use the same transcription path.
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0

case ${1:-} in
  record)
    if [[ -z ${DICTATE_TEST_INPUT:-} && ! -x "$recorder" ]]; then
      echo "Missing microphone recorder: $recorder. Run install-hammerspoon.sh first." >&2
      exit 1
    fi
    mkdir -p "$dir"
    if [[ -f "$capture/abandoned" && -s "$capture/result" ]]; then rm -rf "$capture"; fi
    mkdir "$capture" 2>/dev/null || { echo "A capture is already open" >&2; exit 1; }
    if [[ ${2:-} == --stream ]]; then
      printf 'CAPTURE_OPEN\n'
      set --
      if [[ ${DICTATE_MEASURE:-} == 1 || -e $dir/measure ]]; then set -- --measure; fi
      record_capture "$@" </dev/null 2>"$dir/mic.log" &
      recorder_pid=$!
      abandoned=0
      if ! wait_for_capture && [[ -d "$capture" && ! -s "$capture/result" ]]; then
        if touch "$capture/abandoned" "$capture/stop"; then
          abandoned=1
          printf 'CAPTURE_TIMEOUT\n'
        fi
      fi
      if wait "$recorder_pid"; then exit 0; else result=$?; fi
      if [[ $abandoned == 0 ]] && mkdir "$capture/finalizing" 2>/dev/null; then rm -rf "$capture"; fi
      exit "$result"
    fi
    record_capture </dev/null >"$dir/level.log" 2>"$dir/mic.log" &
    if wait_for_capture; then exit 0; fi
    if [[ -s "$capture/result" ]]; then
      rm -rf "$capture"
    else
      touch "$capture/abandoned" "$capture/stop"
    fi
    echo "Could not start microphone capture (see $dir/mic.log)" >&2
    exit 1
    ;;
  stop)
    [[ -d "$capture" ]] || exit 0
    mkdir "$capture/finalizing" 2>/dev/null || { echo "A capture is already stopping" >&2; exit 1; }
    touch "$capture/stop"
    for ((i = 0; i < 100; i++)); do
      [[ ! -s "$capture/result" ]] || break
      sleep 0.05
    done
    if [[ ! -s "$capture/result" ]]; then
      rmdir "$capture/finalizing"
      echo "Timed out waiting for microphone capture to finish" >&2
      exit 1
    fi
    if [[ $(<"$capture/result") != 0 ]]; then
      rm -rf "$capture"
      echo "Microphone capture failed (see $dir/mic.log)" >&2
      exit 1
    fi
    exec python3 "$host_script" "$dir" "$(selected_model)" "$capture/mic.caf" "$capture"
    ;;
  models)
    host_models
    ;;
  model)
    if [[ $# == 1 ]]; then selected_model; exit; fi
    if [[ $# != 2 ]] || ! valid_model "$2"; then
      echo "Unknown host Whisper model: ${2:-}" >&2
      exit 2
    fi
    mkdir -p "$dir"
    model_file=$(mktemp "$dir/model.XXXXXX")
    trap 'rm -f "$model_file"' EXIT
    printf '%s\n' "$2" >"$model_file"
    mv -f "$model_file" "$dir/model"
    ;;
  last)
    if [[ -f "$dir/last" ]]; then cat "$dir/last"; fi
    ;;
  *)
    echo "usage: $0 record|stop|models|model [name]|last" >&2
    exit 2
    ;;
esac
