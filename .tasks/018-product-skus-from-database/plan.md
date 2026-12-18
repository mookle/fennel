# Task: Serve `GET /v1/skus:batchGet` from the database

Replace the fixed batch in `product` with a read of its own database. Add the SKU tables, and a seed that gives the Compose stack two shops with one SKU each. This covers items 16 to 18 of `roadmap.md`.

"The two seeded SKUs" means the two items of the `SkuBatch` example in `contracts/product.openapi.yaml`: `APN0MTS` of `shop_42` and `BWS0` of `shop_7`. "The store tests" means the Go tests in `apps/product` that need Postgres.

## Outcome

The batch read:

1. `GET /v1/skus:batchGet` replies 200. `items` holds one entry for each requested id that exists in the database, with the SKU's `sku_id`, `product_id`, `shop_id`, `sku_code`, `name`, `description`, `price` and `available_quantity` as the database holds them, and `options` as an empty array.
2. `missing` holds each requested id that no SKU has. `items` and `missing` are each an empty array, never null, when they hold nothing.
3. An id requested more than once appears once, in `items` or in `missing`.
4. An SKU resolves whatever the status of its product, for example `hidden`.
5. An SKU that has no row in `sku_stock` still appears in `items`, with an `available_quantity` of 0.
6. When the store returns an error, the reply is 500 with the error code `internal`, and the body does not hold the cause.

The seed:

7. When `FENNEL_PRODUCT_SEED` is `true`, `product` applies the seed after its migrations and before it serves. The two seeded SKUs then resolve with every value the `SkuBatch` example gives them, except that `available_quantity` is 1000 for each and `options` is empty.
8. A second start with `FENNEL_PRODUCT_SEED` set to `true` changes no row. A stock quantity changed since the first start keeps its new value, and no row is added.
9. When `FENNEL_PRODUCT_SEED` is unset, empty or `false`, a start on a fresh database applies the migrations and adds no product and no SKU.
10. `product` refuses to start when `FENNEL_PRODUCT_SEED` holds any other value, and the error names the variable.
11. On a stack started from `compose.yaml`, `GET /v1/products` lists the products of the two seeded SKUs as `active`. The demo feature's catalogue scenario (`@017-outcome-1`) passes without its `@pending` tag, and carries `@018-outcome-11`.

The checks:

12. `go test ./...` in `apps/product` passes both with and without `FENNEL_PRODUCT_DSN` set. With it set, no test skips.
13. `scripts/check.sh` exits 0, and the other three scenarios of the demo feature still carry `@pending`.

## Judged criteria
- The batch read resolves all the ids in one query, whatever their number.
- The seed's rows satisfy the rules in `docs/services/product.md` and the ADRs that the schema does not enforce: each `base_price` equals the lowest price among the product's SKUs, each product's history starts at `incomplete` and ends at `active`, and each code allocation holds the `shop_id` of its SKU's product.
- Nothing of the facade remains in `product`: no fixed batch, no helper that only it used, and no comment or README text that describes it.
- `apps/product/README.md` tells a developer what the seed holds, how to turn it on, that it runs once for each database, and how to get a fresh one. Its Database section no longer implies that a running stack starts empty.

## Out of scope
- Attributes and options: their tables, the `sku_options` table, and the constraint that allows one SKU for each option combination (roadmap item 31).
- Any change under `contracts/`, including the options and the stock in the `SkuBatch` example, and a product status in `ResolvedSku`.
- Blocking an SKU whose product is not `active` (user, planning).
- The stock decrement, `processed_events`, or any change to `internal/consumer` (item 26).
- Maintaining `products.base_price` from SKU writes (item 36). No code writes an SKU in this task, so the seed and the test fixture set it.
- Any endpoint other than `GET /v1/skus:batchGet`, including `GET /v1/skus/{id}` and `GET /v1/products/{id}` (item 30).
- Any change to `apps/cart`, `apps/order`, `scripts/`, `.claude/`, `rabbitmq/` or `roadmap.md`.
- Any change to the system tests beyond the tags of `@017-outcome-1`. The batch read belongs to one service, so its checks live in `product` (016, Facts, "What goes").
- An edit to `00001_catalogue_schema.sql`. Databases already hold it.

## Facts

