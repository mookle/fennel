package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"reflect"
	"sort"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/stdlib"

	"github.com/mookle/fennel/apps/product/internal/catalogue"
	"github.com/mookle/fennel/apps/product/internal/httpapi"
)

// The seeded SKUs and their products: the items of the contract's SkuBatch
// example.
const (
	necklaceSku     = "019df244-fa20-72b6-a1cf-300ff7354d1d"
	necklaceProduct = "019df242-3b00-7b38-a574-35b288b2eef2"
	wrapSku         = "019dfdbc-4f70-7952-bc65-165ee40433e7"
	wrapProduct     = "019dfdbc-4f70-7746-b01b-05c48c3c3156"
)

// freshDB returns a pool on a schema of the test's own, which stands in for
// a fresh database: it holds no table until prepare runs. Every connection
// resolves names in that schema first, so goose's version tables land there
// too. The schema goes when the test ends. The test skips when
// FENNEL_PRODUCT_DSN is unset.
func freshDB(t *testing.T) *sql.DB {
	t.Helper()

	dsn := os.Getenv(dsnEnv)
	if dsn == "" {
		t.Skipf("%s is unset, so there is no database to prepare", dsnEnv)
	}
	cfg, err := pgx.ParseConfig(dsn)
	if err != nil {
		t.Fatalf("parse %s: %v", dsnEnv, err)
	}

	admin, err := sql.Open("pgx", dsn)
	if err != nil {
		t.Fatalf("open %s: %v", dsnEnv, err)
	}
	t.Cleanup(func() { admin.Close() })

	schema := "prepare_test_" + strings.ReplaceAll(uuid.NewString(), "-", "")
	if _, err := admin.ExecContext(t.Context(), "CREATE SCHEMA "+schema); err != nil {
		t.Fatalf("create schema: %v", err)
	}

	cfg.RuntimeParams["search_path"] = schema
	db := stdlib.OpenDB(*cfg)
	// Cleanups run last in, first out, so the pool closes before the
	// schema drops and before admin closes.
	t.Cleanup(func() {
		if _, err := admin.ExecContext(context.Background(), "DROP SCHEMA "+schema+" CASCADE"); err != nil {
			t.Errorf("drop schema %s: %v", schema, err)
		}
	})
	t.Cleanup(func() { db.Close() })
	return db
}

// count runs a COUNT query.
func count(t *testing.T, db *sql.DB, query string, args ...any) int {
	t.Helper()

	var n int
	if err := db.QueryRowContext(t.Context(), query, args...).Scan(&n); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
	return n
}

// serve sends one GET through the handler the service serves, without the
// bearer check.
func serve(t *testing.T, db *sql.DB, target string) any {
	t.Helper()

	store := catalogue.NewStore(db)
	rec := httptest.NewRecorder()
	httpapi.New(store, store).ServeHTTP(rec, httptest.NewRequest(http.MethodGet, target, nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("GET %s: status = %d, want 200: %s", target, rec.Code, rec.Body)
	}
	var v any
	if err := json.Unmarshal(rec.Body.Bytes(), &v); err != nil {
		t.Fatalf("decode %s: %v", rec.Body, err)
	}
	return v
}

func TestPrepareSeedsTheSkuBatchExample(t *testing.T) {
	db := freshDB(t)
	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("prepare: %v", err)
	}

	// Every value the SkuBatch example gives the two SKUs, except that the
	// stock is 1000 for each and neither carries an option.
	const want = `{
	  "items": [
	    {
	      "sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d",
	      "product_id": "019df242-3b00-7b38-a574-35b288b2eef2",
	      "shop_id": "shop_42",
	      "sku_code": "APN0MTS",
	      "name": "A Pretty necklace",
	      "description": "Hand-made silver pendant on a fine chain.",
	      "price": {"amount": "24.0000", "currency": "GBP"},
	      "available_quantity": 1000,
	      "options": []
	    },
	    {
	      "sku_id": "019dfdbc-4f70-7952-bc65-165ee40433e7",
	      "product_id": "019dfdbc-4f70-7746-b01b-05c48c3c3156",
	      "shop_id": "shop_7",
	      "sku_code": "BWS0",
	      "name": "Beeswax Wrap Set",
	      "price": {"amount": "12.5000", "currency": "GBP"},
	      "available_quantity": 1000,
	      "options": []
	    }
	  ],
	  "missing": []
	}`
	var wantBody any
	if err := json.Unmarshal([]byte(want), &wantBody); err != nil {
		t.Fatal(err)
	}

	got := serve(t, db, "/v1/skus:batchGet?sku_ids="+wrapSku+"&sku_ids="+necklaceSku)
	// The order of the items is unspecified, so they compare by sku_id.
	if body, ok := got.(map[string]any); ok {
		if items, ok := body["items"].([]any); ok {
			sort.Slice(items, func(i, j int) bool {
				return skuID(items[i]) < skuID(items[j])
			})
		}
	}
	if !reflect.DeepEqual(got, wantBody) {
		gotJSON, _ := json.Marshal(got)
		t.Errorf("body = %s\nwant %s", gotJSON, want)
	}
}

