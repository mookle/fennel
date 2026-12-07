# 0035 - Each checkout runs its own Compose stack

Status: Accepted

## Context

ADR-0033 makes Docker Compose the only environment. Tasks run in parallel, each in its own worktree, and each tests against a running stack. With one fixed project name, every checkout shared the same containers, volumes, network, images and host ports, so a restart in one broke the checks that ran in another. We wanted each worktree to test in isolation, with as little new project scaffolding as possible.

## Decision

`compose.yaml` sets no project name, so Compose names the project after the folder that holds the file. Each checkout, the main tree or a worktree, therefore has its own project.

Each published host port comes from a variable whose default applies only when the variable is unset. The main tree leaves the variables unset and keeps fixed ports. `scripts/approve.sh` writes a `.env` into each new worktree that sets them all empty, so Docker picks a free port for each. Every port stays on loopback.

Anything that depends on the checkout, such as a service URL, the network name or an image name, comes from the running project and not from a literal.

We rejected these alternatives:

- **A `.env` in each worktree with fixed port offsets.** It needs a scheme to allocate the offsets.
- **Ports that Docker picks in every checkout.** The main tree would lose its fixed ports.

## Consequences

- A new published port needs its own variable in `compose.yaml` and a matching line in the `.env` that `scripts/approve.sh` writes.
- In a worktree, a command on the host must ask `docker compose port` for an address. A default port there reaches the main tree's stack, or nothing.
- A worktree made without `scripts/approve.sh` has no `.env`, so it publishes the default ports and contends for them with the main tree.
- Two checkouts whose folders have the same name share one project.
- Each worktree builds its own images and starts with empty databases, so its first run is slower. We accept that cost.
- The volumes of a worktree outlive its folder. Run `docker compose down -v` in the worktree before you remove it.
