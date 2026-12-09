# System tests

This folder holds a Gherkin suite that behave runs against a running stack. Each run starts a Compose project of its own, runs the features in it, and removes the project with its volumes when it exits. ADR-0037 records why.

## What the run needs

Docker with the Compose plugin. The runner is a container on the run's network, built from `Dockerfile`, so the host needs no Python. `run.sh` mounts the Docker socket at `/var/run/docker.sock` into the runner, so the Docker daemon must listen there. By default, a rootless daemon listens elsewhere.

## Run the suite

Run every command from the repository root.

- The whole suite: `tests/system/run.sh`
- One feature: `tests/system/run.sh features/cart-api.feature`
- The scenarios with one tag: `tests/system/run.sh --tags=@007-outcome-2`
- The scenarios and their tags, without running a step: `tests/system/run.sh --dry-run`

`run.sh` passes every argument to behave, and a path is relative to this folder. It exits 0 when every scenario passes. It exits non-zero when a scenario fails or a step is undefined. A dry run still builds the images and starts the run's project. Its summary can count a feature as failed although no step ran and the exit status is 0.

## Check the suite's own code

`tests/system/check-code.sh` runs ruff's lint, ruff's format check and the support layer's tests with pytest, in the runner's image. It exits non-zero when any of the three fails.

## What a run does

1. `run.sh` builds the tree's images with `docker compose build`, and the runner's image from `Dockerfile`.
2. It starts the run's project from `compose.yaml` and the `compose.yaml` in this folder. The run's project uses the tree's images, and Docker picks each of its host ports, so it does not contend with the tree's own project or change its containers.
3. It runs behave in the runner, which reaches each service by its Compose service name and container port.
4. It removes the run's project, its volumes, and every container a scenario started with `docker run`, whether the run passed, failed or was interrupted.

## Layout

- `features/*.feature`: one feature for each capability. A scenario that ports a check of `tests/acceptance/` carries the tag `@<task>-outcome-<n>`.
- `features/steps/`: the step modules, one for each domain (cart, product, order, broker, stack), and `common.py`.
- `features/environment.py`: behave's hooks.
- `support/`: everything the steps call that is not a step, and its tests, `support/test_*.py`.
