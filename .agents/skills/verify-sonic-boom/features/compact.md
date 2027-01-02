# Compact and Pin

Keep the speech box above other windows, then restore the full interface.

## Sub-features
- `pin` shrinks and floats the window.
- `expand` restores the original window.

## How to get to it (user POV)
- Click Compact and Pin in the full window and Expand in the compact window.

## Driving it with verify.py
Preconditions: doctor shows the full window in a fresh profile.

- **Launch** with `.agents/skills/verify-sonic-boom/references/verify.py compact`.
- **Pin** by pressing Compact and Pin. Compare doctor.png with compact.png. Both dimensions decrease, the window layer rises and Expand appears beside Speak. The compact preference is true and `boom --status` says yes (pinned on top).
- **Expand** by pressing Expand. Check expanded.png and expanded.json for the original dimensions, normal layer and Compact and Pin button. The saved preference is false and CLI status says no.

## Gotchas
- Window size alone cannot prove pinning. Compare the window layer before and after the press. Plain status includes compact mode, JSON status does not.
