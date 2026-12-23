# Roadmap

Final clean-up prior to moving to GH/Forgejo issues. Select the top item from next, complete the task, move it to the bottom of done when it's complete. 

## Next

- Rewrite the README for a hiring manager: what Fennel is, one diagram, the one-command run, the three files to read first, links to the strongest ADRs, and a plain account of what the agent wrote and what I wrote.
- Add tests as a GH action step and put a CI badge in the README.
- Give `cart` its Postgres database. Persist the Purchase at checkout, and flush Cart snapshots on idle timeout and on drain.
- Publish `purchase.submitted` through an outbox. In the transaction that persists the Purchase, insert its `purchase_id` into an `unpublished_purchases` table, and return 202 when the transaction commits, not on the publisher confirm. Publish inline, and delete the row on the broker's ack. A sweeper rebuilds the event from the Purchase for each row older than the checkout wait, and publishes it again. `order` dedupes the repeats on `purchase_id`. This replaces the current gate, where checkout publishes `purchase.submitted` and responds only once the broker confirms it, so a checkout no longer answers 502 for a message the broker took, and a failed publish no longer strands a Purchase whose cart is gone. It needs an ADR. See L-015 in task 007.
- View cart.
- Remove item from cart.
- Add/remove quantities from cart.
- Add the attributes and the options to the SKU schema.
- Serve `GET /v1/products/{id}` with its attributes, options and SKUs (`ProductDetail`). The catalogue listing carries no SKU ids, so a client has no way to get from a product to something it can add to a cart. Update the demo to lookup SKUs rather than use hardcoded values.
- Add a system test feature for `GET /v1/products`. The demo feature is the only one that covers the catalogue listing.
- Replace the zero shipping cost with `POST /v1/shipping/quote`.
- Let the buyer set the delivery address on the cart through the API, and carry it on `purchase.submitted` in place of the fixed placeholder.
- User authentication
- Serve the cart at `/v1/me/cart`, with the user taken from the buyer's token.
- Maintain `base_price` on SKU write.
- Build-out the `order` state machine. For example, a paused Order that waits for the buyer's consent before the shop commits, because an SKU within the Purchase no longer exists (`order` never reads `product` (ADR-0004), so a pause needs a way for `order` to learn that an SKU is gone).

## Done

- Remove @pending machinery (tests/system/support/pending.py, its tests and rule 17).
- Collapse the demo feature into one scenario - it becomes an end-to-end smoke test rather than a development gate. Note the drawbacks of this in planning, prior to commital.
