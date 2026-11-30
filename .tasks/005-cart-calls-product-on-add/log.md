# Log

## L-001 · decision · engineer · 2026-11-30T15:11Z
Refs: plan#judged-criteria
Where: apps/cart/lib/cart/product_client.ex:24
What: Name the client module Cart.ProductClient, with one function batch_get(sku_ids) that returns {:ok, decoded_body} on a 200 and {:error, {:status, status}} or {:error, exception} otherwise. It reads :product_url and :product_token on each call and merges any :product_req_options into the Req request.
Why: The criterion asks for a client module apart from Cart.Router that item 20 can put the Product.Client behaviour in front of; a list argument and the decoded body give item 20 what it needs without changing the router's HTTP handling.
Alternatives: Cart.Product.HTTP as the name; a single-id function; returning :ok without the body.

## L-002 · decision · engineer · 2026-11-30T15:11Z
Refs: plan#outcome-1, plan#outcome-5
Where: apps/cart/lib/cart/router.ex:71
What: Send the sku_id as it came when it is a string, an empty sku_ids value when it is missing or null, and the JSON text of any other value (42 goes as "42"), so the call always carries exactly one sku_ids parameter.
Why: Outcome 1 requires exactly one sku_ids parameter and Outcome 5 requires a missing or non-UUID sku_id to reach product and come back as 502, with no validation in cart. The plan does not say what value a missing or non-string sku_id becomes.
Alternatives: omit the parameter when sku_id is missing (breaks "exactly one"); answer 502 without calling product (validation in cart, out of scope).

## L-003 · decision · engineer · 2026-11-30T15:11Z
Refs: plan#facts
Where: apps/cart/config/config.exs:11
What: Put the test-only config in config.exs under `if config_env() == :test`: placeholder product_url and product_token, and product_req_options of plug: {Req.Test, Cart.ProductClient} and retry_delay: 0. The release sets no product_req_options, so it keeps Req's defaults.
Why: The Facts require the test config to supply its own URL and token, allow test-only config to shorten retry waits, and require the release to use Req's defaults. One conditional block avoids a config/test.exs, which the Dockerfile's dependency layer (it copies only config.exs) would otherwise have to account for.
Alternatives: config/test.exs with import_config; passing options through the router from each test.

## L-004 · decision · engineer · 2026-11-30T15:11Z
Refs: plan#judged-criteria, plan#facts
Where: apps/cart/lib/cart/product_client.ex:42
What: Keep Req's default retry logging, so a call that is retried also gets Req's own "retry: got response with status 500..." warnings before cart's single "product batchGet failed" line. The test for "logs each failed call once" counts cart's line only.
Why: The Facts say to leave Req's retries at their defaults; the retry lines report attempts, not the failed call, and they never hold the token. Switching them off would hide the 7-second wait from an operator.
Alternatives: retry_log_level: false in the release, so the failure appears only once in the log in total.

## L-005 · decision · engineer · 2026-11-30T15:11Z
Refs: plan#outcome-8
Where: contracts/cart.openapi.yaml:119
What: The 502 message is "The product service is unavailable or rejected the request.", and the cart contract's Error schema copies product's shape including the optional details array, which cart never sets.
Why: Outcome 8 fixes only code; the Facts say the cart schema has the same shape as product's Error.
Alternatives: an Error schema of code and message only.

## L-006 · decision · engineer · 2026-11-30T15:11Z
Refs: plan#outcome-14, plan#outcome-11
Where: tests/acceptance/005-cart-calls-product-on-add.test.sh:209
What: Prove line 14 with a third cart container on Docker's default network, where product:8080 does not resolve, configured with the Compose URL. The test reads cart's healthcheck from `docker compose config --format json`, turns the $$ escape into $ as Compose does, runs it with docker exec, and checks the container cannot open product:8080. Before line 11 it runs `docker compose build cart` (as test 004 does), then the plan's `docker compose up -d --wait product cart`.
Why: Stopping the Compose product is out of scope, so "product is not running" has to be from the container's point of view; the image carries no HEALTHCHECK, so running Compose's own command is the faithful check. The build keeps line 11 from testing a stale image.
Alternatives: reuse the line 13 container, whose network does hold a running product; a hand-copied healthcheck command.

## L-007 · decision · engineer · 2026-11-30T15:11Z
Refs: plan#judged-criteria, plan#facts
Where: apps/cart/mix.exs:30
What: Add {:req, "~> 0.7.5"} and the test-only {:yaml_elixir, "~> 2.12"}, and compile test/support in the test env, where Cart.ProductContract.example!/1 reads an example from contracts/product.openapi.yaml at test time.
Why: The Facts name Req and allow a test-only YAML parser; a support module lets the router and client tests share the extraction.
Alternatives: a helper in test_helper.exs.