// skuID reads the sku_id of one decoded item, or "" if it has none.
func skuID(item any) string {
	m, _ := item.(map[string]any)
	id, _ := m["sku_id"].(string)
	return id
}

func TestPrepareSeedsActiveProducts(t *testing.T) {
	db := freshDB(t)
	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("prepare: %v", err)
	}

	body, ok := serve(t, db, "/v1/products?page_size=100").(map[string]any)
	if !ok {
		t.Fatal("the product list is not an object")
	}
	items, _ := body["items"].([]any)
	got := map[string]string{}
	for _, it := range items {
		p, _ := it.(map[string]any)
		id, _ := p["id"].(string)
		status, _ := p["status"].(string)
		got[id] = status
	}
	want := map[string]string{necklaceProduct: "active", wrapProduct: "active"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("the active catalogue holds %v, want %v", got, want)
	}
}

func TestPrepareSeedsRowsTheSchemaDoesNotPolice(t *testing.T) {
	// The rules in docs/services/product.md and the ADRs that no constraint
	// enforces.
	db := freshDB(t)
	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("prepare: %v", err)
	}

	// The control: the seed wrote two products, so a check over no rows
	// cannot pass by default.
	if n := count(t, db, `SELECT COUNT(*) FROM products`); n != 2 {
		t.Fatalf("the seed wrote %d products, want 2", n)
	}

	checks := []struct {
		name  string
		query string
	}{
		{
			// ADR-0027.
			name: "a base_price that is not the lowest price among the product's SKUs",
			query: `SELECT COUNT(*) FROM products p
			         WHERE p.base_price IS DISTINCT FROM
			               (SELECT MIN(s.price) FROM skus s WHERE s.product_id = p.id)`,
		},
		{
			// docs/services/product.md: every product starts incomplete.
			name: "a history that does not start at incomplete",
			query: `SELECT COUNT(*) FROM products p
			         WHERE (SELECT h.status FROM product_status_history h
			                 WHERE h.product_id = p.id
			                 ORDER BY h.created_at, h.id LIMIT 1) IS DISTINCT FROM 'incomplete'`,
		},
		{
			name: "a history that does not end at active",
			query: `SELECT COUNT(*) FROM products p
			         WHERE (SELECT h.status FROM product_status_history h
			                 WHERE h.product_id = p.id
			                 ORDER BY h.created_at DESC, h.id DESC LIMIT 1) IS DISTINCT FROM 'active'`,
		},
		{
			// ADR-0026.
			name: "a code allocation in another shop than its SKU's product",
			query: `SELECT COUNT(*) FROM skus s
			          JOIN products p ON p.id = s.product_id
			          JOIN sku_codes c ON c.id = s.sku_code_id
			         WHERE c.shop_id <> p.shop_id`,
		},
		{
			// docs/services/product.md: a product with no attributes
			// carries at most one SKU.
			name:  "a product with more than one SKU",
			query: `SELECT COUNT(*) FROM (SELECT product_id FROM skus GROUP BY product_id HAVING COUNT(*) > 1) x`,
		},
		{
			name:  "a product that carries a label",
			query: `SELECT COUNT(*) FROM product_labels`,
		},
		{
			name:  "an SKU with no stock row",
			query: `SELECT COUNT(*) FROM skus s WHERE NOT EXISTS (SELECT 1 FROM sku_stock st WHERE st.sku_id = s.id)`,
		},
		{
			// ADR-0018.
			name:  "a row whose updated_at differs from its created_at",
			query: `SELECT (SELECT COUNT(*) FROM products WHERE updated_at <> created_at) + (SELECT COUNT(*) FROM sku_codes WHERE updated_at <> created_at) + (SELECT COUNT(*) FROM skus WHERE updated_at <> created_at) + (SELECT COUNT(*) FROM sku_stock WHERE updated_at <> created_at)`,
		},
	}
	for _, c := range checks {
		if n := count(t, db, c.query); n != 0 {
			t.Errorf("the seed holds %d of %s", n, c.name)
		}
	}
}

