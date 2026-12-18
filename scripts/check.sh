#!/usr/bin/env bash
# The executable part of done, for every task. Every command must exit 0.
# The reviewer runs it, and so does the reviewer's stop gate; any agent may
# run it at any time. No role may change it:
# a role that needs another check records an observation, and the user adds it.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

step() { printf '\n==> %s\n' "$*"; "$@"; }

step docker compose config --quiet

(
  cd apps/cart
  step mix deps.get
  step mix format --check-formatted
  step mix compile --warnings-as-errors
  # The tests must not depend on the shell they run in.
  step env -u FENNEL_CART_PRODUCT_TOKEN -u FENNEL_CART_PRODUCT_URL -u FENNEL_CART_AMQP_URL mix test
)

(
  cd apps/order
  step mix deps.get
  step mix format --check-formatted
  step mix compile --warnings-as-errors
  step docker compose up -d --wait order-db
  # order-db's host port follows FENNEL_ORDER_DB_HOST_PORT, and Docker picks
  # it in a worktree, so the tests ask Compose where the database is.
  order_db="$(docker compose port order-db 5432)"
  # The tests must not depend on the shell they run in.
  step env -u FENNEL_ORDER_DSN -u FENNEL_ORDER_PORT -u FENNEL_ORDER_AMQP_URL \
    FENNEL_ORDER_TEST_DSN="postgres://order:order@${order_db}/order" mix test
)

(
  cd apps/product
  printf '\n==> gofmt -l .\n'
  unformatted="$(gofmt -l .)"
  [ -z "$unformatted" ] || { echo "Not gofmt-formatted:"; echo "$unformatted"; exit 1; }
  step go vet ./...
  step docker compose up -d --wait product-db
  product_db="$(docker compose port product-db 5432)"
  step env FENNEL_PRODUCT_DSN="postgres://product:product@${product_db}/product" go test ./...
)

for spec in contracts/*.openapi.yaml; do
  step docker run --rm -v "$PWD/contracts:/spec:ro" redocly/cli lint --extends=minimal "/spec/$(basename "$spec")"
done

step docker compose build
step tests/system/check-code.sh
step tests/system/run.sh

