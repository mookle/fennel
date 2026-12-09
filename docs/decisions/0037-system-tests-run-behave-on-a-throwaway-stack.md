# 0037 - System tests run in behave on a throwaway stack

Status: Accepted

## Context

The Bash acceptance tests in `tests/acceptance/` run against the stack of the checkout (ADR-0035). One run therefore shares queue state with the next, and with whatever else uses that stack.

We want a Gherkin suite for the checks that need the running system. Agents will write most of it, so a person must be able to read it with ease. The suite tests every service through its interfaces, so it should not depend on the language of any one of them.

## Decision

The suite lives in `tests/system/`, and behave, a Python framework, runs it.

Each run starts one Compose project of its own, runs every feature in it, and removes it with its volumes. Features within a run share that stack. No feature may depend on state that another leaves behind, and we judge that by reading the code.

The runner is a container on the network of that project. It reaches each service by its Compose service name and container port, as a peer service does. The host needs only Docker with the Compose plugin.

We rejected these alternatives:

- **godog.** The stack already holds a Go service, but that is not reason enough for a suite that should be independent of the services. godog is noticeably more verbose than behave and needs more explicit boilerplate.
- **One stack for each feature.** It would prove that no feature relies on another's state. That proof is not worth about 30 to 60 seconds for each feature on each run.
- **The stack of the checkout.** Runs would still share queue state.
- **A runner on the host.** The host would need more than Docker, and the runner would not reach the services as a peer does.

## Consequences

- Python gives up the type safety that godog has. Some errors that the Go compiler would catch appear only when the suite runs. We accept this while a run does not take much more than three minutes.
- A feature that relies on another's state can pass, because nothing in the run detects it.
- A move to one stack for each feature changes only `tests/system/run.sh`, which alone names the project, its network and the images.
- The runner mounts the Docker socket, so that scenarios can start, stop and inspect containers. Code in the suite therefore has control of the Docker daemon on the host.
