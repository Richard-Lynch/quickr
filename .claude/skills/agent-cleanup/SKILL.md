---
name: agent-cleanup
description: Standing rule for every agent and coordinator in this repo. Use when an agent, subagent or worktree finishes or goes idle (reporting, waiting on CI, handing back, being removed), before spawning agents that build or test, when briefing a subagent, and when the Mac is slow. Covers shutting down iOS simulators, stopping the Docker stack, stopping leftover xcodebuild, swift and pytest processes, and the owner's limits: at most three agent teams and one heavy job (simulator, build, large test run) at a time on the whole Mac.
---

# Clean up what you started, as soon as you stop using it

Simulators, containers and build processes left running slow the owner's Mac for every other session. On 2026-12-30
two agents' simulators and builds took the load average over 500.

**The rule:** whenever an agent or a worktree finishes or frees up, everything it started is stopped before it reports.
"Frees up" includes ending a turn to wait on CI, a review or the owner. This applies to the coordinator and to every
subagent, and a coordinator's brief to a subagent must say so.

## What to stop, and how

Run these from the worktree that started the thing. Stop only what your own session or agent started.

| What                         | Command                                                                                   | Notes                                                                                                                                                                                                       |
| ---------------------------- | ----------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| This worktree's simulator    | `make cleanup` (or `ios/scripts/sim-clone.sh --delete`)                                   | Shuts the worktree's clone down and deletes it. It's recreated on the next test run                                                                                                                         |
| The Docker stack             | `make cleanup` (or `make down`)                                                           | All worktrees share one stack (one compose project, fixed ports). `make cleanup` stops it only from the worktree that started it. If yours started it and another agent still needs it, leave it and say so |
| Build and test processes     | `ps -axo pid,etime,command \| grep -E "xcodebuild\|test.sh\|swift-(build\|test)\|pytest"` | Stop the ones your shells started, by pid. `xcodebuild` sometimes stays alive after its tests have finished                                                                                                 |
| Background commands, servers | TaskStop, or the pid                                                                      | Dev servers, watchers and polling loops                                                                                                                                                                     |
| A finished agent's worktree  | `git worktree remove <path>` once its report is in                                        | Check it has no unpushed commits first. Run `make cleanup` in it before removing it, or its simulator is orphaned                                                                                           |

`make cleanup` is safe to run at any time and when nothing is running. It never touches another worktree's simulator.

## While working: the owner's limits

Set by the owner on 2026-12-30. They hold for every session working in this repo.

- **At most three agent teams at once.** A team is one stream of work: an implementer with its reviewer. A coordinator
  launches the next stream only when one has finished and cleaned up.
- **One heavy slot for the whole Mac.** A heavy job is anything that loads the machine: a simulator test run, an Xcode
  build (`make ios-build`, `make ios-check-ci`), `swift test`, the backend test suite, a Docker image build. Only one
  runs at a time, across all agents and worktrees. Take the slot before the job and give it back the moment it ends:

  ```bash
  python3 scripts/heavy_slot.py acquire <agent-name>   # waits until the slot is free
  # ... the one heavy job ...
  python3 scripts/heavy_slot.py release <agent-name>
  ```

  `acquire` waits up to 40 minutes. A slot held for over 45 minutes counts as abandoned and can be taken over, so
  don't hold it across several jobs or while waiting on CI. `python3 scripts/heavy_slot.py status` shows who has it.

- **Never more than one simulator booted, and it uses the heavy slot.** A booted simulator is a heavy job for as long
  as it is booted, not only while a test runs.
- **By default, agents boot no simulator and build no app locally** (owner's decision, 30 Dec 2026). Small runs are
  fine: one Swift suite, one test file. Pull requests merge on CI's checks plus review. Simulator UI tests and proof
  shots are done in one pass before a release, on a quiet machine, by one agent the coordinator names.
- **Prefer CI for the heavy checks.** CI already runs the builds and test plans on every push. Locally, run the
  smallest thing that proves the change: `-only-testing` for the tests you changed, one package's tests, one file.
- **Measurement work** (timings, performance tests) needs a quiet machine or a real device: numbers taken under load
  are meaningless.
- **Waiting on CI is not a reason to keep anything running.** Shut the simulator down, stop the stack and release
  the slot first.

## Before reporting or handing back

1. Run `make cleanup` in your worktree, and release the heavy slot if you hold it.
2. Check `ps` for leftover processes you started, and stop them.
3. Check with `xcrun simctl list devices booted` and `docker ps` that nothing of yours is still up.
4. Say in the report that you cleaned up, and name anything you had to leave running and why.

A coordinator checks the same two commands after each agent reports, and again before it ends its own turn.
