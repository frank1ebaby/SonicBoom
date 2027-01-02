"""Interactive verification checkpoints for verify.py. UI actions belong to Computer Use."""
import json
import os
import subprocess as sp
import sys
import time
from pathlib import Path

EN = "The blue train will arrive at the station in five minutes."
ZH = "春天来了，花园里的花都开了。"
SPEECH = Path(__file__).resolve().parents[2]/"verify-boom-speech/references/verify.py"

def check(ok, reason):
    if not ok:
        raise ValueError(reason)

def drive(proc, binary, home, proof, baseline, cli, status, capture, log, deepseek):
    speechlog = home/"logs/speech.log"
    def lines():
        return speechlog.read_text().splitlines() if speechlog.exists() else []

    # Resolve boom only to this temporary build. The listener never needs provider keys.
    link = home.parent/"boom"
    link.symlink_to(binary)
    env = dict(PATH=str(link.parent)+":/usr/bin:/bin:/usr/sbin:/sbin",
               HOME=str(Path.home()), USER=os.environ["USER"], SONIC_BOOM_HOME=str(home),
               SONIC_BOOM_NO_UPDATE_CHECK="1")
    def audio(source, phrase, engine):
        before = lines()
        args = ["--listen","18"] if source=="window" else ["--engine",engine,"--voice","stella" if engine=="deepseek" else "Samantha"]
        print("Listening for",phrase,flush=True)
        # Inherit stderr for the READY cue. Don't retain unrelated background speech.
        result = sp.run([sys.executable,str(SPEECH),"--mini",*args,phrase],
                        env=env,text=True,stdout=sp.PIPE,timeout=90)
        report = json.loads(result.stdout) if result.stdout.strip() else {}
        if not report.get("exact"):
            report.pop("transcript",None)
        rows = lines()[len(before):]
        log(audio=source,engine=engine,exit=result.returncode,comparison=report,playback=rows)
        print(report,rows,flush=True)
        check(result.returncode==0 and report.get("passed"),"No verified transcript")
        check(len(rows)==1 and f"engine={engine}" in rows[0].split() and "result=spoken" in rows[0].split(),
              "Missing, overlapping, interrupted or fallback playback")
    steps = ["draft","listen","cli","muted","unmuted","compact","expanded","session","cleared","start","stopped","core"]
    print("LIVE PID",proc.pid,"Expected window phrase:",EN,flush=True)
    index = 0
    attempts = 0
    changed = False
    stopped_at = None
    while proc.poll() is None:
        expected = steps[index] if index<len(steps) else "change <action and result> / finish"
        line = input(f"Next: {expected} | snap <note> | abort > ").strip()
        if line=="abort":
            raise RuntimeError("Live verification aborted")
        if not line:
            continue
        attempts += 1
        name = f"live-{attempts:02}"
        state = status()
        log(checkpoint=line,state=state)
        try:
            if line.startswith("snap "):
                capture(name+"-observation",[])
                continue
            if index==len(steps):
                if line.startswith("change ") and line[7:].strip():
                    capture(name+"-change",[])
                    changed=True
                    continue
                check(line=="finish" and changed,"Record the iteration action, expected and observed result first")
                check(not state["speakers"] and not state["muted"] and not state["mutedSessions"],"Leave the app idle and unmuted")
                log(completed="core and agent-confirmed iteration")
                return
            check(line==expected,"Follow the current checkpoint")
            if line=="draft":
                capture(name+"-draft",[EN,"Speak"])
                check(state["engine"]=="say","Select macOS built-in voice")
            elif line=="listen":
                check(not state["speakers"] and not state["muted"] and state["engine"]=="say","Need idle local engine")
                audio("window",EN,"say")
                capture(name+"-spoken",["Engine Ready."])
            elif line=="cli":
                audio("cli",ZH if deepseek else "The garden gate is open.","deepseek" if deepseek else "say")
                capture(name+"-cli",["Engine Ready."])
            elif line in ("muted","unmuted"):
                muted = line=="muted"
                check(state["muted"] is muted,"Mute switch and CLI disagree")
                capture(name+"-"+line,["Muted." if muted else "Engine Ready."])
                if muted:
                    cli("--tts","say","This should stay silent.",code=3)
                    check(not status()["speakers"],"Muted app started speaking")
            elif line in ("compact","expanded"):
                small = line=="compact"
                view = capture(name+"-"+line,["Expand" if small else "Compact and Pin","Text to speak","Speak"])
                check((view["layer"]>baseline["layer"])==small,"Unexpected window layer")
                check(json.loads((home/"settings.json").read_text())["compact"] is small,"Saved layout disagrees")
                for axis in ("Width","Height"):
                    old,now=baseline["bounds"][axis],view["bounds"][axis]
                    check((now<old) if small else (now==old),"Unexpected "+axis)
            elif line=="session":
                cli("--mute","--session","qa-one")
                time.sleep(.5)
                capture(name+"-session",["1 session muted","Unmute All"])
                check(status()["mutedSessions"]==1 and (home/"muted/qa-one").is_file(),"Missing mute marker")
                cli("--session","qa-one","This should stay silent.",code=3)
            elif line=="cleared":
                check(state["mutedSessions"]==0 and not (home/"muted/qa-one").exists(),"Click Unmute All")
                capture(name+"-cleared",["Engine Ready."])
            elif line=="start":
                stopped_at=len(lines())
                cli("--tts","say","--session","qa-stop","--from","Voice Check",
                    "This is the stop button test. Please stop this message before it finishes. "
                    "The next train will arrive at the station in five minutes. "*2)
                time.sleep(.45)
                check(any(s.get("session")=="qa-stop" for s in status()["speakers"]),"Playback did not start")
                capture(name+"-speaking",["Stop speaking"])
            elif line=="stopped":
                rows=lines()[stopped_at:]
                log(stop_playback=rows)
                if not state["speakers"] and not any("result=interrupted" in r for r in rows):
                    index-=1
                    raise ValueError("Missed Stop. Repeat start.")
                check(not state["speakers"] and any("result=interrupted" in r for r in rows),"Click Stop speaking")
                capture(name+"-interrupted",["Engine Ready."])
            elif line=="core":
                check(not state["muted"] and not state["speakers"] and not state["mutedSessions"],"Restore ready state")
                capture(name+"-core",["Engine Ready.","Compact and Pin"])
                print("Core confirmed. Exercise this iteration with Computer Use now.")
            log(passed_checkpoint=line)
            index+=1
        except (ValueError, RuntimeError, sp.TimeoutExpired) as err:
            log(blocked=line,reason=str(err))
            print("Blocked:",err,"Retry this step or abort.",flush=True)
    raise RuntimeError("App exited before completion")
