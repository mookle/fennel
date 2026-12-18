-- The SKUs, their code allocations and their stock. The attributes, the
-- options and sku_options arrive with the change that needs them, so an SKU
-- carries no option combination yet.

-- +goose Up

-- A code allocation assigns a code to a shop, and it is the one answer to
-- "is this code taken?" (ADR-0026). It is an internal construct rather than
-- an entity, so its id is an integer (ADR-0024). The unique constraint is
-- the per-shop uniqueness of a code (ADR-0023).
CREATE TABLE sku_codes (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    shop_id    TEXT NOT NULL,
    code       TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (shop_id, code)
);

-- Deleting a product deletes its SKUs. Deleting an SKU leaves its code
-- allocation standing, because the foreign key runs from the SKU to the
-- allocation and nothing cascades the other way (ADR-0026). An allocation
-- cannot go while an SKU holds it.
--
-- price is the amount alone. The currency is the product's, and a read
-- composes the pair (ADR-0028, ADR-0032).
CREATE TABLE skus (
    id          UUID PRIMARY KEY DEFAULT uuidv7(),
    product_id  UUID NOT NULL REFERENCES products (id) ON DELETE CASCADE,
    sku_code_id BIGINT NOT NULL UNIQUE REFERENCES sku_codes (id),
    price       NUMERIC(15,4) NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Answers "which SKUs does this product hold", which the base_price
-- derivation and the cascade from products both ask (ADR-0027).
CREATE INDEX skus_product_id_idx ON skus (product_id);

-- Stock is hot and the SKU row is cold, so the two live apart, and this
-- table carries no index beyond its primary key, which keeps a decrement
-- eligible for a HOT update (docs/services/product.md, "SKU stock").
--
-- Nothing stops available_quantity going negative. The decrement on
-- order.accepted is unconditional, and the build accepts the oversell
-- (ADR-0005).
CREATE TABLE sku_stock (
    sku_id             UUID PRIMARY KEY REFERENCES skus (id) ON DELETE CASCADE,
    available_quantity INTEGER NOT NULL,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- +goose Down

DROP TABLE sku_stock;
DROP TABLE skus;
DROP TABLE sku_codes;
