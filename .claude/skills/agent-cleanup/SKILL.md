---
name: agent-cleanup
description: Standing rule for every agent and coordinator in this repo. Use when an agent, subagent or worktree finishes or goes idle (reporting, waiting on CI, handing back, being removed), before spawning agents that build or test, when briefing a subagent, and when the Mac is slow. Covers shutting down iOS simulators, stopping the Docker stack, stopping leftover xcodebuild, swift and pytest processes, and how many heavy jobs may run at once.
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

## While working

- **One heavy job at a time per agent:** one of a simulator test run, `make ios-build`, `swift test` or the backend
  tests. Never two in parallel.
- **Simulators are the most expensive thing here.** Boot one only for a test that needs it, and use
  `-only-testing` to run the tests you changed. The cap (`IOS_SIM_CAP`, default 2) limits how many are booted across
  worktrees; don't raise it.
- **A coordinator running several agents** lets at most two use a simulator at once, and gives measurement work
  (timings, performance tests) a quiet machine or a real device: numbers taken under load are meaningless.
- **Waiting on CI is not a reason to keep anything running.** Shut the simulator down and stop the stack first.

## Before reporting or handing back

1. Run `make cleanup` in your worktree.
2. Check `ps` for leftover processes you started, and stop them.
3. Check with `xcrun simctl list devices booted` and `docker ps` that nothing of yours is still up.
4. Say in the report that you cleaned up, and name anything you had to leave running and why.

A coordinator checks the same two commands after each agent reports, and again before it ends its own turn.
