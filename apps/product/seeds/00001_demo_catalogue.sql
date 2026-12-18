-- The demo catalogue: two shops, each with one active product that carries
-- one SKU. The ids, shop ids, codes, names, descriptions and prices are those
-- of the SkuBatch example in contracts/product.openapi.yaml, because the
-- system tests take them from there. The Beeswax Wrap Set has no description
-- in the example, so its row holds an empty string.
--
-- The stock is 1000 for each SKU rather than the example's 3 and 0, so the
-- demo flow can check out many times over. Neither product has an attribute,
-- so each carries at most one SKU, and neither carries a label.
--
-- base_price is the lowest price among the product's SKUs (ADR-0027), which
-- is the price of its one SKU. Each code allocation holds the shop_id of its
-- SKU's product (ADR-0026).

-- +goose Up

INSERT INTO products (id, shop_id, name, description, currency, base_price) VALUES
    ('019df242-3b00-7b38-a574-35b288b2eef2', 'shop_42', 'A Pretty necklace',
     'Hand-made silver pendant on a fine chain.', 'GBP', 24.0000),
    ('019dfdbc-4f70-7746-b01b-05c48c3c3156', 'shop_7', 'Beeswax Wrap Set',
     '', 'GBP', 12.5000);

-- Every product starts incomplete, because an SKU attaches only after the
-- product row exists, and it lists as active once it has one. Both rows of
-- a product share the transaction's timestamp, so the identity id, which
-- follows the order of the VALUES list, makes active the most recent
-- (ADR-0019).
INSERT INTO product_status_history (product_id, status) VALUES
    ('019df242-3b00-7b38-a574-35b288b2eef2', 'incomplete'),
    ('019df242-3b00-7b38-a574-35b288b2eef2', 'active'),
    ('019dfdbc-4f70-7746-b01b-05c48c3c3156', 'incomplete'),
    ('019dfdbc-4f70-7746-b01b-05c48c3c3156', 'active');

INSERT INTO sku_codes (shop_id, code) VALUES
    ('shop_42', 'APN0MTS'),
    ('shop_7',  'BWS0');

INSERT INTO skus (id, product_id, sku_code_id, price) VALUES
    ('019df244-fa20-72b6-a1cf-300ff7354d1d', '019df242-3b00-7b38-a574-35b288b2eef2',
     (SELECT id FROM sku_codes WHERE shop_id = 'shop_42' AND code = 'APN0MTS'), 24.0000),
    ('019dfdbc-4f70-7952-bc65-165ee40433e7', '019dfdbc-4f70-7746-b01b-05c48c3c3156',
     (SELECT id FROM sku_codes WHERE shop_id = 'shop_7' AND code = 'BWS0'), 12.5000);

INSERT INTO sku_stock (sku_id, available_quantity) VALUES
    ('019df244-fa20-72b6-a1cf-300ff7354d1d', 1000),
    ('019dfdbc-4f70-7952-bc65-165ee40433e7', 1000);

-- +goose Down

-- The products take their history, their SKUs and their stock with them.
-- The code allocations stand alone, so they go by name.
DELETE FROM products WHERE id IN ('019df242-3b00-7b38-a574-35b288b2eef2',
                                  '019dfdbc-4f70-7746-b01b-05c48c3c3156');
DELETE FROM sku_codes WHERE (shop_id, code) IN (('shop_42', 'APN0MTS'), ('shop_7', 'BWS0'));
