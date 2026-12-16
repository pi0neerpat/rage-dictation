"""Run a dictation job on the host and clean up its VMShare files."""
import array
import concurrent.futures
import json
import math
import re
import shutil
import socket
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import uuid
import wave
from collections import deque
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


def run_job(hm_client, token, base, payload, cancelled=None):
    """hm_client.run_job backs off to 2 s polls; poll every 0.1 s so a finished job returns at once."""
    jid = hm_client.call(token, base + "/jobs", "POST", payload)["id"]
    try:
        while True:
            if cancelled and cancelled.is_set():
                raise InterruptedError
            job = hm_client.call(token, f"{base}/jobs/{jid}")
            if job["status"] in ("done", "failed", "cancelled"):
                return job
            time.sleep(0.1)
    except (KeyboardInterrupt, InterruptedError):
        hm_client.call(token, f"{base}/jobs/{jid}/cancel", "POST")
        raise


def transcribe_remote(model, source, *, sample_rate=None, cancelled=None):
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
        audio = ["-f", "f32le", "-ar", str(sample_rate), "-ac", "1", "-i", "pipe:0"] if sample_rate else ["-i", source]
        subprocess.run(["ffmpeg", "-loglevel", "error", *audio, "-ar", "16000", "-ac", "1", wav],
                       input=source if sample_rate else None, check=True)
        staged = share_dir / "models" / (model + ".bin")
        model_arg = str(staged) if staged.is_file() else model + ".bin"
        # Greedy decoding: ~same text as beam search here, noticeably faster on the host.
        argv = ["-m", model_arg, "-f", str(wav), "-otxt", "-nt", "-bs", "1", "-bo", "1", "-nf"]
        start = time.monotonic()
        job = run_job(hm_client, token, base, {"argv": argv}, cancelled)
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

    return text, elapsed


def transcribe_local(state, model, source, *, sample_rate=None, cancelled=None):
    model_path = Path(state) / "models" / (model + ".bin")
    if not model_path.is_file():
        raise RuntimeError(f"Local Whisper model is missing: {model_path}")
    with tempfile.TemporaryDirectory(prefix="dictate-") as temp:
        wav = Path(temp) / "recording.wav"
        if sample_rate:
            samples = array.array("f")
            samples.frombytes(source)
            if sample_rate != 16000:
                count = round(len(samples) * 16000 / sample_rate)
                samples = array.array("f", (
                    samples[min(int(position := index * sample_rate / 16000), len(samples) - 1)] * (1 - position % 1)
                    + samples[min(int(position) + 1, len(samples) - 1)] * (position % 1)
                    for index in range(count)))
            pcm = array.array("h", (int(max(-1, min(1, value)) * 32767) for value in samples))
            with wave.open(str(wav), "wb") as output:
                output.setnchannels(1)
                output.setsampwidth(2)
                output.setframerate(16000)
                output.writeframes(pcm.tobytes())
        else:
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(source), str(wav)],
                           check=True, capture_output=True)
        start = time.monotonic()
        cli = shutil.which("whisper-cli")
        if cli:
            command = [cli, "-m", str(model_path), "-f", str(wav), "-otxt", "-nt", "-bs", "1", "-bo", "1", "-nf"]
            for attempt in range(2):
                process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                try:
                    while True:
                        if cancelled and cancelled.is_set():
                            process.terminate()
                            process.wait()
                            raise InterruptedError
                        try:
                            status = process.wait(timeout=0.1)
                            break
                        except subprocess.TimeoutExpired:
                            continue
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait()
                if status == -signal.SIGABRT or status == 128 + signal.SIGABRT:
                    if attempt == 0:
                        command = [*command, "-ng"]
                        continue
                if status:
                    raise RuntimeError(f"whisper-cli exited with status {status}")
                break
            text = wav.with_suffix(".wav.txt").read_text(encoding="utf-8")
        else:
            server = shutil.which("whisper-server")
            if not server:
                raise RuntimeError("Install whisper.cpp or run ./install.sh")
            with socket.socket() as reservation:
                reservation.bind(("127.0.0.1", 0))
                port = reservation.getsockname()[1]
            command = [server, "--host", "127.0.0.1", "--port", str(port), "-m", str(model_path),
                       "-bs", "1", "-bo", "1", "-nf"]
            process = None
            try:
                for attempt in range(2):
                    process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    ready = False
                    for _ in range(100):
                        if cancelled and cancelled.is_set():
                            raise InterruptedError
                        status = process.poll()
                        if status is not None:
                            break
                        try:
                            urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=1).close()
                            ready = True
                            break
                        except OSError:
                            time.sleep(0.1)
                    if ready:
                        break
                    if status is None:
                        raise RuntimeError("whisper-server did not become ready")
                    if status in (-signal.SIGABRT, 128 + signal.SIGABRT) and attempt == 0:
                        command = [*command, "-ng"]
                        continue
                    raise RuntimeError("whisper-server failed to start")
                boundary = "----Dictate" + uuid.uuid4().hex
                body = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n"
                        "Content-Type: audio/wav\r\n\r\n").encode() + wav.read_bytes() + f"\r\n--{boundary}--\r\n".encode()
                request = urllib.request.Request(f"http://127.0.0.1:{port}/inference", data=body,
                                                 headers={"Content-Type": f"multipart/form-data; boundary={boundary}"})
                with urllib.request.urlopen(request, timeout=300) as response:
                    result = response.read().decode("utf-8")
                try:
                    text = json.loads(result).get("text", result)
                except json.JSONDecodeError:
                    text = result
            finally:
                if process and process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
        return clean_transcript(text), time.monotonic() - start


