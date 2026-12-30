"""The one "heavy" slot on this Mac, shared by every agent and worktree of this repo.

Only one agent at a time may run a heavy job: a simulator test run, an Xcode build, `swift test`
or the backend test suite. See the agent-cleanup skill.

    python3 scripts/heavy_slot.py acquire <agent-name>   # waits until the slot is free, then takes it
    python3 scripts/heavy_slot.py release <agent-name>   # gives it back; run it as soon as the job ends
    python3 scripts/heavy_slot.py status                 # who holds it

A slot held for more than 45 minutes is treated as abandoned and may be taken over.
`acquire` gives up (exit 1) after 40 minutes of waiting.
"""

import json
import os
import sys
import time
from pathlib import Path

LOCK = Path.home() / ".cache" / "trackr-agents" / "heavy.lock"
STALE_SECONDS = 45 * 60
WAIT_SECONDS = 40 * 60
POLL_SECONDS = 20


def holder() -> dict[str, object] | None:
    """Who holds the slot, or None when it is free."""
    try:
        text = LOCK.read_text()
    except FileNotFoundError:
        return None
    try:
        held = json.loads(text)
    except json.JSONDecodeError:
        # Another agent is writing it this instant: held, as of now.
        return {"name": "unknown", "since": time.time()}
    return {"name": str(held["name"]), "since": float(held["since"])}


def try_take(name: str) -> bool:
    LOCK.parent.mkdir(parents=True, exist_ok=True)
    try:
        fd = os.open(LOCK, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
    except FileExistsError:
        return False
    with os.fdopen(fd, "w") as f:
        json.dump({"name": name, "since": time.time()}, f)
    return True


def acquire(name: str) -> int:
    deadline = time.time() + WAIT_SECONDS
    while True:
        if try_take(name):
            print(f"heavy slot: taken by {name}")
            return 0
        held = holder()
        if held is None:
            continue
        if held["name"] == name:
            print(f"heavy slot: {name} already holds it")
            return 0
        if time.time() - float(str(held["since"])) > STALE_SECONDS:
            print(
                f"heavy slot: taking over from {held['name']} (held for over 45 minutes)"
            )
            LOCK.unlink(missing_ok=True)
            continue
        if time.time() > deadline:
            print(
                f"heavy slot: still held by {held['name']} after 40 minutes of waiting",
                file=sys.stderr,
            )
            return 1
        time.sleep(POLL_SECONDS)


def release(name: str) -> int:
    held = holder()
    if held is None:
        print("heavy slot: already free")
        return 0
    if held["name"] != name:
        print(
            f"heavy slot: held by {held['name']}, not {name}; left alone",
            file=sys.stderr,
        )
        return 1
    LOCK.unlink(missing_ok=True)
    print(f"heavy slot: released by {name}")
    return 0


def main(argv: list[str]) -> int:
    if argv == ["status"]:
        held = holder()
        if held is None:
            print("heavy slot: free")
        else:
            print(
                f"heavy slot: {held['name']}, for {int(time.time() - float(str(held['since'])))} s"
            )
        return 0
    if len(argv) == 2 and argv[0] == "acquire":
        return acquire(argv[1])
    if len(argv) == 2 and argv[0] == "release":
        return release(argv[1])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
