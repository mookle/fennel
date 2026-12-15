# Task: Reduce the system tests to business rules and operational expectations

Cut the behave suite in `tests/system/` to the rules and expectations in Outcome 1 to 14, remove the code that nothing then uses, and set the conventions for future authors.

"The run's services" means `cart`, `order`, `product`, `rabbitmq` and the databases in the Compose project that `tests/system/run.sh` starts. "A dead-letter queue" means `order.purchase.submitted.dead-letter` or `product.order.accepted.dead-letter`.

## Outcome

Business rules:

1. Creating a cart replies 201 with a lowercase UUIDv7 id, and adding an item to that cart replies 201 with the same SKU id and quantity.
2. An add replies 502 with the error code `product_unavailable` when `cart` cannot resolve the SKU, both when `product` refuses its token and when nothing listens at the product URL.
3. Creating a cart and adding an item publish no `purchase.submitted`.
4. A checkout replies 202 with a lowercase UUIDv7 `purchase_id`, and publishes exactly one `purchase.submitted` with that `purchase_id`, which is already in the bound queue when the reply arrives.
5. The `purchase.submitted` carries its own copy of each line and of the shipping: the lines match the `SkuBatch` example and the shipping the `ShippingQuote` example in `contracts/product.openapi.yaml`, and every amount is a string with four decimal places.
6. A checkout replies 502 with the error code `broker_unavailable` when `cart` cannot submit the Purchase, both when it can reach no broker and when the broker refuses its password.
7. A checkout leads to exactly one `order.accepted` for each shop in its `purchase.submitted`. Each carries the `purchase_id` that checkout returned, a lowercase UUIDv7 `order_id` of its own, and the SKU ids and quantities of that shop's lines.

Operational expectations:

8. A message that a service cannot handle reaches that service's own dead-letter queue. This holds for a message that is not JSON and a message of another type sent to `order`, and for an `order.accepted` with no `order_id` or `purchase_id` sent to `product`. `order` publishes no `order.accepted` for the message of another type.
9. A `purchase.submitted` reaches `order`'s dead-letter queue when the broker keeps refusing the `order.accepted` messages that `order` publishes for it.
10. Each service starts and serves with no broker to reach: `cart` replies 201 to an add, `order` replies 200 to a health request, and `product` replies 200 to a batch read.
11. Each service resumes its work, without a restart, after the broker closes its connections: a checkout on `cart` replies 202, `order` publishes an `order.accepted` for each shop of a new Purchase, and `product` logs a new `order.accepted`.
12. When its database stops, `order` replies 503 to a health request. When the database returns, it replies 200, without a restart.
13. On SIGTERM, `product` exits 0 within 8 seconds, and every `order.accepted` published just before the signal is logged by that container or by the run's `product`.
14. No service exposes a secret when a call fails. The 502 reply to an add holds neither the token `product` accepts from `cart` nor the one `cart` sent, the 502 reply to a checkout does not hold the broker password, and `cart`'s log does not hold the token it sent. The logs of `cart`, `order` and `product` do not hold their broker password when no broker can be reached, when the broker refuses the password, or when the broker closes the connection.

The suite:

15. `tests/system/run.sh` exits 0, with no skipped scenario and no skipped step, and every scenario in the suite proves one of Outcome 1 to 14.
16. `tests/system/check-code.sh` exits 0.
17. `tests/system/README.md` has a section headed `## Conventions`, which holds every rule listed in Facts.
18. `contracts/events.md` holds one complete example message for `purchase.submitted` and one for `order.accepted`, and the system tests build their valid messages from them.

## Judged criteria
- No duplication remains: no two steps do the same thing under different wording, no scenario repeats what another proves, and scenarios that differ only in their data are one Scenario Outline.
- No dead code remains: every step, support function, constant and support test is used by a scenario, by `run.sh`, by `check-code.sh`, or by other code that is.
- No scenario asserts that a stub repeats a fixed value where the real behaviour will vary it, for example that two checkouts return the same `purchase_id`.
- Waiting for a service to be ready publishes nothing and changes no state.
- The Conventions section states each rule in Facts with no change of meaning. An engineer who has read no task plan can follow it, and a reviewer can cite a rule by its number. The function, file and module names in it match the code.
- Each scenario follows the conventions.
- Each example in `contracts/events.md` satisfies its event's schema, and the `purchase.submitted` example has lines from two shops.

