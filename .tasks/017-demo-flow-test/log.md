# Log

## L-001 · decision · engineer · 2026-12-15T15:51Z
Refs: plan#the-pending-marker, plan#outcome-6, plan#outcome-9
Where: tests/system/support/pending.py:1
What: The @pending marker wraps the run method of each pending scenario in before_feature, so the value the scenario returns to its feature, and through it behave's exit status, follows judge(). It also replaces behave's summary reporter in before_all with a subclass that counts a pending scenario that failed as expected as "pending" rather than failed, keeps it out of "Failing scenarios", and lists the pending scenarios that failed as expected or passed in their own blocks. A pending scenario that passes is set to failed, so behave lists it among the failing scenarios too, and the run exits 1.
Why: behave has no pending state, and its after_scenario hook can make a scenario fail but never make a failed one pass: Scenario.run returns its result before the hook can change it. The run's exit status comes from what each scenario's run returns, so wrapping that method is the narrowest change. Replacing the summary keeps its counts consistent with the exit status, so that Outcome 9's list sits apart from the passing and failing scenarios.
Alternatives: a custom behave runner class set in behave.ini, which would have to copy behave's run_model; leaving behave's summary as it is, which would count the pending scenarios as failed although the run exits 0; Status.xfailed, which behave reserves but its summary cannot count.

## L-002 · decision · engineer · 2026-12-15T15:51Z
Refs: plan#the-pending-marker, plan#outcome-8
Where: tests/system/support/pending.py:64
What: A pending scenario fails as expected when a step fails or raises any exception. An undefined step, a step behave reports as pending (StepNotImplementedError), or a hook or cleanup error fails the run, as behave would fail it, even when another step failed first.
Why: The plan says the marker counts any failure as expected, and Outcome 8 says an undefined step fails the run. A hook or cleanup error and behave's own pending step are faults of the suite, like an undefined step, not a check the stack fails, so they fail the run in the same way.
Alternatives: count only an AssertionError as expected, which Facts rule out ("does not check where or why"); count hook and cleanup errors as expected too, which would hide a broken suite.

## L-003 · decision · engineer · 2026-12-15T16:07Z
Refs: plan#outcome-1
Where: tests/system/features/steps/product.py:151
What: The catalogue step asks GET /v1/products for page_size=100, the contract's maximum, and reads one page.
Why: Outcome 1 says "lists the catalogue" in one call. The default page of 20 would miss the two products once a seed holds more than 20 active ones, and the scenario would fail for the size of the seed rather than for the products it checks.
Alternatives: the default page, which ties the check to the seed's size; reading every page, which adds paging the scenario does not need while item 17 settles the seed; filtering by shop_id, which takes two calls.

## L-004 · decision · engineer · 2026-12-15T16:07Z
Refs: plan#observing-not-setting-up
Where: tests/system/support/watch.py:130
What: The Background's wait is a new support function, watch.hold(), which reads both queues' counts through the management API every half second, starts the settle window at the first read where both are empty, starts it again at any read where one is not, and fails only when no window has begun by EVENT_TIMEOUT. A window that began before the timeout may finish after it.
Why: Facts say the step waits until both queues hold nothing "throughout SETTLE_WINDOW, or fails after EVENT_TIMEOUT". Letting a window that began in time run to its end means a stack that falls quiet at 29 seconds still passes, rather than failing at 30 for the window's length. A function in support/ keeps the rule testable with a fake probe (support/test_watch.py).
Alternatives: fail at EVENT_TIMEOUT even mid-window, the stricter reading; poll() followed by a separate settle loop in the step, which tests nothing.

## L-005 · decision · engineer · 2026-12-15T16:07Z
Refs: plan#outcome-2, plan#outcome-3, plan#outcome-4
Where: tests/system/features/steps/cart.py:327
What: The flow's When step asserts that each add replies 201, but leaves the checkout's reply to the Then steps. Scenario 3's first Then step asserts the checkout's 202 before it takes the purchase_id. The quantities the step text names are kept on the context by shop, and every expected line comes from them and the SkuBatch example through services.shop_lines().
Why: An add that fails means the flow did not happen, so the scenario should stop there; the checkout's reply is what scenario 2 checks. Keeping the shops and their quantities in one place means cart, order and product steps compare against the same literal values (rule 8).
Alternatives: assert the checkout's 202 in the When step too, which would repeat scenario 2's first Then step.

