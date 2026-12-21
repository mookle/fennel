-- The stock the inventory tests write. Each test owns the SKUs it names, so
-- no test changes what another reads. The ids and the timestamps are fixed,
-- so a test can tell a row it wrote from one it left alone. TestMain loads
-- it into a schema of its own, so no database ever holds it for long.
--
-- Every SKU belongs to one product, which is enough for stock: the product's
-- status, its labels and its base_price play no part.

INSERT INTO products (id, shop_id, name, description, currency, base_price, created_at, updated_at) VALUES
    ('0195a000-0001-7000-8000-000000000001', 'shop-larder', 'Jam jar',
     'A jar for each stock case.', 'GBP', 3.0000, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00');

INSERT INTO sku_codes (shop_id, code) VALUES
    ('shop-larder', 'JJ-01'), ('shop-larder', 'JJ-02'), ('shop-larder', 'JJ-03'),
    ('shop-larder', 'JJ-04'), ('shop-larder', 'JJ-05'), ('shop-larder', 'JJ-06'),
    ('shop-larder', 'JJ-07'), ('shop-larder', 'JJ-08'), ('shop-larder', 'JJ-09'),
    ('shop-larder', 'JJ-10'), ('shop-larder', 'JJ-11'), ('shop-larder', 'JJ-12');

INSERT INTO skus (id, product_id, sku_code_id, price, created_at, updated_at)
SELECT ('0195a300-00' || n || '-7000-8000-0000000000' || n)::uuid,
       '0195a000-0001-7000-8000-000000000001',
       (SELECT id FROM sku_codes WHERE shop_id = 'shop-larder' AND code = 'JJ-' || n),
       3.0000, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'
  FROM unnest(ARRAY['01', '02', '03', '04', '05', '06', '07', '08', '09', '10', '11', '12']) AS n;

-- 04 has no stock row. 09 sits at the least value the column holds, so any
-- decrement of it fails.
INSERT INTO sku_stock (sku_id, available_quantity, created_at, updated_at) VALUES
    ('0195a300-0001-7000-8000-000000000001', 10, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0002-7000-8000-000000000002', 5, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0003-7000-8000-000000000003', 1, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0005-7000-8000-000000000005', 10, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0006-7000-8000-000000000006', 10, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0007-7000-8000-000000000007', 10, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0008-7000-8000-000000000008', 10, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0009-7000-8000-000000000009', -2147483648, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0010-7000-8000-000000000010', 10, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0011-7000-8000-000000000011', 10, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00'),
    ('0195a300-0012-7000-8000-000000000012', 10, '2026-02-01 09:00:00+00', '2026-02-01 09:00:00+00');
