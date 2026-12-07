# Acceptance tests

This folder holds a stand-in for a real acceptance suite, so the agent team pipeline has something to run. While the test-engineer role is deferred, the engineer writes here.

## Conventions

- One file per task, named after the behaviour it covers, for example `list-skus.test.sh`. Files from earlier tasks keep their task-number names.
- A test file is a Bash script that exits 0 when every check in it passes, and non-zero otherwise.
- Write one check per Outcome line in the task's `plan.md` that crosses services or needs the running stack. Print the line it covers before you run it.
- Test through public interfaces only: an HTTP endpoint, a command's output, or a file a command produces.
- A test finds everything that depends on the tree at run time, and never hardcodes it. Each tree, the main tree or a task's worktree, runs its own Compose project, named after its folder, and a worktree publishes on host ports that Docker picks (`compose.yaml`). A hardcoded name or port would point a test at another tree's stack, or at nothing. A test file defines each helper it needs in the same way as the other files, so a new test can copy it:
  - the project name is the `name` field of `docker compose config --format json`.
  - the URL of a service comes from `docker compose port <service> <container port>`, after the test's `docker compose up`.
  - the network is the project name followed by `_default`.
  - the image of a service is the project name followed by `-<service>`.
- A test observes the broker through test queues of its own, never through the service queues that `rabbitmq/definitions.json` declares. A consumer takes each message from its service queue as it arrives, so a test that gets, counts or purges messages there fails or races once a consumer is attached. A test may still read how a service queue is declared and bound.
  - A test queue is one the test declares through the management API as `dev`, binds to `fennel.events` with the routing key it watches, reads, and deletes before it exits, whether it passes or fails. Its name starts with `test.` and a part unique to the run. It carries `x-expires`, so the broker deletes an unused queue even when the test is killed.
  - A message that a test publishes, or causes a service to publish, also reaches any service queue bound with its routing key. The test leaves it there.
  - The 006 and 007 files define the helpers `test_queue`, `take_test` and `delete_test_queues` in the same way, so a new test can copy them. The helpers use the file's `api` and `json` functions, `EXCHANGE` and `TMP`, and the test calls `delete_test_queues` from its `EXIT` trap.
- A container a test starts with `docker run` has a name that starts with the project name and `-acc-`, and the test removes it before it exits, whether it passes or fails.
- `run.sh` runs every `*.test.sh` file and fails if any of them fails, or if a container a test started is left behind.