## L-006 · decision · engineer · 2026-12-15T16:07Z
Refs: plan#outcome-13
Where: tests/system/README.md:18
What: Besides rules 10, 17 and 18, the README's paragraph on run.sh's exit status and its Layout entry for features/environment.py change to describe the pending marker. Rule 17 adds that a failed step of any kind counts as expected, that the reason should be confirmed when the tag is added, and that an undefined step still fails the run.
Why: The old paragraph said the run exits non-zero when any scenario fails, which is no longer true, and dead documentation is harmful (CLAUDE.md). The additions to rule 17 come from the Facts on the marker ("counts any failure as expected", Outcome 8), so an engineer who has not read the plan knows what the marker checks and what it does not.
Alternatives: leave the paragraph stale; keep rule 17 to the Facts' first bullet only.

## L-007 · observation · engineer · 2026-12-15T16:07Z
What: The management API's queue counts may lag the queue by up to RabbitMQ's statistics interval, which defaults to 5 seconds. That is longer than SETTLE_WINDOW (3 seconds), so the demo feature's Background could see order.purchase.submitted and product.order.accepted as empty for a whole window while a message still waits.
Evidence: rabbitmq/rabbitmq.conf sets no collect_statistics_interval, and the default is 5000 ms. The wait follows the plan's Facts ("waits, through the management API ... throughout SETTLE_WINDOW"). It passed in two full runs, but a later task that makes order and product real may want a settle window longer than the statistics interval, or a lower interval in rabbitmq.conf.

## L-008 · decision · technical-writer · 2026-12-15T16:17Z
Refs: L-001, L-006, plan#outcome-13
Where: tests/system/README.md
What: No new ADR and no further doc change. tests/system/README.md already holds rules 17 and 18, the rule 10 clause, the run.sh exit-status paragraph and the environment.py Layout entry (L-006), and they match the diff.
Why: The pending marker is a convention local to the system test suite, so it is not foundational under docs/decisions/README.md. The Conventions rules are its single source. No other live doc mentions run.sh's exit status or the system tests' marker.
Alternatives: an ADR for the marker, which would restate rules 17 and 18.

## L-009 · ruling · reviewer · 2026-12-15T16:23Z
Refs: L-001
Verdict: accept

## L-010 · ruling · reviewer · 2026-12-15T16:23Z
Refs: L-002
Verdict: accept

## L-011 · ruling · reviewer · 2026-12-15T16:23Z
Refs: L-003
Verdict: accept

## L-012 · ruling · reviewer · 2026-12-15T16:23Z
Refs: L-004
Verdict: accept

## L-013 · ruling · reviewer · 2026-12-15T16:23Z
Refs: L-005
Verdict: accept

## L-014 · ruling · reviewer · 2026-12-15T16:23Z
Refs: L-006
Verdict: accept

## L-015 · ruling · reviewer · 2026-12-15T16:23Z
Refs: L-008
Verdict: accept

## L-016 · decision · engineer · 2026-12-15T17:08Z
Refs: plan#observing-not-setting-up, r001, I-001
Where: tests/system/support/settings.py:18
What: The Background's wait holds the queue counts for QUEUE_SETTLE_WINDOW, 10 seconds, which is two of RabbitMQ's default management statistics refreshes (STATS_INTERVAL, 5 seconds). SETTLE_WINDOW stays at 3 seconds for every other step.
Why: r001 says the wait must be a multiple of the 5-second refresh. One refresh would leave the window's end at the edge of the next sample, so the last read might still show the sample the first read saw; two put at least one full refresh inside the window. The other steps read messages off a test queue, not the management API's counts, so they keep the shorter window.
Alternatives: one refresh (5 seconds), which is a multiple but borderline; raising SETTLE_WINDOW for every step, which slows every exactly-N check for no gain.

## L-017 · decision · engineer · 2026-12-15T17:08Z
Refs: plan#outcome-9, r001, I-002
Where: tests/system/support/pending.py:621
What: No change for I-002. The summary still counts a Rule that holds only pending scenarios that failed as expected as a failed Rule, although the run exits 0.
Why: r001 puts a behave Rule in a pending feature out of scope, and no feature uses Rule.
Alternatives: reclassify Rules in the summary as features are, or fail the run when a pending scenario sits in a Rule; both are work r001 rules out.

## L-018 · none · technical-writer · 2026-12-15T17:11Z
Refs: L-001, L-006, L-016, L-017, plan#outcome-13

## L-019 · ruling · reviewer · 2026-12-15T17:16Z
Refs: L-016
Verdict: accept

## L-020 · ruling · reviewer · 2026-12-15T17:16Z
Refs: L-017
Verdict: accept
