#!/usr/bin/env bash
# The executable part of done, for every task. Every command must exit 0.
# The reviewer runs it, and so does the reviewer's stop gate; any agent may
# run it at any time. No role may change it:
# a role that needs another check records an observation, and the user adds it.
#
# Usage: scripts/check.sh [section]
#   With no section it runs every check. CI runs each section as a job of its
#   own (.github/workflows/ci.yml), so a new section needs a job there too.
#   cart, order, product   the checks of one service
#   contracts              the Compose file, the contract lint, and the checks
#                          of the system tests' own code
#   system                 the system tests, except those tagged @slow
#   system-slow            the system tests tagged @slow
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

step() { printf '\n==> %s\n' "$*"; "$@"; }

check_cart() (
  cd apps/cart
  step mix deps.get
  step mix format --check-formatted
  step mix compile --warnings-as-errors
  # The tests must not depend on the shell they run in.
  step env -u FENNEL_CART_PRODUCT_TOKEN -u FENNEL_CART_PRODUCT_URL -u FENNEL_CART_AMQP_URL mix test
)

check_order() (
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

check_product() (
  cd apps/product
  printf '\n==> gofmt -l .\n'
  unformatted="$(gofmt -l .)"
  [ -z "$unformatted" ] || { echo "Not gofmt-formatted:"; echo "$unformatted"; exit 1; }
  step go vet ./...
  step docker compose up -d --wait product-db
  product_db="$(docker compose port product-db 5432)"
  step env FENNEL_PRODUCT_DSN="postgres://product:product@${product_db}/product" go test ./...
)

check_contracts() {
  step docker compose config --quiet
  for spec in contracts/*.openapi.yaml; do
    step docker run --rm -v "$PWD/contracts:/spec:ro" redocly/cli lint --extends=minimal "/spec/$(basename "$spec")"
  done
  step tests/system/check-code.sh
}

# check_system [argument...]: the system tests, with the arguments for behave.
check_system() {
  step docker compose build
  step tests/system/run.sh "$@"
}

case "${1:-all}" in
  all)
    check_contracts
    check_cart
    check_order
    check_product
    check_system ;;
  cart)        check_cart ;;
  order)       check_order ;;
  product)     check_product ;;
  contracts)   check_contracts ;;
  # Between them, these two run every scenario.
  system)      check_system --tags="not @slow" ;;
  system-slow) check_system --tags="@slow" ;;
  *) echo "check.sh: no section '$1'" >&2; exit 2 ;;
esac