// snapshot reads every table the seed writes, as JSON text in a fixed
// order, so two snapshots are equal only if no row changed, appeared or
// went.
func snapshot(t *testing.T, db *sql.DB) map[string]string {
	t.Helper()

	orders := map[string]string{
		"products":               "id",
		"product_status_history": "id",
		"sku_codes":              "id",
		"skus":                   "id",
		"sku_stock":              "sku_id",
		"labels":                 "id",
		"label_aliases":          "id",
		"product_labels":         "product_id, label_id",
	}
	out := make(map[string]string, len(orders))
	for table, order := range orders {
		var rows sql.NullString
		query := "SELECT json_agg(t ORDER BY " + order + ")::text FROM " + table + " t"
		if err := db.QueryRowContext(t.Context(), query).Scan(&rows); err != nil {
			t.Fatalf("snapshot %s: %v", table, err)
		}
		out[table] = rows.String
	}
	return out
}

func TestPrepareSeedsOnceForEachDatabase(t *testing.T) {
	db := freshDB(t)
	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("first prepare: %v", err)
	}

	// Stock moves between the two starts, as a decrement would move it.
	if _, err := db.ExecContext(t.Context(),
		`UPDATE sku_stock SET available_quantity = 993, updated_at = now() WHERE sku_id = $1`, necklaceSku); err != nil {
		t.Fatalf("change stock: %v", err)
	}
	before := snapshot(t, db)
	if before["skus"] == "" || before["product_status_history"] == "" {
		t.Fatalf("the first start seeded nothing: %v", before)
	}

	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("second prepare: %v", err)
	}
	after := snapshot(t, db)
	for table, rows := range before {
		if after[table] != rows {
			t.Errorf("the second start changed %s\nfrom %s\nto   %s", table, rows, after[table])
		}
	}

	var q int
	if err := db.QueryRowContext(t.Context(),
		`SELECT available_quantity FROM sku_stock WHERE sku_id = $1`, necklaceSku).Scan(&q); err != nil {
		t.Fatal(err)
	}
	if q != 993 {
		t.Errorf("available_quantity = %d after the second start, want the 993 it held before", q)
	}
}

func TestPrepareWithoutTheSeedAddsNoRow(t *testing.T) {
	db := freshDB(t)
	if err := prepare(t.Context(), db, false); err != nil {
		t.Fatalf("prepare: %v", err)
	}

	// The migrations ran: goose records the latest schema version, and the
	// SKU tables exist, so the counts below read real tables.
	if v := count(t, db, `SELECT MAX(version_id) FROM goose_db_version`); v != 3 {
		t.Errorf("the schema is at version %d, want 3", v)
	}
	for _, table := range []string{"products", "product_status_history", "sku_codes", "skus", "sku_stock", "processed_events"} {
		if n := count(t, db, "SELECT COUNT(*) FROM "+table); n != 0 {
			t.Errorf("%s holds %d rows, want none", table, n)
		}
	}
	// goose never opened the seeds, so their version table does not exist.
	if n := count(t, db, `SELECT COUNT(*) FROM pg_tables WHERE schemaname = current_schema() AND tablename = 'goose_seed_version'`); n != 0 {
		t.Error("goose_seed_version exists, want no seed bookkeeping")
	}
}

func TestPrepareSeedsADatabaseMigratedWithoutIt(t *testing.T) {
	// A database that started without the seed takes it at a later start
	// that asks for it.
	db := freshDB(t)
	if err := prepare(t.Context(), db, false); err != nil {
		t.Fatalf("prepare without the seed: %v", err)
	}
	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("prepare with the seed: %v", err)
	}
	if n := count(t, db, `SELECT COUNT(*) FROM skus WHERE id IN ($1, $2)`, necklaceSku, wrapSku); n != 2 {
		t.Errorf("%d seeded SKUs exist, want 2", n)
	}
}

