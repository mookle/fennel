-- The stock the consumer tests write through the inventory store. Each test
-- owns the SKUs it names, so no test changes what another reads. TestMain
-- loads it into a schema of its own, so no database ever holds it for long.
-- The high SKU sits at the least value the column holds, so any decrement
-- of it fails.

INSERT INTO products (id, shop_id, name, description, currency, base_price) VALUES
    ('0195b000-0001-7000-8000-000000000001', 'shop-pantry', 'Tea tin',
     'A tin for each consumer case.', 'GBP', 4.0000);

INSERT INTO sku_codes (shop_id, code) VALUES
    ('shop-pantry', 'TT-01'), ('shop-pantry', 'TT-02'), ('shop-pantry', 'TT-03'),
    ('shop-pantry', 'TT-04');

INSERT INTO skus (id, product_id, sku_code_id, price) VALUES
    ('0195b300-0001-7000-8000-000000000001', '0195b000-0001-7000-8000-000000000001',
     (SELECT id FROM sku_codes WHERE shop_id = 'shop-pantry' AND code = 'TT-01'), 4.0000),
    ('0195b300-0002-7000-8000-000000000002', '0195b000-0001-7000-8000-000000000001',
     (SELECT id FROM sku_codes WHERE shop_id = 'shop-pantry' AND code = 'TT-02'), 4.0000),
    ('0195b300-0003-7000-8000-000000000003', '0195b000-0001-7000-8000-000000000001',
     (SELECT id FROM sku_codes WHERE shop_id = 'shop-pantry' AND code = 'TT-03'), 4.0000),
    ('0195b300-0004-7000-8000-000000000004', '0195b000-0001-7000-8000-000000000001',
     (SELECT id FROM sku_codes WHERE shop_id = 'shop-pantry' AND code = 'TT-04'), 4.0000);

INSERT INTO sku_stock (sku_id, available_quantity) VALUES
    ('0195b300-0001-7000-8000-000000000001', 10),
    ('0195b300-0002-7000-8000-000000000002', 10),
    ('0195b300-0003-7000-8000-000000000003', 10),
    ('0195b300-0004-7000-8000-000000000004', -2147483648);
