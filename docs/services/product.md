# product (Go) - Design

## Purpose

`product` owns the product catalogue: products, SKUs, attributes and their options, labels, stock, and shipping cost calculation. It serves synchronous reads to `cart`. It consumes `order.accepted` events and decrements stock. This service exposes the API surface only, the seller front end is out of scope.

`shop_id` is an opaque identifier that an out-of-scope Shop domain owns.

## Domain footprint

"Product" here is one service that covers what a fuller marketplace separates into three domains:

- **Catalogue**: products, SKUs, attributes, options, labels. The bulk of the model. Read-heavy data - written by sellers, read constantly by all.
- **Inventory**: stock levels. Write-heavy data - written by an event consumer, potentially contended, and the only thing another service can mutate.
- **Pricing**: `price` on the SKU, which the seller sets, and `base_price` on the product, which is the lowest of them (ADR-0027). Both are static here, whereas a real Pricing domain grows promotions, campaigns, price history and currency conversion, none of which are in scope.

The schema draws only the Catalogue and Inventory line, because that line pays off today (see Persistence). Pricing stays a column; to split a table for a domain that does not exist yet is speculative. Keep the price logic behind one function that answers "what does this SKU cost", so it has somewhere to grow.

The package layout can mirror the three domains (`internal/catalogue`, `internal/inventory`, `internal/pricing`). Keep the types concrete, and declare each interface at the point of use. Ports and adapters between three packages in one binary is ceremony this build does not need.

## Domain model

### Product

The customer-facing listing. A product lists only when at least one SKU exists; short of that it stays `incomplete`. The sellable units (SKUs) come from combinations of attribute options, and a product with no attributes carries the single empty combination.

Fields: `id`, `shop_id`, `name` (a descriptor, not `title`), `description`, `currency`, `base_price`, `created_at`, `updated_at`. `base_price` is the lowest price among the product's SKUs, which the persistence layer maintains on every SKU write and the API presents as read-only. It is an amount and its currency as one value (ADR-0032), and it is absent while the product has no SKUs, a state which satisfies the `incomplete` status (ADR-0027). `currency` stands in for the shop's currency, as shop has no record in this build (ADR-0029). `product` takes an ISO 4217 currency code, rejecting anything else with a 400 (ADR-0030).

**Statuses**:

- `incomplete`: below the listing threshold above. Every product starts here, because an SKU attaches only after the product row exists.
- `active`: listed, searchable and purchasable.
- `hidden`: listable, but the shop has opted out, for example during a holiday.
- `archived`: delisted and hidden from the shop's normal view. Not editable. Restorable to another status.
- `reported`: flagged as inappropriate and delisted pending review. The shop can still edit it. It moves to `deleted`, or back to the status it held before the report.
- `deleted`: permanently delisted by the platform. The shop cannot reverse this.

The public catalogue query returns `active` products only.

### ProductStatusHistory

Every status transition writes one row, in the same transaction as the write it accompanies. `reported` can recur, so the history is the only place the earlier occurrences survive (ADR-0019).

Fields: `id`, `product_id`, `status`, `reason`, `created_at`.

`id` is an integer rather than a UUIDv7. A history row is bookkeeping rather than an entity: it never appears on the wire, and nothing references it (ADR-0024, ADR-0026). The read needs it, because "the most recent row" has to be deterministic and `created_at` alone cannot break a tie between two transitions written at one timestamp.

The history is what restores a reported product. A return from `reported` needs the status the product held before it, and one column cannot hold a value that recurs.

`reason` is a string, and this build does not fix its format. A fuller build that adds report categories or moderator notes decides the shape then.

This table introduces several performance costs when querying products. Requiring a join means a query must resolve the latest history per product before it can filter, and pagination can no longer cut to a page. It also gives up a partial index on a common query, `(shop_id) WHERE status = 'active'`. One fix would be to cache `status` on the Product row, but until performance has been measured, any fix is premature optimisation.

### Attribute and AttributeOption

