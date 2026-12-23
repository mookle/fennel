# Fennel

[![CI](https://github.com/mookle/fennel/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/mookle/fennel/actions/workflows/ci.yml)

Fennel is a vertical slice of a two-sided marketplace. It covers the purchase flow, from catalogue to order: SKU lookup, cart management, the fan-out from one buyer purchase to many shop orders, and stock decrement. There are two main goals for this showcase:

1. Use agentic development. Create an adversarial multi-agent workflow to deliver the build.
2. Build a set of services within a monorepo that demonstrate clean code, good system design, and sound decision-making, along with solid documentation.

## What is being built

- `product` is the catalogue (Go).
- `cart` is the memory-first cart and checkout (Elixir).
- `order` is per-shop order creation (Elixir).

The flow starts at adding a product to the cart and ends at the order acceptance. Invoicing, payment, and fulfilment are out-of-scope.

<img src="docs/images/request-flow.svg" width="850"  alt="Request flow from adding to cart to stock decrement" />

## Quickstart

The "demo-flow" feature captures the whole flow end-to-end (needs Docker):

```bash
tests/system/run.sh features/demo-flow.feature
```

## The agentic SDLC

In short, the "what" is in human hands, but the execution (and to a degree, the "how") is deferred to agents. From the developer's perspective, the process looks like this:
1. Pick a task and build a plan alongside Claude. Tasks are human-generated.
    - Plans define outcomes, judged criteria, out-of-scope changes, and facts about the build (typically a way to control the "how").
    - Multiple plans can be made at once, but take care to avoid the churn caused by making plans based on pending work.
2. Approve a plan with `scripts/approve.sh`. This creates a `task/NNN-*` branch and worktree, cut from `main`.
    - Multiple plans can be approved, but as they are based on `main` you must avoid approving a plan that depends on work not yet merged.
3. Move to the task's worktree and spin up the agentic runner: `claude --agent runner`. The runner will dispatch sub-agents in a loop, in this order: `engineer`, `technical-writer` and `reviewer`.
    - During the loop, each agent writes a log detailing any observations made, issues found, and decisions taken.
4. The `reviewer` runs the tests, measures the changes against the plan, and assesses any decisions that were taken by a previous agent.
    - If any of those steps fail, the `runner` will start another iteration of the run, targeting the responsible agent.
    - If everything passes, the `runner` creates a summary of the changes, agent decisions, notable log items, and a run recap.
5. Review the summary.
    - If something needs to change (e.g. an agent made a bad decision), create a revision to the plan and tell the `runner` to go again.
    - If everything looks good, push the branch to remote and create a PR.
6. PR review and merge.
7. Pull `main` from remote, repeat.  


## Documentation

- **[Architecture](docs/ARCHITECTURE.md).** The domains, service boundaries, domain language, and data conventions.
- **[Architecture decision records](docs/decisions/README.md).** The rationale behind each significant decision, and its consequences.
- Service behaviour, domain modelling, and how to run and test it: **[`product`](apps/product/README.md)**, **[`cart`](apps/cart/README.md)**, and **[`order`](apps/order/README.md)**.
- **[Agent workflow](docs/agent-team-workflow-spec.md).** The roles, the gates between them, and what each agent must record.

## Testing

The tests exist in three layers:

- **Service tests** sit beside the code in `apps/`. They cover each service in isolation, with stand-ins for the broker and for the other services. Predominantly focused on unit and integration type testing.
- **Contract checks** keep the services in step without shared code. `cart` tests build the replies of `product` from the examples in `contracts/product.openapi.yaml`, and both Elixir services validate the events they publish against the schemas in `contracts/events.md`.
- **System tests** in `tests/system/` run Gherkin scenarios against the whole stack. They double as acceptance tests: a scenario is tagged with the outcome of the task plan it proves.

To run every system test (needs Docker and takes several minutes):

```bash
tests/system/run.sh
```

To run every check in the project, including formatting, linting and all three layers (needs Docker, Go, and Elixir):

```bash
scripts/check.sh
```

`tests/system/README.md` explains how the suite works and the rules its scenarios follow.