## L-008 · observation · engineer · 2026-11-30T15:11Z
What: mix deps.get reports plug 1.20.3 as vulnerable (EEF-CVE-2026-120287, MEDIUM: the multipart :length limit is not charged for part and header framing). cart parses JSON only, so the multipart parser is not in use, but the lock still pins the affected version.
Evidence: `mix deps.get` in apps/cart prints "plug 1.20.3 VULNERABLE! EEF-CVE-2026-120287"; the version was locked before this task.

## L-009 · decision · engineer · 2026-11-30T15:12Z
Refs: plan#outcome-3, plan#outcome-11
Where: tests/acceptance/002-cart-facade-api.test.sh:513
What: Change the setup of task 002's acceptance test to bring up product with cart and to wait up to 60 seconds for an add to return 201 before its checks. Its checks are unchanged.
Why: After this task the add needs product, and 002 runs before 004 and 005 start product in run.sh, so on a fresh stack its add checks would get 502. The assertions stand, as Outcome 3 says the echo holds when product answers 200.
Alternatives: leave 002 as it was and rely on product being up from an earlier run, which makes the suite depend on order and state.

## L-010 · decision · technical-writer · 2026-11-30T15:14Z
Refs: plan#judged-criteria, plan#facts
Where: apps/cart/README.md
What: The README lists the failures that Req 0.7.5 retries, and the delay each kind costs, instead of "a transport error or a 5xx". It also covers the Retry-After and receive-timeout cases.
Why: Req's default :safe_transient retries only statuses 408, 429, 500, 502, 503, 504, the transport reasons timeout, econnrefused and closed, and two HTTP/2 errors (omitted, as cart has no HTTP/2 setting). A call to an unresolvable host failed in 45 ms with nxdomain, and one to a closed port took 6.6 s. The 67 s figure is calculated (4 x 15 s plus 7 s), not measured.
Alternatives: keep the shorter wording from the plan's Facts, which is wrong for nxdomain and for statuses such as 501.

## L-011 · decision · technical-writer · 2026-11-30T15:14Z
Refs: plan#judged-criteria
Where: apps/cart/README.md
What: The README's steps to run without Docker now use MIX_ENV=prod with the two product variables, and say that an add in dev returns 500.
Why: After this task the add reads :product_url, which only the prod and test configs set. The old step, mix run --no-halt, gave 500 on add; the prod command gave 502 against an unresolvable product URL.
Alternatives: leave the old step with only a warning; a dev config in code, which is outside this role.

## L-012 · decision · technical-writer · 2026-11-30T15:14Z
Refs: plan#out-of-scope, L-002, L-005
Where: docs/decisions/README.md
What: No ADR, and no change under docs/. The only doc edit is apps/cart/README.md.
Why: The 502 mapping, the pass-through of sku_id and the error shape are local to the facade, and the contract records the buyer-visible part. ADR-0015 already covers the contract-derived stubs. The plan puts docs/ out of scope because docs/services/cart.md describes the target.
Alternatives: an ADR for "every failed product call is a 502".

## L-013 · observation · technical-writer · 2026-11-30T15:14Z
What: Under MIX_ENV=dev the service starts, but every add returns 500, because config/runtime.exs sets :product_url and :product_token only under :prod and config.exs only under :test. Before this task the add worked in dev. No decision records this.
Evidence: MIX_ENV=dev mix run --no-halt with both FENNEL_CART_PRODUCT_* variables set, then POST /v1/carts/a/items, gave 500 and "could not fetch application environment :product_url".

## L-014 · observation · technical-writer · 2026-11-30T15:14Z
What: The moduledoc of apps/cart/lib/cart/product_client.ex says a GET that meets "a transport error or a 5xx" goes out up to four times, and the plan's Facts say the same. Req retries only some of these: not nxdomain, and not 501. The contract's 502 text and Outcomes 6 and 7 are not contradicted for 500 and a refused connection. A stopped host whose name no longer resolves fails at once.
Evidence: apps/cart/deps/req/lib/req/steps.ex, transient?/1; a batch_get to no-such-host.invalid with default options returned nxdomain in 45 ms with no retry.

## L-015 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-001
Verdict: accept

## L-016 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-002
Verdict: accept

## L-017 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-003
Verdict: accept

## L-018 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-004
Verdict: accept

## L-019 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-005
Verdict: accept

## L-020 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-006
Verdict: accept

## L-021 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-007
Verdict: accept

## L-022 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-009
Verdict: accept

## L-023 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-010
Verdict: accept

## L-024 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-011
Verdict: accept

## L-025 · ruling · reviewer · 2026-11-30T15:16Z
Refs: L-012
Verdict: accept

## L-026 · none · engineer · 2026-11-30T15:17Z
Refs: plan#judged-criteria

## L-027 · none · technical-writer · 2026-11-30T15:18Z
Refs: plan#judged-criteria, L-011