Attributes are optional: a product has 0-n attributes, and each attribute has 1-n options. A shop adds attributes to a product, for example Size. Each attribute has options, for example S, M and L. The shop turns the set of *applied* options into SKUs. The product records which attributes and options exist. It does not generate every combination.

- `Attribute`: `id`, `product_id`, `name`.
- `AttributeOption`: `id`, `attribute_id`, `name`.

### Sku

The sellable, orderable unit. The shop creates each SKU by hand from a chosen combination of attribute options, then sets the available quantity. An SKU carries one option for each attribute the product holds, and one SKU exists per distinct combination, which a uniqueness constraint over the SKU's sorted option ids enforces (ADR-0023). On a product with no attributes the combination is empty, so the product carries at most one SKU.

Fields: `id`, `product_id`, `sku_code_id`, `price`, `created_at`, `updated_at`. `sku_code_id` is a unique reference to the SKU's code allocation (see "SKU codes" below), and the API presents the allocation's code as `code` (ADR-0026).

Currency is **not** a column here. An SKU's price is in its product's currency, and a read composes `price` as one value from the amount column and the product row's currency (ADR-0028, ADR-0032).

The applied option combination lives in the `sku_options` join table (`sku_id`, `option_id`), one row per applied option, and no rows for an option-less SKU. The API presents it as `option_ids`. A join table rather than an id array keeps the foreign keys real, and it answers "which SKUs use this option", which is the question SKU dynamism asks (see the notes below).

Stock is **not** a column here. See "SKU stock" below.

Notes:

- The end user cannot edit an SKU.
- SKUs are dynamic: if the shop removes an attribute option, the SKUs that used it are deleted, not archived. No endpoint removes an option in this build, so the rule is latent, but the boundary already absorbs it. `GET /v1/skus:batchGet` returns the missing ids so `cart` can fail the affected lines, and an accepted order needs nothing from the row because `order_sku` is the crystallised copy (ADR-0004).
- Deletion never frees a code. Once the product has been live, the dead SKU's allocation stands, whether the SKU was deleted directly or by cascade, so external artefacts such as labels and spreadsheets never see a code point at different goods (ADR-0026, see "SKU codes" below).

### SKU codes

The seller supplies the SKU code: `code` is required on `POST /v1/skus`, and the server never generates or composes one (ADR-0023). A code's value is its stability in the external world, on shipping labels, in inventory software and on listings on other channels, so the seller owns its shape. A shared prefix across a product family costs nothing, because the server never parses a code.

The code lives on its allocation, not on the SKU row. An allocation assigns a code to a shop, and it is the single answer to the question "is this code taken?" (ADR-0026).

- `sku_codes`: `id`, `shop_id`, `code`, `created_at`, `updated_at`. `(shop_id, code)` is unique.

`id` is an integer rather than a UUIDv7. An allocation is an internal construct rather than an entity: it never appears on the wire, and `Sku.sku_code_id` is the only thing that ever references it (ADR-0026, ADR-0024).

Creating an SKU claims its code by inserting the allocation. A conflict on that insert is the per-shop uniqueness failure, and `POST /v1/skus` returns a 409 naming the existing code. Code uniqueness cannot enforce one SKU per option combination, because a custom code is not a function of the combination; that invariant has its own constraint on the sorted option set (ADR-0023).

While the product has never been live, the seller can change an SKU code, and the edit updates the allocation in place. Deleting a never-live SKU deletes its allocation. Once the product goes live, every code freezes: a change means deleting and rebuilding the SKU, and the allocation stands even after its SKU is deleted. Today the `incomplete` status implements "has never been live", because nothing returns a product to `incomplete` (ADR-0023, ADR-0026).

### SKU stock

Stock lives in a separate, narrow table keyed by `sku_id`. It is not a column on `skus`.

- `sku_stock`: `sku_id` (primary key, foreign key to `skus`), `available_quantity`, `created_at`, `updated_at`.

`created_at` marks the first stock write for the SKU, and `updated_at` the last (ADR-0018).

