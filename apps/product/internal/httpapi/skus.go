package httpapi

import (
	"context"
	"fmt"
	"net/http"
	"net/url"

	"github.com/google/uuid"
	"github.com/mookle/fennel/apps/product/internal/catalogue"
	"github.com/mookle/fennel/apps/product/internal/money"
)

// skuResolver is the part of catalogue.Store that GET /v1/skus:batchGet
// needs. It returns the SKUs among ids that exist, each once.
type skuResolver interface {
	ResolveSkus(ctx context.Context, ids []uuid.UUID) ([]catalogue.ResolvedSku, error)
}

// maxBatchSkuIDs is the contract's bound on sku_ids. It counts the values
// sent, so a repeated id takes a slot each time it appears.
const maxBatchSkuIDs = 100

// batchGetSkus serves GET /v1/skus:batchGet.
type batchGetSkus struct {
	store skuResolver
}

func (h batchGetSkus) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	ids, details := parseSkuIDs(r.URL.Query())
	if len(details) > 0 {
		writeError(w, r, http.StatusBadRequest, codeInvalidRequest,
			"the query parameters are invalid", details...)
		return
	}

	// An id sent more than once is asked for, and answered, once.
	ids = distinct(ids)
	skus, err := h.store.ResolveSkus(r.Context(), ids)
	if err != nil {
		writeInternal(w, r, err)
		return
	}

	// Both arrays go out empty rather than null when they hold nothing.
	body := skuBatchJSON{
		Items:   make([]resolvedSkuJSON, 0, len(skus)),
		Missing: make([]uuid.UUID, 0),
	}
	found := make(map[uuid.UUID]bool, len(skus))
	for _, s := range skus {
		if found[s.SkuID] {
			continue
		}
		found[s.SkuID] = true
		body.Items = append(body.Items, toResolvedSkuJSON(s))
	}
	for _, id := range ids {
		if !found[id] {
			body.Missing = append(body.Missing, id)
		}
	}
	writeJSON(w, r, http.StatusOK, body)
}

// distinct returns ids with each repeat after the first removed, in the
// order the ids first appear.
func distinct(ids []uuid.UUID) []uuid.UUID {
	seen := make(map[uuid.UUID]bool, len(ids))
	out := make([]uuid.UUID, 0, len(ids))
	for _, id := range ids {
		if !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	return out
}

// parseSkuIDs reads the repeated sku_ids parameter, and names every reason it
// rejects it: no values, more than maxBatchSkuIDs values, or a value that is
// not a UUID.
func parseSkuIDs(params url.Values) ([]uuid.UUID, []string) {
	values := params["sku_ids"]
	if len(values) == 0 {
		return nil, []string{"sku_ids is required"}
	}
	if len(values) > maxBatchSkuIDs {
		return nil, []string{fmt.Sprintf("sku_ids has %d values, more than %d", len(values), maxBatchSkuIDs)}
	}

	ids := make([]uuid.UUID, 0, len(values))
	var details []string
	for _, v := range values {
		id, err := uuid.Parse(v)
		if err != nil {
			details = append(details, fmt.Sprintf("sku_ids %q is not a UUID", v))
			continue
		}
		ids = append(ids, id)
	}
	if len(details) > 0 {
		return nil, details
	}
	return ids, nil
}

// skuBatchJSON is the 200 body of GET /v1/skus:batchGet.
type skuBatchJSON struct {
	Items   []resolvedSkuJSON `json:"items"`
	Missing []uuid.UUID       `json:"missing"`
}

// resolvedSkuJSON is the contract's ResolvedSku schema. description is
// optional in the contract, so an SKU whose product has none leaves it out.
type resolvedSkuJSON struct {
	SkuID             uuid.UUID            `json:"sku_id"`
	ProductID         uuid.UUID            `json:"product_id"`
	ShopID            string               `json:"shop_id"`
	SkuCode           string               `json:"sku_code"`
	Name              string               `json:"name"`
	Description       string               `json:"description,omitempty"`
	Price             money.Money          `json:"price"`
	AvailableQuantity int                  `json:"available_quantity"`
	Options           []resolvedOptionJSON `json:"options"`
}

// resolvedOptionJSON is one entry of ResolvedSku's options.
type resolvedOptionJSON struct {
	Attribute string `json:"attribute"`
	Value     string `json:"value"`
}

// toResolvedSkuJSON maps a resolved SKU to the wire. An SKU with no options
// carries an empty array, not null.
func toResolvedSkuJSON(s catalogue.ResolvedSku) resolvedSkuJSON {
	out := resolvedSkuJSON{
		SkuID:             s.SkuID,
		ProductID:         s.ProductID,
		ShopID:            s.ShopID,
		SkuCode:           s.SkuCode,
		Name:              s.Name,
		Description:       s.Description,
		Price:             s.Price,
		AvailableQuantity: s.AvailableQuantity,
		Options:           make([]resolvedOptionJSON, 0, len(s.Options)),
	}
	for _, o := range s.Options {
		out.Options = append(out.Options, resolvedOptionJSON{Attribute: o.Attribute, Value: o.Value})
	}
	return out
}