### Schema
- Add one new migration, `apps/product/migrations/00002_*.sql`, with `skus`, `sku_codes` and `sku_stock`. `docs/services/product.md` gives the columns, under "Sku", "SKU codes" and "SKU stock".
- `skus.id` is a UUID with `DEFAULT uuidv7()` (ADR-0024). `sku_codes.id` is an integer identity (ADR-0026). `sku_stock.sku_id` is both its primary key and its foreign key, and the table has no other index.
- `skus.sku_code_id` is `NOT NULL` and unique. `(shop_id, code)` is unique in `sku_codes`.
- Deleting a product deletes its SKUs, and deleting an SKU deletes its stock row but leaves its code allocation (ADR-0026).
- `skus` has no currency column. The read composes `(s.price, p.currency)::money_value` (ADR-0028, ADR-0032).
- Put no check on `sku_stock.available_quantity` that stops it going negative. The decrement is unconditional and the build accepts the oversell (ADR-0005), so such a check would break item 26.
- `created_at` and `updated_at` are `NOT NULL` on all three tables (ADR-0018).

### Seed
- The user agreed this mechanism while planning. The seed is a goose migration in `apps/product/seeds/`, embedded in the binary as `migrations/migrations.go` embeds the schema. `product` applies it with a second goose provider, which keeps its own version table, `goose_seed_version`, through `goose.WithTableName` (present in v3.28.0, the version in `go.mod`). goose therefore runs it once for each database.
- Rejected: goose without versioning, which reruns the seed at every start and duplicates `product_status_history` rows, because that table has no natural key. Also rejected: seed rows in a schema migration, which would put demo data in every database and break the README's rule that migrations hold schema only.
- `compose.yaml` sets `FENNEL_PRODUCT_SEED` to `true` on `product`. The variable takes exactly `true` or `false`.
- One SKU for each product (user, planning). Item 17 of the roadmap says two, but a product with no attributes carries at most one (`docs/services/product.md`, "Sku"), and the attributes wait for item 31.
- The seed uses the ids, shop ids, codes, names, descriptions and prices of the `SkuBatch` example, because the demo feature takes them from there. The Beeswax Wrap Set has no description in the example, so its row holds an empty string, and the batch read leaves the field out, as `resolvedSkuJSON` already does.
- The stock is 1000 for each SKU (user, planning). The example's own quantities of 3 and 0 would block a checkout once item 21 checks stock. The contract example stays as it is.
- The products carry no labels.

### Batch read
- `options` stays in the reply as an empty array until item 31 (user, planning).
- Outcome 4 follows the contract as written: `items` holds the SKUs that exist, and `missing` the ids that do not (user, planning).
- The contract does not say what happens to a repeated id, or to an SKU with no stock row. Outcome 3 and 5 settle both (user, planning).
- The sequence of the entries in `items` and `missing` is unspecified, and no test relies on it. The batch read is not paginated: the caller already holds the ids, sends at most 100, and matches each entry by `sku_id`. Pagination, and the fixed sort it needs, belong to `GET /v1/products`.
- The validation in `parseSkuIDs` and its 400 replies stay as they are.
- `cart` calls the batch read on each add and ignores the answer (`apps/cart/lib/cart/router.ex`), so this change does not alter `cart`'s behaviour.
- `TestBatchGetSkusWritesTheContractExample` keeps its value as a check of the wire format against the contract example (ADR-0015). It takes the example's SKUs from a fake store in place of the fixed batch.

### Tests
- The store tests follow the protocol in `apps/product/README.md`, "Testing". The fixture `internal/catalogue/testdata/catalogue.sql` gains the SKUs the new tests need, and its comment that no SKU table exists goes. The silver cuff keeps no SKU, because an existing test relies on that.
- The tests for Outcome 7 to 9 need Postgres too. They run the same code that `product` runs at start, in a schema of their own.
- Before approval, the user changes `scripts/check.sh` to start `product-db` and pass `FENNEL_PRODUCT_DSN` to `go test` (user, planning). Without that change the store tests skip in the check.
- The demo feature's other three scenarios stay pending. Nothing decrements stock yet, so `@017-outcome-4` still fails. They pass after items 20 to 26 (017, Facts).
- Rules 16 and 17 in `tests/system/README.md` govern the two tag changes.

### Documentation
- No new ADR is expected. The seed is local to `product`, and ADR-0026, ADR-0027 and ADR-0028 already decide the schema.
- `docs/services/product.md` gains a short account of the seed under "Persistence", and the rule that the batch read resolves an SKU whatever its product's status.
- Prose follows `docs/AUTHORING.md`.

## Revisions

### r001
- Pre-flight update to scripts/check.sh

### r002
- The `scripts/check.sh` change from r001 is committed in 7c66997. Keep it.