## Out of scope
- Any change to a service's code or tests under `apps/`. A README there may change, where it names a feature file that moves.
- Adding a wait between `order`'s redeliveries (Facts). That is a separate task.
- Moving a removed check elsewhere, including to pytest, to a service's tests or to `scripts/check.sh`. The user accepts the loss of coverage.
- Any change to `scripts/`, `.claude/`, `compose.yaml` or `rabbitmq/`.
- Any change to ADR-0037, or a new ADR. The choice of framework and stack stands (user, planning).
- A scenario that checks stock. `product` does not decrement it yet.

## Facts

### What goes
The user decided these removals (planning):
- Infrastructure and configuration: Compose configuration, published ports, container users, healthchecks, broker topology and users, migrations, and every check that a service refuses to start.
- Mechanisms: consumer counts, acks, and what a log holds. There are two exceptions. Outcome 14 checks logs for secrets, which is a business expectation (user, planning). Outcome 11 and 13 read `product`'s log, because it is the only evidence that `product` handled a message.
- Checks that belong to one service: `product`'s batch limits, 400s, 401s and 405, message envelopes and properties, and the repeat of fixed stub values.
- `order` exits when its database is unreachable at start (008 Outcome 9). It has no unit test, and the user accepts the gap.

### Feature files
Replace the existing files with these:

| File | Outcome |
|---|---|
| `adding-to-a-cart.feature` | 1, 2 |
| `checkout.feature` | 3 to 6 |
| `order-acceptance.feature` | 7 |
| `unhandled-messages.feature` | 8, 9 |
| `resilience.feature` | 10 to 13 |
| `secrets.feature` | 14, where no scenario for another Outcome produces the failure |

- `apps/cart/README.md:71` and `apps/order/README.md:60` name feature files that go.
- Each scenario carries `@016-outcome-<n>`. It also keeps each tag of the scenarios it comes from whose Outcome line it still proves in full. `.tasks/<task>/plan.md` holds that line.

### Where the scenarios come from
| Outcome | Existing tags | Change |
|---|---|---|
| 1 | 002-1, 002-3, 005-11 | One scenario |
| 2 | 005-12, 005-13 | |
| 3 | 007-18 | |
| 4 | 007-1, 007-2, 007-11 | One scenario |
| 5 | 007-3 to 007-10 | Keep only the lines, the shipping and the amounts |
| 6 | 007-12 to 007-15 | Drop the check that the log reports the failure |
| 7 | 010-2 to 010-6, 010-15 | Start from a checkout on `cart`, and count exactly |
| 8 | 010-13, 011-4 | Read the real dead-letter queue, not a test queue bound to `fennel.dead-letter` |
| 9 | 010-14 | Assert the dead-letter queue, as explained below |
| 10 | 007-14, 010-16, 011-6 | One outline |
| 11 | 007-16, 010-17, 011-7 | One outline, against the run's services rather than a container of the scenario's own |
| 12 | 008-7, 008-8 | Drop the healthcheck command |
| 13 | 011-9 | |
| 14 | 005-12, 005-13, 007-14, 007-15, 007-16, 010-19, 011-10 | Add the checks to the scenarios for Outcome 2, 6, 10 and 11 where those produce the failure. `order` with a refused password, and `cart`'s token in its log, are new checks |

### Constraints on the scenarios
- **The ids are fixed.** `cart` returns the same `purchase_id` for every checkout, and `order` uses the same two `order_id`s and the same two envelope ids for every Purchase (`apps/cart/lib/cart/checkout.ex`, `apps/order/lib/order/accepted.ex`). An id alone does not tell one checkout's messages from another's, so Outcome 7's exact count needs earlier messages to have finished before its checkout. A test that publishes `purchase.submitted` itself gives it a new `purchase_id`.
- **Queue counts lag.** On RabbitMQ 4.4.1, `rabbitmqctl list_queues` showed a dead-lettered message between 1 and 6 seconds after it left its service queue (planning probe). Read the message itself rather than trust a count of zero.
- **Outcome 9.** `order` requeues at once when a publish fails, and the queue allows 20 redeliveries. A probe of the broker reached that limit in under 200 milliseconds and the message was dead-lettered, not lost. `apps/order/README.md:7` documents this. The existing 010-14 asserts only redelivery and an empty queue, which dead-lettering also satisfies.
- **Dead-letter queues have no consumer**, so a scenario may read one directly. It finds its own message by a unique marker or id, since other scenarios leave messages there.
- **Readiness of `cart`.** Poll the management API for `cart`'s connection to the broker, as `broker.connections_from` does, in place of a checkout that replies 202 (user, planning).
- **Outcome 10 and 12** run containers of the scenario's own, and Outcome 12 a Postgres of its own, as the existing scenarios do. `order` does not use its database yet, so health is the only evidence for Outcome 12.
- **Outcome 11's control.** Show that the broker closed the service's connections and that new ones opened, and that the container's start time did not change. `order` holds two connections.
- **Outcome 14's control.** Show that the log holds the line for the failure before checking that it holds no secret. The secret must be a value that appears nowhere else by chance.
- **The examples.** Put each after its event's schema, under a heading of its own. `event_contract.ex` in `cart` and in `order` reads the first `json` block after the `data` schema heading, so the schema must stay first.

