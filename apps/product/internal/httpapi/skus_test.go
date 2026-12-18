package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/mookle/fennel/apps/product/internal/catalogue"
)

// fakeSkus holds the SKUs that exist, and answers as the store does: the
// SKUs among the ids it is asked for, each once. It records the ids it
// receives.
type fakeSkus struct {
	skus   []catalogue.ResolvedSku
	err    error
	called bool
	got    []uuid.UUID
}

func (f *fakeSkus) ResolveSkus(_ context.Context, ids []uuid.UUID) ([]catalogue.ResolvedSku, error) {
	f.called = true
	f.got = ids
	if f.err != nil {
		return nil, f.err
	}
	var out []catalogue.ResolvedSku
	for _, s := range f.skus {
		if slices.Contains(ids, s.SkuID) {
			out = append(out, s)
		}
	}
	return out, nil
}

// getSkus serves one batch read through the routes New builds.
func getSkus(t *testing.T, store skuResolver, ids ...string) *httptest.ResponseRecorder {
	t.Helper()

	rec := httptest.NewRecorder()
	New(&fakeProducts{}, store).ServeHTTP(rec, httptest.NewRequest(http.MethodGet, skuIDsQuery(ids...), nil))
	return rec
}

// The SKUs of the contract's SkuBatch example, and the id it reports
// missing.
const (
	necklaceSku = "019df244-fa20-72b6-a1cf-300ff7354d1d"
	wrapSku     = "019dfdbc-4f70-7952-bc65-165ee40433e7"
	exampleGone = "019dfdbc-4f70-75fd-9edf-f8c045786f4a"
)

// exampleSkus returns the SKUs of the SkuBatch example as the store reads
// them.
func exampleSkus(t *testing.T) []catalogue.ResolvedSku {
	t.Helper()

	return []catalogue.ResolvedSku{
		{
			SkuID:             uuid.MustParse(necklaceSku),
			ProductID:         uuid.MustParse("019df242-3b00-7b38-a574-35b288b2eef2"),
			ShopID:            "shop_42",
			SkuCode:           "APN0MTS",
			Name:              "A Pretty necklace",
			Description:       "Hand-made silver pendant on a fine chain.",
			Price:             mustMoney(t, "24", "GBP"),
			AvailableQuantity: 3,
			Options:           []catalogue.ResolvedOption{{Attribute: "Material", Value: "Silver"}},
		},
		{
			SkuID:             uuid.MustParse(wrapSku),
			ProductID:         uuid.MustParse("019dfdbc-4f70-7746-b01b-05c48c3c3156"),
			ShopID:            "shop_7",
			SkuCode:           "BWS0",
			Name:              "Beeswax Wrap Set",
			Price:             mustMoney(t, "12.5", "GBP"),
			AvailableQuantity: 0,
		},
	}
}

// batch reads a 200 batch body as the wire carries it.
type batch struct {
	Items []struct {
		SkuID string `json:"sku_id"`
	} `json:"items"`
	Missing []string `json:"missing"`
}

func decodeBatch(t *testing.T, rec *httptest.ResponseRecorder) batch {
	t.Helper()

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", rec.Code, rec.Body)
	}
	var b batch
	if err := json.Unmarshal(rec.Body.Bytes(), &b); err != nil {
		t.Fatalf("decode %s: %v", rec.Body, err)
	}
	return b
}

// itemIDs lists the sku_id of each item, sorted, because the order of the
// items is unspecified.
func (b batch) itemIDs() []string {
	out := make([]string, len(b.Items))
	for i, it := range b.Items {
		out[i] = it.SkuID
	}
	slices.Sort(out)
	return out
}

// missingIDs lists the missing ids, sorted.
func (b batch) missingIDs() []string {
	out := slices.Clone(b.Missing)
	slices.Sort(out)
	return out
}

// skuIDsQuery builds a batchGet target with each id as one sku_ids value.
func skuIDsQuery(ids ...string) string {
	if len(ids) == 0 {
		return "/v1/skus:batchGet"
	}
	return "/v1/skus:batchGet?sku_ids=" + strings.Join(ids, "&sku_ids=")
}

// randomIDs returns n distinct lowercase hyphenated UUIDs.
func randomIDs(n int) []string {
	ids := make([]string, n)
	for i := range ids {
		ids[i] = uuid.NewString()
	}
	return ids
}

