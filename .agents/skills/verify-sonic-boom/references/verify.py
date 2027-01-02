#!/usr/bin/env python3
"""Build a disposable Sonic Boom, drive public controls and retain evidence."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
WINDOW = HERE / "window.swift"

def require(value, why):
    if not value:
        raise RuntimeError(why)

def run(mode, work, proof, deepseek=False):
    events = proof / "events.jsonl"
    def log(**fields):
        with events.open("a") as f:
            print(json.dumps(fields, ensure_ascii=False), file=f)

    def command(*argv, code=0, stdin=None, timeout=15, env=None):
        result = sp.run(list(map(str,argv)), input=stdin or "", text=True,
                        capture_output=True, timeout=timeout, env=env)
        log(command=result.args, stdin=stdin, stdout=result.stdout, stderr=result.stderr, exit=result.returncode)
        require(result.returncode == code, f"{argv[0]} returned {result.returncode}, expected {code}: {result.stderr}")
        return result.stdout

    # The repository build replaces its output bundle. Run it in a private copy.
    shutil.copytree(ROOT/"app",work/"app")
    (work/"scripts").mkdir()
    build = shutil.copy2(ROOT/"scripts/build.sh",work/"scripts")
    command(build, timeout=240)
    binary = work/"build/Sonic Boom.app/Contents/MacOS/SonicBoom"
    version = plistlib.loads((work/"app/Info.plist").read_bytes())
    home = work/"home"
    home.mkdir(mode=0o700)
    env = dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(Path.home()), USER=os.environ["USER"],
               ZDOTDIR=str(work), SONIC_BOOM_HOME=str(home), SONIC_BOOM_NO_UPDATE_CHECK="1")
    if deepseek:
        require(mode=="live" and os.getenv("DEEPSEEK_API_KEY"),"Live DeepSeek needs DEEPSEEK_API_KEY")
        env["DEEPSEEK_API_KEY"]=os.environ["DEEPSEEK_API_KEY"]
    def cli(*argv, **kw):
        return command(binary,"--cli",*argv,env=env,**kw)
    def status():
        return json.loads(cli("--status","--json"))
    def capture(name, labels):
        view = json.loads(command(WINDOW,pid))
        (proof/f"{name}.json").write_text(json.dumps(view,indent=2,ensure_ascii=False))
        command("/usr/sbin/screencapture","-x","-o","-l",view["id"],proof/f"{name}.png")
        require(set(labels).issubset(view["labels"]),f"Missing controls in {name}: {labels}")
        return view

    def doctor():
        deadline = time.monotonic()+20
        sock = home/"boom.sock"
        while time.monotonic()<deadline and proc.poll() is None:
            if sock.is_socket() and status().get("running"):
                break
            time.sleep(.2)
        else:
            raise RuntimeError("No ready status on isolated socket")
        sockets = command("/usr/sbin/lsof","-nP","-a","-p",pid,"-U","-Fn")
        require("n"+str(sock) in sockets.splitlines(),"Socket is not owned by the child")
        actual = cli("--version").strip()
        require(actual=="Sonic Boom "+version["CFBundleShortVersionString"],"Wrong build version")
        state = status()
        require(state["running"] and state["engine"]=="say" and not state["muted"] and
                state["mutedSessions"]==0 and state["speakers"]==[], "Unexpected profile")
        time.sleep(.5)
        view = capture("doctor",["Text to speak","Speak","Engine Ready.","Compact and Pin"])
        log(doctor="ready",pid=pid,home=str(home),version=actual,build=version["CFBundleVersion"])
        return view

    def compact():
        for small, button, expected in [(True,"Compact and Pin","Expand"),(False,"Expand","Compact and Pin")]:
            command(WINDOW,pid,button)
            time.sleep(.65)
            name = "compact" if small else "expanded"
            view = capture(name,["Text to speak","Speak",expected])
            require(button not in view["labels"],"Previous button still present")
            require((view["layer"] > baseline["layer"]) == small,"Unexpected window level")
            for dimension in ("Width","Height"):
                now = view["bounds"][dimension]
                before = baseline["bounds"][dimension]
                require((now < before) if small else (now == before),"Unexpected "+dimension)
            persisted = json.loads((home/"settings.json").read_text())["compact"]
            log(step=name,stored_compact=persisted)
            require(persisted is small,"Preference did not persist")
            wanted = "compact: yes (pinned on top)" if small else "compact: no"
            require(wanted in cli("--status").splitlines(),"CLI disagrees with window")

    def sessions():
        for reset in ("cli","window"):
            cli("--mute","--session","QA-One")
            marker = home/"muted/qa-one"
            time.sleep(.45)
            capture("muted-"+reset,["1 session muted","Unmute All"])
            state = status()
            log(step=reset,marker=marker.is_file())
            require(marker.is_file() and state["mutedSessions"]==1 and not state["muted"],"Incorrect session mute")
            cli("--session","qa-one","This should stay silent.",code=3)
            require(not status()["speakers"],"Muted session started")
            if reset=="cli":
                cli("--unmute","--session","QA-One")
            else:
                command(WINDOW,pid,"Unmute All")
            time.sleep(.45)
            view = capture("unmuted-"+reset,["Engine Ready."])
            log(step=reset,marker_after=marker.exists())
            require(not marker.exists() and status()["mutedSessions"]==0 and
                    "Unmute All" not in view["labels"],"Session remained muted")

    def engines():
        table = cli("--engines")
        records = json.loads(cli("--engines","--json"))["engines"]
        require([row["id"] for row in records]==["doubao","cloud","deepseek","elevenlabs","say"],"Engine list changed")
        require([line.split(None,1) for line in table.splitlines()]==[[r["id"],r["name"]] for r in records],"Engine lists differ")

    def preview():
        def files():
            return {str(p.relative_to(home)):p.read_bytes() for p in home.rglob("*") if p.is_file()}
        phrase = "✅ **Build complete.** See [results](https://example.com)."
        for use_pipe in (False,True):
            before = files()
            result = cli("--dry-run","--tts","say",*([] if use_pipe else [phrase]),stdin=phrase if use_pipe else None)
            require("text:   Build complete. See results." in result.splitlines(),"Unexpected normalization")
            time.sleep(.3)
            unchanged = before == files()
            log(step="preview",files_unchanged=unchanged)
            require(unchanged and not status()["speakers"],"Preview changed files or started speech")

    with (proof/"app.log").open("w") as out:
        proc = sp.Popen([str(binary)],env=env,stdin=sp.DEVNULL,stdout=out,stderr=out,start_new_session=True)
        pid = proc.pid
        try:
            log(mode=mode,launch=str(binary),pid=pid,home=str(home))
            baseline = doctor()
            print("doctor passed",flush=True)
            if mode=="live":
                sys.dont_write_bytecode=True
                from live import drive
                drive(proc,binary,home,proof,baseline,cli,status,capture,log,deepseek)
            for task in (compact,sessions,engines,preview):
                if mode in (task.__name__,"all"):
                    log(feature=task.__name__)
                    task()
                    print(task.__name__+" passed",flush=True)
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(5)
                except sp.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            log(cleaned_pid=pid,exit=proc.returncode)

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode",choices=["live","doctor","compact","sessions","engines","preview","all"])
    parser.add_argument("--deepseek",action="store_true",help="Use authorized, billed Mandarin DeepSeek for the live CLI check")
    args=parser.parse_args()
    mode=args.mode
    if args.deepseek and (mode!="live" or not os.getenv("DEEPSEEK_API_KEY")):
        parser.error("--deepseek needs live mode and DEEPSEEK_API_KEY")
    parent=ROOT/".archive/verification"
    parent.mkdir(parents=True,exist_ok=True)
    proof=Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-")+mode+"-",dir=parent))
    print("Evidence",proof,flush=True)
    def interrupted(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM,interrupted)
    with tempfile.TemporaryDirectory(prefix="sbqa.",dir="/tmp") as tmp:
        run(mode,Path(tmp),proof,args.deepseek)
    require(not Path(tmp).exists() and (proof/"doctor.png").stat().st_size>0,"Cleanup check failed")
    (proof/("LIVE_PASS" if mode=="live" else "PASS")).write_text(mode+"\n")
    print("Cleanup complete. Evidence retained.",flush=True)