### Waits
Take waits out of the feature files, except Outcome 13's 8 seconds. A wait for something that has started uses `EVENT_TIMEOUT`, 30 seconds, and a wait for a container to start uses one new constant of 60 seconds in `support/settings.py`. Some waits of 10 to 20 seconds become 30. This is the recorded decision that rule 9 asks for.

### The conventions
Keep the order and the numbers. The user agreed the original rules while planning task 015, and rule 1 while planning this task. Rules 3, 10, 11, 12 and 14 change to fit the smaller suite.

What to test here:

1. Write a scenario for each business rule, and for each expectation of how the stack behaves in operation, even when it concerns only one service. Every such rule lives here as Given/When/Then, so the rules are in one place. Unit and integration tests live in their service, and may overlap with a scenario. Do not test configuration, topology or a service's internal mechanisms here.

A scenario must be able to fail:

2. Read strictly. Read a value that a check depends on by index or through a payload type, never with `.get()`, `getattr` or a default. If a key is legitimately optional, test for it explicitly and add a control (rule 5).
3. Compare exactly. Compare a status with one exact value, for example `checks.status(reply, 201)`, never with `ok`, a range or "not 200".
4. Compare wire formats as strings. An amount is the exact string, such as `"12.5000"`, never parsed to a float or a decimal. A UUID is lowercase.
5. Prove absence with a control. Show first that the value sought is not empty, and that the same probe sees something it should see. Use `checks.absent` for text and `expect_none_before` for messages. A quiet timeout alone proves nothing.
6. "One" means exactly one. Use `expect_one` or `expect_exactly`, which keep reading for the settle window. Use `wait_for` only when the count is not part of the claim.
7. Assert on what `poll` returns. It returns its last result on a timeout and does not fail.
8. Take an expected value from a contract example or a literal, never from the reply under test.
9. Never loosen an assertion, a value or a time window without a recorded decision.

A scenario stands alone:

10. Each scenario, with its Background, creates the carts, messages, test queues and containers it reads. It passes when run alone, and relies on no other scenario or feature. A step that waits for a service to be ready changes nothing.
11. Observe events through a test queue. Do not consume from a service queue. A dead-letter queue has no consumer, so a scenario may read one.
12. Restore what you change. If a step changes something that other scenarios share, register a cleanup with `context.add_cleanup` first, so the change is undone even when the scenario fails.

Feature files read as behaviour:

13. Write one feature file for each capability, named after the behaviour.
14. Name interfaces, not values. A feature file may name a service, a queue, an exchange, a routing key, a status or an error code. A credential, a host name, a port number, a URL, a shell command or a wait belongs in step code or in `support/`. A time may appear only when it is the requirement.

Where code goes:

15. A step goes in the module for its domain in `features/steps/`, or in `common.py` if any domain uses it. A payload type that more than one feature reads goes in `support/events.py`. Timeouts and service addresses go in `support/settings.py`. Only `run.sh` names the run's project, its network and the images.

Tags:

16. A scenario carries the tag `@<task>-outcome-<n>` for each Outcome line it proves, for example `@007-outcome-2`. An Outcome line proved by unit tests needs no tag. When a later task changes the behaviour, remove each tag the scenario no longer proves.

### Ownership
- The user edits `.claude/agents/engineer.md:40`, so that it matches rule 1.
- Prose follows `docs/AUTHORING.md`.

## Revisions

### r001
- Pre-flight user update to `engineer.md`: Update guidance for writing tests to include integration tests, and amend acceptance test criteria to center on business needs, not stack topology.