// repeatID returns id n times.
func repeatID(id string, n int) []string {
	ids := make([]string, n)
	for i := range ids {
		ids[i] = id
	}
	return ids
}

func TestBatchGetSkusWritesTheContractExample(t *testing.T) {
	// The store holds the SKUs of the contract's SkuBatch example, and the
	// request asks for them and for the id the example reports missing, so
	// the body must equal that example (ADR-0015). The example lists the
	// items in the order the store returns them.
	store := &fakeSkus{skus: exampleSkus(t)}
	rec := getSkus(t, store, necklaceSku, wrapSku, exampleGone)
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200: %s", rec.Code, rec.Body)
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/json" {
		t.Errorf("Content-Type = %q, want application/json", ct)
	}

	const example = `{
	  "items": [
	    {
	      "sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d",
	      "product_id": "019df242-3b00-7b38-a574-35b288b2eef2",
	      "shop_id": "shop_42",
	      "sku_code": "APN0MTS",
	      "name": "A Pretty necklace",
	      "description": "Hand-made silver pendant on a fine chain.",
	      "price": {"amount": "24.0000", "currency": "GBP"},
	      "available_quantity": 3,
	      "options": [{"attribute": "Material", "value": "Silver"}]
	    },
	    {
	      "sku_id": "019dfdbc-4f70-7952-bc65-165ee40433e7",
	      "product_id": "019dfdbc-4f70-7746-b01b-05c48c3c3156",
	      "shop_id": "shop_7",
	      "sku_code": "BWS0",
	      "name": "Beeswax Wrap Set",
	      "price": {"amount": "12.5000", "currency": "GBP"},
	      "available_quantity": 0,
	      "options": []
	    }
	  ],
	  "missing": ["019dfdbc-4f70-75fd-9edf-f8c045786f4a"]
	}`
	var want any
	if err := json.Unmarshal([]byte(example), &want); err != nil {
		t.Fatal(err)
	}
	if got := decode(t, rec); !reflect.DeepEqual(got, want) {
		t.Errorf("body = %s\nwant %s", rec.Body, example)
	}
}

func TestBatchGetSkusStatus(t *testing.T) {
	id := uuid.NewString()
	tests := []struct {
		name string
		ids  []string
		want int
	}{
		{"one id", []string{id}, http.StatusOK},
		{"100 distinct ids", randomIDs(100), http.StatusOK},
		{"100 copies of one id", repeatID(id, 100), http.StatusOK},
		{"101 distinct ids", randomIDs(101), http.StatusBadRequest},
		{"101 copies of one id", repeatID(id, 101), http.StatusBadRequest},
		{"no sku_ids", nil, http.StatusBadRequest},
		{"an empty value", []string{""}, http.StatusBadRequest},
		{"a value that is not a UUID", []string{id, "not-a-uuid"}, http.StatusBadRequest},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			rec := getSkus(t, &fakeSkus{}, tt.ids...)
			if rec.Code != tt.want {
				t.Fatalf("status = %d, want %d: %s", rec.Code, tt.want, rec.Body)
			}
			if tt.want != http.StatusBadRequest {
				return
			}
			body, ok := decode(t, rec).(map[string]any)
			if !ok || body["code"] != codeInvalidRequest {
				t.Errorf("body = %s, want an Error with code %q", rec.Body, codeInvalidRequest)
			}
		})
	}
}

func TestBatchGetSkusRejectsPost(t *testing.T) {
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, skuIDsQuery(uuid.NewString()), nil)
	New(&fakeProducts{}, &fakeSkus{}).ServeHTTP(rec, req)
	if rec.Code != http.StatusMethodNotAllowed {
		t.Errorf("status = %d, want 405", rec.Code)
	}
}

func TestParseSkuIDsNamesEveryBadValue(t *testing.T) {
	ids, details := parseSkuIDs(map[string][]string{"sku_ids": {"a", uuid.NewString(), "b"}})
	if ids != nil {
		t.Errorf("ids = %v, want nil", ids)
	}
	want := []string{`sku_ids "a" is not a UUID`, `sku_ids "b" is not a UUID`}
	if !reflect.DeepEqual(details, want) {
		t.Errorf("details = %q, want %q", details, want)
	}
}

