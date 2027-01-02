#!/usr/bin/env python3
"""Speak through boom, record the default microphone, and check local ASR."""
import re, argparse, array, http.client, json, os, pathlib, selectors, shutil
import subprocess, sys, threading, time, unicodedata, uuid

def server(path, key, audio=None):
    c = http.client.HTTPConnection("127.0.0.1", 8765, timeout=35)
    try:
        headers = {"Authorization": "Bearer " + key, "Content-Type":"application/octet-stream"}
        c.request("GET" if audio is None else "POST", path, audio, headers)
        response = c.getresponse()
        if response.status != 200:
            raise RuntimeError("Local ASR returned HTTP " + str(response.status))
        return json.load(response)
    finally:
        c.close()

def tokens(text):
    text = unicodedata.normalize("NFC",text).casefold().replace("’","'").replace("'","")
    # Split Han characters individually, preserving whole English words and numbers.
    text = re.sub(r"([\u3400-\u4dbf\u4e00-\u9fff\U00020000-\U000323af])",r" \1 ",text)
    return re.findall(r"[^\W_]+",text)

def includes_words(expected, heard):
    wanted = tokens(expected)
    stream = iter(tokens(heard))
    return bool(wanted) and all(word in stream for word in wanted)

def boom(*args):
    b = shutil.which("boom") or str(pathlib.Path.home()/".local/bin/boom")
    result = subprocess.run([b, *args], text=True, capture_output=True, timeout=10)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "boom failed")
    return result.stdout

def status():
    return json.loads(boom("--status", "--json"))

def record(args):
    session = "verify-" + uuid.uuid4().hex[:12]
    helper = pathlib.Path(__file__).with_name("mic.swift")
    p = subprocess.Popen(["/usr/bin/swift", "-suppress-warnings", str(helper)] + (["--mini"] if args.mini else []),
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
    audio = bytearray()
    def drain():
        while chunk := p.stdout.read(8192):
            audio.extend(chunk)
    reader = threading.Thread(target=drain, daemon=True)
    reader.start()
    try:
        with selectors.DefaultSelector() as sel:
            sel.register(p.stderr, selectors.EVENT_READ)
            deadline = time.monotonic() + 20
            while True:
                if not sel.select(max(0, deadline-time.monotonic())):
                    raise RuntimeError("Microphone startup timed out")
                line = p.stderr.readline()
                if not line:
                    raise RuntimeError("Microphone could not start")
                if line.strip() == b"READY":
                    break
                print(line.decode(errors="replace").strip(), file=sys.stderr)
        time.sleep(1.05)
        del audio[:len(audio)//2*2]
        if args.listen:
            print("READY — trigger playback now", file=sys.stderr, flush=True)
            time.sleep(args.listen)
        else:
            command = ["--session",session,"--from","Voice Check","--tts",args.engine]
            if args.voice:
                command.extend(["--tone",args.voice])
            boom(*command, "--", args.text)
            seen = False
            deadline = time.monotonic() + 25
            while time.monotonic() < deadline:
                speakers = status().get("speakers", [])
                if any(s.get("session")==session for s in speakers):
                    seen = True
                elif seen:
                    break
                elif time.monotonic() > deadline - 22:
                    raise RuntimeError("Test session never appeared in boom status")
                time.sleep(.12)
            else:
                boom("--stop","--session",session)
                raise RuntimeError("Playback exceeded 25 seconds")
            time.sleep(.85)
    finally:
        p.stdin.close()
        try:
            p.wait(timeout=3)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
        reader.join(timeout=2)
    if p.returncode or reader.is_alive():
        raise RuntimeError("Recording failed")
    return bytes(audio)

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("text", help="Short plain sentence to speak, or expected words for --listen")
    ap.add_argument("--mini",action="store_true",help="Route playback to Mac mini speaker with X6-C mic")
    ap.add_argument("--voice",help="Voice for the chosen engine")
    ap.add_argument("--engine", choices=["say","deepseek"],default="say")
    ap.add_argument("--listen",type=int,choices=range(2,31),metavar="SECONDS",
                    help="Record only. Trigger the app or CLI separately after READY")
    ap.add_argument("--expect",help="Explicit expected transcript when different from input")
    ap.add_argument("--strict",action="store_true",help="Require an exact transcript including punctuation")
    args = ap.parse_args()
    expected = args.text if args.expect is None else args.expect
    if not tokens(expected) or not args.text.strip() or (not args.listen and len(args.text)>250):
        ap.error("Use a short, nonempty spoken phrase (up to 250 input characters)")
    key = os.getenv("MLX_ASR_API_KEY") or (pathlib.Path.home()/"WorkSpace/Sonic-Main/mlx-qwen3-asr/local-key.txt").read_text().strip()
    server("/v1/models",key)
    if not args.listen:
        state = status()
        if state.get("muted") or state.get("speakers"):
            raise RuntimeError("Sonic Boom is muted or busy")
    log = pathlib.Path(os.getenv("SONIC_BOOM_HOME",pathlib.Path.home()/".sonic-boom"))/"logs/speech.log"
    before = log.stat() if not args.listen and log.exists() else None
    audio = record(args)
    result = None
    if not args.listen and log.exists():
        with log.open("rb") as f:
            if before and before.st_ino == log.stat().st_ino and log.stat().st_size >= before.st_size:
                f.seek(before.st_size)
            rows = [dict(item.split("=",1) for item in line.split() if "=" in item)
                    for line in f.read().decode(errors="replace").splitlines()]
            if len(rows)==1 and rows[0].get("engine")==args.engine:
                result = rows[0].get("result")
    peak = max(map(abs,array.array("h",audio)),default=0)
    if peak < 50:
        raise RuntimeError("Microphone signal absent or too quiet")
    # Use digital gain on the captured clip only, without changing system volume.
    if peak < 16000:
        gain = min(16000/peak, 160)
        audio = array.array("h", (int(x*gain) for x in array.array("h",audio))).tobytes()
    heard = server("/v1/audio/transcriptions/pcm", key, audio)["text"].strip()
    exact = expected == heard
    match = tokens(expected) == tokens(heard)
    contained = includes_words(expected,heard)
    passed = (exact if args.strict else contained) and (bool(args.listen) or result=="spoken")
    print(json.dumps(dict(expected=expected, transcript=heard, exact=exact, normalized_match=match, all_words_in_order=contained,
                          passed=passed, engine=None if args.listen else args.engine, playback_result=result, recorded_seconds=round(len(audio)/32000,2), peak=peak),ensure_ascii=False))
    return 0 if passed else 1

if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError, http.client.HTTPException) as exc:
        print("Verification unavailable:",exc,file=sys.stderr)
        sys.exit(2)
