# Task: Each worktree tests its own Compose stack

Today every worktree shares one Compose project (`name: fennel`), so parallel tasks test against the same containers, volumes, network and images, and publish the same host ports. A restart in one worktree breaks the checks running in another (`.tasks/008-order-project/log.md`). This task makes each checkout of the repository run its own stack. The Compose project is named after the checkout's folder. Each published host port comes from a variable, which keeps today's port when unset and lets Docker pick a free port when set to empty. The acceptance tests find each URL, network and image name from the running project instead of hardcoding them.

"A tree" means a checkout of the repository: the main tree or a task's worktree. "The project" means the Compose project of the tree a command runs in. "The port variables" means the six variables in the table under Facts. "Empty ports" means each port variable set to the empty string. "Default ports" means no port variable set.

## Outcome
1. `compose.yaml` has no top-level `name`. In a tree whose folder is named `fennel`, `docker compose config --format json` reports the project name `fennel`. In a tree whose folder is named `013-worktree-isolation`, it reports `013-worktree-isolation`.
2. With default ports, each service publishes the same host port on `127.0.0.1` as before this task: `product` 8080, `product-db` 54321, `cart` 4000, `order` 4001, `order-db` 54322, `rabbitmq` 15672.
3. With each port variable set to a port number, its service publishes its container port on `127.0.0.1` at that number.
4. With empty ports, each service publishes its container port on `127.0.0.1` at a port Docker picks, and `docker compose port <service> <container port>` prints it.
5. No service publishes a port on any host IP other than `127.0.0.1`, and none publishes any container port it didn't publish before this task.
6. No file under `tests/acceptance/` contains `fennel_default`, a host port of a Compose service as a literal, or an image or container name that starts with `fennel-`.
7. Every acceptance test finds the URL of each Compose service it calls with `docker compose port`, the network with the project name followed by `_default`, and each image with the project name followed by `-<service>`.
8. Every container that an acceptance test starts with `docker run` has a name that includes the project name, and the test removes it before it exits, whether it passes or fails.
9. In the main tree with default ports, `tests/acceptance/run.sh` passes.
10. In a tree with empty ports, `tests/acceptance/run.sh` passes.
11. Two trees with different folder names and empty ports run `tests/acceptance/run.sh` at the same time, and both pass. Neither run creates, stops, restarts or removes a container, a network or a volume of the other tree's project.
12. `mix test` in `apps/order` reaches the database at the URL in `FENNEL_ORDER_TEST_DSN` when it is set, and at `postgres://order:order@127.0.0.1:54322/order` when it isn't.

## Judged criteria
- Each port mapping in `compose.yaml` has a comment, or shares one at the top of the file, that says what the variable does when unset, empty or set, and why worktrees use empty ports.
- Each rewritten acceptance check still proves the Outcome line it covers in its own task's plan. Task 006's Outcome 3 and task 008's Outcome 4 name exact host ports. Their checks now prove the host IP and the container port, and prove the host port only when it is the default. A comment beside each says so.
- The helpers that find the project name, a service URL, the network and an image read the same way in every test file, so later tests can copy them. Each test stays one self-contained file (`tests/acceptance/README.md`).
- `tests/acceptance/README.md` says that a test finds the project, the URLs, the network and the image names at run time, and never hardcodes them, and why.
- The READMEs of `apps/cart`, `apps/order` and `apps/product` still give the default ports, and say that each host port follows its port variable. `apps/order/README.md` documents `FENNEL_ORDER_TEST_DSN`.

## Out of scope
- `scripts/approve.sh`, `scripts/check.sh` and `scripts/finish.sh`. The user changes them (see Facts).
- Any container port, or any change to service code under `apps/` other than the test config of `apps/order`.
- A Compose profile, an override file, or a second Compose file.
- Changing `rabbitmq/definitions.json` or `rabbitmq/rabbitmq.conf`.
- Making the `product` store tests run in `scripts/check.sh`. They still skip when `FENNEL_PRODUCT_DSN` is unset.
- CI.
- Removing volumes or running `docker compose down` in an acceptance test.

## Facts
- The user wants each worktree to test in isolation, with as little new project scaffolding as possible (user, planning). Rejected: a `.env` per worktree with fixed port offsets, which needs a scheme for allocating offsets; and Docker-picked ports in every tree, which drops the fixed ports in the main tree (user, planning).
- With no top-level `name`, Compose names the project after the folder that holds `compose.yaml`. `scripts/approve.sh` names each worktree folder after its task, so each worktree gets its own project, network, volumes and images (planning; `scripts/approve.sh`).
- The port variables, each written `"127.0.0.1:${VAR-<default>}:<container port>"`. With `-` and no colon, the default applies only when the variable is unset, so an empty value gives `127.0.0.1::<container port>`, which publishes on a port Docker picks (planning):

  | Variable | Service | Default | Container port |
  |---|---|---|---|
  | `FENNEL_PRODUCT_HOST_PORT` | `product` | 8080 | 8080 |
  | `FENNEL_PRODUCT_DB_HOST_PORT` | `product-db` | 54321 | 5432 |
  | `FENNEL_CART_HOST_PORT` | `cart` | 4000 | 4000 |
  | `FENNEL_ORDER_HOST_PORT` | `order` | 4001 | 4001 |
  | `FENNEL_ORDER_DB_HOST_PORT` | `order-db` | 54322 | 5432 |
  | `FENNEL_RABBITMQ_HOST_PORT` | `rabbitmq` | 15672 | 15672 |

- The user changes three scripts (user, planning):
  - `scripts/approve.sh` writes a `.env` into each new worktree that sets every port variable to empty. Compose reads `.env` from the project folder on every command. `.gitignore` gains `.env`. This change lives in the main tree, because `approve.sh` runs there. For this task's own worktree, the user writes the `.env` by hand.
  - `scripts/check.sh` sets `FENNEL_ORDER_TEST_DSN` for `mix test` in `apps/order` from `docker compose port order-db 5432`.
  - The cleanup of a finished worktree runs `docker compose down -v` in it, so its volumes don't build up.
- `apps/order/config/config.exs` hardcodes `127.0.0.1:54322` for the test repo today. Line 12 reads `FENNEL_ORDER_TEST_DSN` there in its place.
- `docker compose port` needs the service running, so a test finds a URL after its `docker compose up`.
- The project name is the `name` field of `docker compose config --format json`. The network and image names follow from it (`<project>_default`, `<project>-<service>`).
- The tests with hardcoded values today are `001` to `008` under `tests/acceptance/`. Find them with `grep -nE 'fennel_default|fennel-|127\.0\.0\.1:[0-9]+|localhost:[0-9]+'`. `127.0.0.1:1` in 005 and 008 is a URL inside a container at which nothing listens, not a host port, and stays.
- Each tree builds its own images and holds its own volumes, so the first `scripts/check.sh` in a new worktree builds every image and starts empty databases. That cost is accepted (user, planning).
- Line 11 may be proved by hand, with a second worktree. The engineer records how in the log.
- With isolation in place, a test may restart a service of its own project. No test in this task needs to.
- Tasks 009 to 012 start after this task lands.

## Revisions

### r001
- Removes the Fact that the engineer may add `.env` to `.gitignore`: the user's commit 44f29b4 added it before the engineer ran.

### r002
Refs: L-018
- The user has made the scripts/check.sh change on this branch.