func TestParseSkuIDsKeepsOrderAndDuplicates(t *testing.T) {
	a, b := uuid.New(), uuid.New()
	ids, details := parseSkuIDs(map[string][]string{"sku_ids": {a.String(), b.String(), a.String()}})
	if details != nil {
		t.Fatalf("details = %q, want none", details)
	}
	if want := []uuid.UUID{a, b, a}; !reflect.DeepEqual(ids, want) {
		t.Errorf("ids = %v, want %v", ids, want)
	}
}

func TestToResolvedSkuJSONLeavesOutAnEmptyDescription(t *testing.T) {
	out := toResolvedSkuJSON(catalogue.ResolvedSku{Price: mustMoney(t, "1", "GBP")})
	b, err := json.Marshal(out)
	if err != nil {
		t.Fatal(err)
	}
	var got map[string]any
	if err := json.Unmarshal(b, &got); err != nil {
		t.Fatal(err)
	}
	if _, ok := got["description"]; ok {
		t.Errorf("description present in %s, want absent", b)
	}
	if opts, ok := got["options"].([]any); !ok || len(opts) != 0 {
		t.Errorf("options = %v, want an empty array", got["options"])
	}
}

func TestBatchGetSkusSplitsTheIDsIntoItemsAndMissing(t *testing.T) {
	gone := uuid.NewString()
	store := &fakeSkus{skus: exampleSkus(t)}

	b := decodeBatch(t, getSkus(t, store, wrapSku, gone, necklaceSku))
	if got, want := b.itemIDs(), []string{necklaceSku, wrapSku}; !slices.Equal(got, want) {
		t.Errorf("items = %v, want %v", got, want)
	}
	if got, want := b.missingIDs(), []string{gone}; !slices.Equal(got, want) {
		t.Errorf("missing = %v, want %v", got, want)
	}
}

func TestBatchGetSkusAnswersARepeatedIDOnce(t *testing.T) {
	gone := uuid.NewString()
	store := &fakeSkus{skus: exampleSkus(t)}

	rec := getSkus(t, store, necklaceSku, gone, necklaceSku, gone, gone)
	b := decodeBatch(t, rec)
	if got, want := b.itemIDs(), []string{necklaceSku}; !slices.Equal(got, want) {
		t.Errorf("items = %v, want %v", got, want)
	}
	if got, want := b.missingIDs(), []string{gone}; !slices.Equal(got, want) {
		t.Errorf("missing = %v, want %v", got, want)
	}

	// The store is asked for each id once.
	want := []uuid.UUID{uuid.MustParse(necklaceSku), uuid.MustParse(gone)}
	if !slices.Equal(store.got, want) {
		t.Errorf("the store was asked for %v, want %v", store.got, want)
	}
}

func TestBatchGetSkusWritesEmptyArraysNotNull(t *testing.T) {
	store := &fakeSkus{skus: exampleSkus(t)}

	cases := []struct {
		name  string
		ids   []string
		empty string
	}{
		{"every id exists", []string{necklaceSku, wrapSku}, "missing"},
		{"no id exists", []string{uuid.NewString()}, "items"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			rec := getSkus(t, store, c.ids...)
			body, ok := decode(t, rec).(map[string]any)
			if !ok {
				t.Fatalf("body = %s, want an object", rec.Body)
			}
			if arr, ok := body[c.empty].([]any); !ok || len(arr) != 0 {
				t.Errorf("%s = %v in %s, want an empty array", c.empty, body[c.empty], rec.Body)
			}
		})
	}
}

func TestBatchGetSkusHidesAStoreError(t *testing.T) {
	store := &fakeSkus{err: errors.New("catalogue: query skus: password s3cret refused")}

	rec := getSkus(t, store, necklaceSku)
	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("status = %d, want 500: %s", rec.Code, rec.Body)
	}
	body, ok := decode(t, rec).(map[string]any)
	if !ok || body["code"] != codeInternal {
		t.Errorf("body = %s, want an Error with code %q", rec.Body, codeInternal)
	}
	if strings.Contains(rec.Body.String(), "s3cret") || strings.Contains(rec.Body.String(), "query skus") {
		t.Errorf("body = %s holds the cause", rec.Body)
	}
}

func TestBatchGetSkusAsksTheStoreNothingOnABadRequest(t *testing.T) {
	store := &fakeSkus{}

	rec := getSkus(t, store, "not-a-uuid")
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d, want 400: %s", rec.Code, rec.Body)
	}
	if store.called {
		t.Error("the store was asked, want no call")
	}
}
