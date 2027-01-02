# Change-specific verification

Prove the behavior introduced or fixed by the current iteration on the same build that passed the core checks.

## Sub-features

- Reproduce the changed journey and one nearby failure or recovery case.
- Verify observable results and preserve evidence.

## How to get to it (user POV)

Start from the normal window, menu, shortcut or CLI entry point for the change. Cover each affected route. Include keyboard and pointer paths where behavior differs.

## Driving it with Computer Use and the live runner

Preconditions: the live session has confirmed core. Read the task and diff again. State the expected result before taking the action.

1. Send `snap` followed by a short description of the starting state. Use Computer Use to exercise the affected controls, including the original reproduction steps for a fix. Check screen layout, visible feedback and expected persisted state or other side effects. Exercise a nearby case such as cancel, retry or returning to the previous view.
2. For a CLI change, use the launch event's home as SONIC_BOOM_HOME and the absolute launch executable with --cli. Check the same window with Computer Use and record output and exit status. Never run upgrade or install commands against the user's machine as a substitute for isolated packaging tests.
3. For changed speech, prepare a new phrase and start the sibling speech skill's --mini --listen check in a separate process. After READY, trigger playback through the affected path. Check the actual transcript and the new row in the run's home/logs/speech.log. Reject unplanned fallback. Preserve the comparison without ambient conversation. Check the UI as well.
4. For an iteration that only affects tooling, exercise the new tool directly and use the real app to verify it observes the intended state. For documentation-only changes follow the documented user journey.
5. Record a successful case by sending `change` followed by the action, expected result and observation. Repeat for other affected paths. These notes are the agent's assessment. If anything required failed, record why and send `abort`. When satisfied, leave the app idle and unmuted, send `finish`, verify exit 0 and inspect the evidence.

## Gotchas

- A change report is mandatory. Do not use a generic success note. Distinguish a tool limitation from an app regression and report anything skipped.
- For release packaging, test the actual candidate as well. Capture its version and installation or update result separately. A temporary source build proves only the source behavior.