class Segmenter:
    def __init__(self, rate, submit):
        self.rate, self.submit = rate, submit
        self.floor, self.frame, self.start = -45, 0, 0
        self.speech = self.quiet_since = None
        self.recent = deque()

    def feed(self, frame, level, now):
        elapsed = (frame - self.frame) / self.rate
        self.frame = frame
        if level > -120:
            self.floor = min(level, self.floor + elapsed, -22)
        voiced = level > self.floor + 6
        if voiced:
            self.speech = self.speech or frame
            self.quiet_since = None
        elif self.speech and self.quiet_since is None:
            self.quiet_since = frame, now
        self.recent.append((frame, level, voiced))
        while self.recent[0][0] < frame - 2 * self.rate:
            self.recent.popleft()
        if self.quiet_since and frame - self.quiet_since[0] >= 0.4 * self.rate:
            # Leave a little silence at each end to preserve soft consonants.
            cut = self.quiet_since[0] + round(0.12 * self.rate)
            self.submit(self.start, cut, self.quiet_since[1])
            self.start = max(cut, frame - round(0.12 * self.rate))
            self.speech = self.quiet_since = None
        elif self.speech and not self.quiet_since and frame - self.speech >= 9 * self.rate:
            cut, _, _ = min(self.recent, key=lambda sample: sample[1])
            self.submit(self.start, cut, now)
            self.start = cut
            self.speech = next((pos for pos, _, loud in self.recent if loud and pos > cut), None)
            self.quiet_since = None
        elif not self.speech:
            self.start = max(self.start, frame - round(0.12 * self.rate))

    def flush(self, frame, now):
        if self.speech and frame > self.start:
            self.submit(self.start, frame, now)