The reason is the write profile, not tidiness. SKU rows are cold: every catalogue request reads the code and the price, and nothing rewrites them after creation. Stock is hot: the `order.accepted` consumer writes it on every acceptance. In Postgres an update rewrites the whole row, so on a combined table every decrement leaves a dead copy of the SKU row, and unless the update stays HOT it also touches the row's indexes. `sku_stock` carries no index beyond its primary key, which keeps the decrement HOT-eligible and keeps the vacuum churn off the table the read path depends on.

The `order.accepted` consumer writes the decrement and its `processed_events` row in one transaction. A read that needs price and quantity together, such as `ResolvedSku`, joins the two tables.

### Label

Labels are the platform's categorisation tags, and they drive the site categories. A label is platform-wide and shared across shops, and a product can carry many. Each label has **aliases**, which stop fragmentation: "Jewellery" and "Jewelry" resolve to one canonical label.

- `Label`: `id`, `name` (canonical), `slug`. The tag itself, one row per category.
- `LabelAlias`: `id`, `label_id`, `alias`. An alternative spelling that resolves to its label.
- `ProductLabel`: `product_id`, `label_id`. The assignment join: one row attaches one label to one product.

### ShippingRule

`product` owns the shipping rules, and they are opaque to the callers. A shop defines which countries and regions a product ships to, and any extra cost beyond the first unit.

- `ShippingRule`: `id`, `product_id`, `country_id` (nullable), `region_id` (nullable), `first_unit_cost`, `additional_unit_cost`, `currency`.

Country and region rules are optional, which rules out a clean composite key. `id` is therefore a surrogate key. Store both country and region as positive ids.

When more than one rule matches a destination, the most specific rule wins: a region rule beats a country rule. The quote endpoint is opaque to its callers, so this resolution rule lives entirely in `product`.

## Tax

One tax type, no rates and no logic. Tax is out of scope. Do not model tax tables.

## API surface

`contracts/product.openapi.yaml` holds the full contract. There are two audiences.

**Consumed by `cart` (must stay stable):**

- `GET /v1/products`: catalogue query and search. The filters are `shop_id`, `label`, `q` and `status`. The results are paginated. The public read returns `active` products only.
- `GET /v1/products/{id}`: product detail with the attributes, the options and the SKUs.
- `GET /v1/skus/{id}` and `GET /v1/skus:batchGet`: the `ResolvedSku` payloads that cart and checkout consume. Each response is self-contained: `sku_code`, `product_id`, `shop_id`, `name`, `description`, `price`, `available_quantity`, and the resolved options.
- `POST /v1/shipping/quote`: takes `{ destination, items[] }` and returns the per-line and total shipping cost. The caller (checkout) treats the result as opaque.

