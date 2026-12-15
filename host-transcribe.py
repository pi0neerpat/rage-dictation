"""Run a dictation job on the host and clean up its VMShare files."""
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SHARE = Path("/Volumes/My Shared Files/VMShare")
# Whisper writes non-speech as [tags], (sounds), *actions* and music notes; drop them anywhere.
NONSPEECH = re.compile(r"\[[^\[\]]*\]|\([^()]*\)|\*[^*]*\*|\u266a[^\u266a]*\u266a|[\u266a\u266b\u266c]")


def clean_transcript(text):
    text = " ".join(NONSPEECH.sub(" ", text).split())
    text = re.sub(r"(?:^|(?<=\s))-+(?:\s+|$)", "", text).strip()  # speaker-turn dashes
    text = re.sub(r"\s+([,.!?;:])", r"\1", text)
    return "" if not re.search(r"\w", text) else text.lstrip(",.;: ")


def interrupt(_signum, _frame):
    raise KeyboardInterrupt


def run_job(hm_client, token, base, payload):
    """hm_client.run_job backs off to 2 s polls; poll every 0.1 s so a finished job returns at once."""
    jid = hm_client.call(token, base + "/jobs", "POST", payload)["id"]
    try:
        while True:
            job = hm_client.call(token, f"{base}/jobs/{jid}")
            if job["status"] in ("done", "failed", "cancelled"):
                return job
            time.sleep(0.1)
    except KeyboardInterrupt:
        hm_client.call(token, f"{base}/jobs/{jid}/cancel", "POST")
        raise


def transcribe(state, model, source):
    client = Path.home() / ".local/bin/host-whisper"
    client_dir = client.resolve().parent if client.exists() else SHARE / "host-media/vm"
    sys.path.insert(0, str(client_dir))
    sys.dont_write_bytecode = True
    import hm_client

    token, base = hm_client.load("whisper")
    share_dir = SHARE / ".dictate"
    share_dir.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="take-", dir=share_dir) as job_dir:
        wav = Path(job_dir) / "rec.wav"
        subprocess.run(
            ["ffmpeg", "-loglevel", "error", "-i", source, "-ar", "16000", "-ac", "1", wav],
            check=True,
        )
        staged = share_dir / "models" / (model + ".bin")
        model_arg = str(staged) if staged.is_file() else model + ".bin"
        # Greedy decoding: ~same text as beam search here, noticeably faster on the host.
        argv = ["-m", model_arg, "-f", str(wav), "-otxt", "-nt", "-bs", "1", "-bo", "1", "-nf"]
        start = time.monotonic()
        job = run_job(hm_client, token, base, {"argv": argv})
        elapsed = time.monotonic() - start
        if job["status"] != "done":
            raise RuntimeError("Host Whisper job " + job["status"])
        if job["result"]["exit_code"]:
            result = job["result"]
            detail = result.get("stderr", "").replace(token, "[redacted]").strip().splitlines()
            message = f"Host Whisper exited with status {result['exit_code']}"
            if detail:
                message += "\n" + "\n".join(detail[-8:])
            raise RuntimeError(message)
        text = clean_transcript(wav.with_suffix(".wav.txt").read_text(encoding="utf-8"))

    state.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=state, prefix="last.", delete=False) as last:
        last_path = Path(last.name)
        try:
            last.write(f"{elapsed:.1f}\n")
            last.flush()
            last_path.replace(state / "last")
        finally:
            last_path.unlink(missing_ok=True)
    return text


def main():
    if sys.argv[1:] == ["--filter"]:
        sys.stdout.write(clean_transcript(sys.stdin.read()))
        return 0

    signal.signal(signal.SIGTERM, interrupt)
    state, model, source, *capture = sys.argv[1:]
    try:
        sys.stdout.write(transcribe(Path(state), model, source))
    except KeyboardInterrupt:
        return 130
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"Dictation: {error}", file=sys.stderr)
        return 1
    finally:
        if capture:
            shutil.rmtree(capture[0])
    return 0


if __name__ == "__main__":
    sys.exit(main())