func TestSchemaDeletesStockWithTheSkuAndKeepsTheCode(t *testing.T) {
	// ADR-0026: deleting an SKU leaves its code allocation standing.
	db := freshDB(t)
	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("prepare: %v", err)
	}

	if _, err := db.ExecContext(t.Context(), `DELETE FROM skus WHERE id = $1`, necklaceSku); err != nil {
		t.Fatalf("delete the SKU: %v", err)
	}
	if n := count(t, db, `SELECT COUNT(*) FROM sku_stock WHERE sku_id = $1`, necklaceSku); n != 0 {
		t.Errorf("the deleted SKU keeps %d stock rows, want none", n)
	}
	if n := count(t, db, `SELECT COUNT(*) FROM sku_codes WHERE shop_id = 'shop_42' AND code = 'APN0MTS'`); n != 1 {
		t.Errorf("the deleted SKU's code has %d allocations, want 1", n)
	}
	// The control: the other SKU keeps its stock.
	if n := count(t, db, `SELECT COUNT(*) FROM sku_stock WHERE sku_id = $1`, wrapSku); n != 1 {
		t.Errorf("the other SKU has %d stock rows, want 1", n)
	}
}

func TestSchemaDeletesTheSkusWithTheProduct(t *testing.T) {
	db := freshDB(t)
	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("prepare: %v", err)
	}

	if _, err := db.ExecContext(t.Context(), `DELETE FROM products WHERE id = $1`, wrapProduct); err != nil {
		t.Fatalf("delete the product: %v", err)
	}
	if n := count(t, db, `SELECT COUNT(*) FROM skus WHERE id = $1`, wrapSku); n != 0 {
		t.Errorf("the deleted product keeps %d SKUs, want none", n)
	}
	if n := count(t, db, `SELECT COUNT(*) FROM sku_stock WHERE sku_id = $1`, wrapSku); n != 0 {
		t.Errorf("the deleted product's SKU keeps %d stock rows, want none", n)
	}
	if n := count(t, db, `SELECT COUNT(*) FROM sku_codes WHERE shop_id = 'shop_7' AND code = 'BWS0'`); n != 1 {
		t.Errorf("the deleted product's code has %d allocations, want 1", n)
	}
	// The control: the other product keeps its SKU.
	if n := count(t, db, `SELECT COUNT(*) FROM skus WHERE id = $1`, necklaceSku); n != 1 {
		t.Errorf("the other product has %d SKUs, want 1", n)
	}
}

func TestSchemaRejects(t *testing.T) {
	db := freshDB(t)
	if err := prepare(t.Context(), db, true); err != nil {
		t.Fatalf("prepare: %v", err)
	}

	cases := []struct {
		name string
		sql  string
	}{
		{
			name: "a second allocation of a code in one shop",
			sql:  `INSERT INTO sku_codes (shop_id, code) VALUES ('shop_42', 'APN0MTS')`,
		},
		{
			name: "a second SKU on one allocation",
			sql: `INSERT INTO skus (product_id, sku_code_id, price)
			      SELECT product_id, sku_code_id, price FROM skus WHERE id = '` + necklaceSku + `'`,
		},
		{
			name: "an allocation that an SKU holds going",
			sql:  `DELETE FROM sku_codes WHERE shop_id = 'shop_42' AND code = 'APN0MTS'`,
		},
		{
			name: "a second stock row for an SKU",
			sql:  `INSERT INTO sku_stock (sku_id, available_quantity) VALUES ('` + necklaceSku + `', 1)`,
		},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if _, err := db.ExecContext(t.Context(), c.sql); err == nil {
				t.Errorf("the schema accepted %s", c.name)
			}
		})
	}

	// The controls: one code in two shops, and a stock that goes below
	// zero, which the oversell needs (ADR-0005).
	if _, err := db.ExecContext(t.Context(), `INSERT INTO sku_codes (shop_id, code) VALUES ('shop_7', 'APN0MTS')`); err != nil {
		t.Errorf("the schema refused one code in two shops: %v", err)
	}
	if _, err := db.ExecContext(t.Context(),
		`UPDATE sku_stock SET available_quantity = -1 WHERE sku_id = $1`, wrapSku); err != nil {
		t.Errorf("the schema refused a negative stock: %v", err)
	}
}