def stream_audio(state, backend, model, waveform, lines, *, report=print):
    """Stream the recorder's frame-aligned levels and consume its growing raw PCM."""
    cancelled = threading.Event()
    pool = concurrent.futures.ThreadPoolExecutor(max_workers=1)
    lock = threading.Lock()
    errors = []
    segmenter = None
    index = 0

    def output(line):
        with lock:
            report(line)

    def submit(start, end, pause):
        nonlocal index
        index += 1

        def job(number):
            try:
                with waveform.open("rb") as audio:
                    audio.seek(start * 4)
                    samples = audio.read((end - start) * 4)
                if len(samples) != (end - start) * 4:
                    raise OSError("Incomplete PCM segment")
                if backend == "local":
                    text, elapsed = transcribe_local(state, model, samples, sample_rate=segmenter.rate, cancelled=cancelled)
                else:
                    text, elapsed = transcribe_remote(model, samples, sample_rate=segmenter.rate, cancelled=cancelled)
                output(f"SEGMENT\t{number}\t{(end - start) / segmenter.rate:.3f}\t"
                       f"{elapsed:.3f}\t{time.monotonic() - pause:.3f}\t{text}")
            except InterruptedError:
                pass
            except Exception:
                # HTTP and subprocess errors may contain service internals.
                errors.append(number)
                output(f"SEGMENT_ERROR\t{number}")

        pool.submit(job, index)

    try:
        for line in lines:
            line = line.rstrip("\n")
            if line.startswith("RATE "):
                segmenter = Segmenter(int(line.split()[1]), submit)
            elif line.startswith("lavfi.astats.Overall.RMS_level="):
                level, frame = line.split("@", 1)
                output(level.rstrip())
                if segmenter:
                    segmenter.feed(int(frame), float(level.split("=")[1].split()[0]), time.monotonic())
        if segmenter:
            segmenter.flush(waveform.stat().st_size // 4, time.monotonic())
        pool.shutdown()
    except KeyboardInterrupt:
        cancelled.set()
        pool.shutdown(cancel_futures=True)
        raise
    finally:
        pool.shutdown(cancel_futures=True)
    return not errors


def stream_capture(state, backend, model, capture, recorder):
    with (state / "mic.log").open("w") as log:
        process = subprocess.Popen(recorder, stdout=subprocess.PIPE, stderr=log, text=True, stdin=subprocess.DEVNULL)
        # CAPTURE_OPEN means the stop file can be written, including for an immediate release.
        print("CAPTURE_OPEN", flush=True)
        timed_out = threading.Event()

        def timeout():
            if not (capture / "ready").exists() and process.poll() is None:
                timed_out.set()
                (capture / "stop").touch()
                process.terminate()

        timer = threading.Timer(5, timeout)
        timer.start()
        try:
            ok = stream_audio(state, backend, model, capture / "mic.f32", process.stdout, report=lambda line: print(line, flush=True))
            if timed_out.is_set():
                print("CAPTURE_TIMEOUT", flush=True)
            return 0 if process.wait() == 0 and ok else 1
        finally:
            timer.cancel()
            timer.join()
            (capture / "stop").touch()
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def stream_check(state, backend, model, waveform):
    cuts = []
    continuous = Segmenter(100, lambda start, end, _: cuts.append((start, end)))
    for frame in range(1, 1001):
        continuous.feed(frame, -65 if frame < 10 else -40 if frame == 780 else -25, frame / 100)
    continuous.flush(1000, 10)
    assert len(cuts) == 2 and cuts[0][1] == 780 and cuts[1] == (780, 1000), cuts

    rate = 16000

    def realtime_levels():
        yield f"RATE {rate}"
        start = time.monotonic()
        frame = 0
        with waveform.open("rb") as audio:
            while chunk := audio.read(320 * 4):
                values = array.array("f", chunk)
                rms = math.sqrt(sum(value * value for value in values) / len(values))
                frame += len(values)
                time.sleep(max(0, start + frame / rate - time.monotonic()))
                yield f"lavfi.astats.Overall.RMS_level={20 * math.log10(rms) if rms else -120} @{frame}"

    return 0 if stream_audio(state, backend, model, waveform, realtime_levels(),
                             report=lambda line: print(line, flush=True) if line.startswith("SEGMENT") else None) else 1


def main():
    if sys.argv[1:] == ["--filter"]:
        sys.stdout.write(clean_transcript(sys.stdin.read()))
        return 0

    signal.signal(signal.SIGTERM, interrupt)
    if sys.argv[1] == "--stream-check":
        if len(sys.argv) == 4:
            return stream_check("", "remote", sys.argv[2], Path(sys.argv[3]))
        return stream_check(sys.argv[3], sys.argv[2], sys.argv[4], Path(sys.argv[5]))
    if sys.argv[1] == "--stream":
        state, backend, model, capture, *recorder = sys.argv[2:]
        try:
            return stream_capture(Path(state), backend, model, Path(capture), recorder)
        except KeyboardInterrupt:
            return 130
        finally:
            shutil.rmtree(capture)

    state, backend, model, source, *capture = sys.argv[1:]
    try:
        text, elapsed = transcribe_local(state, model, source) if backend == "local" else transcribe_remote(model, source)
        state = Path(state)
        state.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(mode="w", dir=state, prefix="last.", delete=False) as last:
            last_path = Path(last.name)
            try:
                last.write(f"{elapsed:.1f}\n")
                last.flush()
                last_path.replace(state / "last")
            finally:
                last_path.unlink(missing_ok=True)
        sys.stdout.write(text)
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
