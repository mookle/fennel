# 0038 - A user has one cart, and the first add creates it

Status: Accepted

## Context

The first `cart` API created a Cart with `POST /v1/carts`, which returned a cart id, and added items at `/v1/carts/{id}/items`. Nothing addresses a Cart by its id except that path. The service has no idle timeout yet, so a Cart that no one fills stays in memory until a restart.

A Cart is a container for SKUs. ADR-0012 holds each active Cart in one process, and ADR-0022 says a miss with no snapshot creates a fresh Cart.

## Decision

- A user has one Cart. The path names the user: `/v1/users/{user_id}/cart/items` and `/v1/users/{user_id}/cart/checkout`.
- A Cart has no id. Its key is its `user_id`. ADR-0024 lets a bookkeeping table keep a natural key, so the Cart does not take a UUIDv7. The row key for snapshots is open until snapshots exist.
- The user's first successful add creates the Cart. No endpoint creates one otherwise. A failed add creates no Cart.
- The process is registered under the `user_id` in a `Registry` with unique keys, which makes keying by user fit the fresh-Cart-on-a-miss rule of ADR-0022.

## Rejected alternatives

- **An explicit `POST /v1/carts` that creates a Cart id, with 404 for an unknown id.** Empty Carts would linger with no idle timeout.
- **A `POST /v1/carts` that carries the first line in its body.** It keeps a Cart id that nothing needs, and it adds a second way to add a line.
- **An add to an unknown cart id that answers with a new Cart whose id differs from the one requested.** A client could not tell a new Cart from a Cart loaded in error.
- **The path `/v1/carts/{user_id}`.** It puts a user id where a reader expects a cart id.

## Consequences

- The API takes no auth, so any client can write to any user's Cart. The `user_id` in the path is trusted until buyer auth exists, and the path then likely becomes `/v1/me/cart`.
- When an endpoint arrives that sets something other than a line, such as the delivery address, the rule becomes "the first write creates the Cart". A Cart with no lines then becomes possible.
- The decision on the snapshot row's key waits for the snapshot work.