**Product-domain management (this service's own surface):**

- `POST /v1/products` and `PATCH /v1/products/{id}`: create and update a product, including a validated status transition.
- `POST /v1/products/{id}/attributes`: add an attribute with its options.
- `POST /v1/skus`: create an SKU from a combination of options, with a required `code` and an initial `available_quantity`.
- `GET /v1/labels` and `POST /v1/labels`: list the canonical labels, and create one with optional aliases.

`GET /v1/skus:batchGet` reads all the requested SKUs in one query. `items` holds the SKUs that exist, and `missing` the ids that no SKU has, in no fixed order. An SKU resolves whatever the status of its product, for example `hidden`. An id requested more than once appears once, and an SKU with no `sku_stock` row, or with stock below zero, has an `available_quantity` of 0. No attribute or option tables exist yet, so `options` is always an empty array.

The contract holds nothing else. Deletion, option removal, later stock corrections and shipping-rule management have no endpoint in this build; seed data writes the `shipping_rules` rows directly.

## Event consumption

`product` consumes `order.accepted` from the broker (see `contracts/events.md`). On receipt, it decrements `sku_stock.available_quantity` for each `sku_id` in the payload. The `internal/inventory` package owns the decrement and the dedupe, and the consumer parses, validates, calls it, and acks, rejects or requeues.

- Delivery is **at-least-once**. The handler is **idempotent** on `order_id`. It inserts the `order_id` into `processed_events` first in the transaction, and a conflict on the primary key means a repeat, which stores nothing and is acked.
- The decrement is unconditional, so the stored stock can fall below zero, and the oversell stays on record. `GET /v1/skus:batchGet` reports a stored value below zero as 0, because `ResolvedSku.available_quantity` has a minimum of 0.
- An SKU that exists but has no `sku_stock` row gets one, at minus the line's `quantity`. A line whose SKU does not exist, for example one deleted between checkout and acceptance, is skipped with a warning, and the Order's other lines are decremented. Dead-lettering the message would leave those lines undecremented for good, because the SKU is gone and a replay could not help.
- The message is acked only after the transaction commits. A failed write, or a transaction that takes longer than 5 seconds, stores nothing and requeues the message. If the database still answers, the requeue is immediate. If it is unreachable, the consumer holds the message and takes no other until the database is back or SIGTERM arrives, so that the outage does not spend the delivery limit. `contracts/events.md` holds the exact rules. A message that is not valid is rejected without requeue and dead-lettered.
- The decrement is the only change another service can trigger, and it is never a direct call (ADR-0002).
- Stock moves on **acceptance**, the point where a shop commits to fulfil the order (ADR-0005). It does not move on placement. Placement is a buyer fact and carries no commitment.
- **Deferred (scaling note):** there is no reservation and no temporary hold. Two near-simultaneous checkouts for the last unit can both pass the synchronous pre-submission check and oversell. This is acceptable for the demo. A hold or reservation mechanism is future work (see ADR-0005).

## Persistence

`product` owns its own Postgres database. The suggested tables mirror the model above: `products`, `product_status_history`, `attributes`, `attribute_options`, `skus`, `sku_codes`, `sku_stock`, `sku_options`, `labels`, `label_aliases`, `product_labels`, `shipping_rules`, and `processed_events` for idempotency. Every entity id is a UUIDv7 that the service creates, on a `uuid` column with a `DEFAULT uuidv7()` for the seed data that writes `shipping_rules` directly (ADR-0024). `sku_codes` and `product_status_history` are the two exceptions, and each section above says why.

Goose owns the migrations, which live in `apps/product/migrations/` as hand-written SQL. The binary embeds them and applies them before it serves. Compose runs the database (ADR-0033). `apps/product/README.md` covers running the service, the migrations and the tests.

Demo data stays out of the migrations. It lives in `apps/product/seeds/` as goose migrations of its own, which the binary also embeds. When `FENNEL_PRODUCT_SEED` is `true`, `product` applies them after the schema migrations and before it serves. They keep a version table of their own, `goose_seed_version`, so each runs once for each database. A seed writes rows directly, so it sets `base_price`, the status history and the code allocations itself. `apps/product/README.md` lists what the seed holds.

`sku_stock` is separate from `skus` on purpose. See "SKU stock" above for the reason.

An amount and its currency are one value, and a read hands the pair to the application as one column (ADR-0032). One composite type serves every such read:

```sql
CREATE TYPE money_value AS (amount NUMERIC(15,4), currency <the type of products.currency>);
```

A read of an SKU's price composes `(s.price, p.currency)::money_value`. A read of `base_price` routes the absent case to a plain NULL rather than to a composite with an empty amount: `CASE WHEN p.base_price IS NULL THEN NULL ELSE (p.base_price, p.currency)::money_value END`. No write uses the type. A write passes the amount alone, and the columns hold what they held before.

The `base_price` derivation is one statement in the SKU write's transaction, and it runs after every SKU insert, update or delete (ADR-0027):

```sql
UPDATE products SET base_price = (SELECT MIN(price) FROM skus WHERE product_id = $1), updated_at = $2 WHERE id = $1;
```

`MIN` over no rows is NULL, so the absent case needs no branch.

## Not in scope

Seller UI, images (a product image is an opaque identifier at most), reporting, tax, and reservations.
