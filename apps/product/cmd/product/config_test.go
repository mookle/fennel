package main

import (
	"slices"
	"strings"
	"testing"

	"github.com/mookle/fennel/apps/product/internal/httpapi"
)

func TestLoadConfig(t *testing.T) {
	cfg, err := loadConfig([]string{
		"PATH=/usr/bin",
		"FENNEL_PRODUCT_DSN=postgres://product@db/product",
		"FENNEL_PRODUCT_TOKEN_CART=cart-token",
		"FENNEL_PRODUCT_TOKEN_DEV=dev=token",
		"FENNEL_PRODUCT_AMQP_URL= amqp://product:secret@rabbitmq:5672 ",
	})
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}

	if cfg.DSN != "postgres://product@db/product" {
		t.Errorf("DSN = %q", cfg.DSN)
	}
	if cfg.Addr != ":8080" {
		t.Errorf("Addr = %q, want the default :8080", cfg.Addr)
	}
	if cfg.AMQPURL != "amqp://product:secret@rabbitmq:5672" {
		t.Errorf("AMQPURL = %q, want the value without its surrounding whitespace", cfg.AMQPURL)
	}

	// A token can hold an equals sign, because only the first one splits
	// the name from the value.
	want := []httpapi.Caller{
		{Name: "cart", Token: "cart-token"},
		{Name: "dev", Token: "dev=token"},
	}
	if !slices.Equal(cfg.Callers, want) {
		t.Errorf("Callers = %v, want %v", cfg.Callers, want)
	}
}

func TestLoadConfigReadsTheAddress(t *testing.T) {
	cfg, err := loadConfig([]string{
		"FENNEL_PRODUCT_DSN=postgres://product@db/product",
		"FENNEL_PRODUCT_ADDR=127.0.0.1:9000",
		"FENNEL_PRODUCT_TOKEN_CART=cart-token",
		amqpURL,
	})
	if err != nil {
		t.Fatalf("loadConfig: %v", err)
	}
	if cfg.Addr != "127.0.0.1:9000" {
		t.Errorf("Addr = %q, want 127.0.0.1:9000", cfg.Addr)
	}
}

// amqpURL is a valid broker URL variable, for the tests that are not about
// it.
const amqpURL = "FENNEL_PRODUCT_AMQP_URL=amqp://product:secret@rabbitmq:5672"

func TestLoadConfigRejects(t *testing.T) {
	const dsn = "FENNEL_PRODUCT_DSN=postgres://product@db/product"
	const token = "FENNEL_PRODUCT_TOKEN_CART=cart-token"

	cases := []struct {
		name    string
		environ []string
		want    []string
	}{
		{
			name:    "an unset DSN",
			environ: []string{token, amqpURL},
			want:    []string{"FENNEL_PRODUCT_DSN is unset"},
		},
		{
			name:    "no caller at all",
			environ: []string{dsn, amqpURL},
			want:    []string{"no FENNEL_PRODUCT_TOKEN_* variable is set"},
		},
		{
			name:    "an empty token",
			environ: []string{dsn, amqpURL, "FENNEL_PRODUCT_TOKEN_CART="},
			want:    []string{"FENNEL_PRODUCT_TOKEN_CART is empty"},
		},
		{
			name:    "a variable that names no caller",
			environ: []string{dsn, amqpURL, "FENNEL_PRODUCT_TOKEN_=a-token"},
			want:    []string{"FENNEL_PRODUCT_TOKEN_ names no caller"},
		},
		{
			name: "two callers that share a token",
			environ: []string{dsn, amqpURL,
				"FENNEL_PRODUCT_TOKEN_CART=same", "FENNEL_PRODUCT_TOKEN_DEV=same"},
			want: []string{`FENNEL_PRODUCT_TOKEN_DEV holds the token of caller "cart"`},
		},
		{
			// Every problem reports at once, so a broken environment takes
			// one restart to fix rather than one per variable.
			name:    "every problem at once",
			environ: []string{"FENNEL_PRODUCT_TOKEN_CART="},
			want: []string{"FENNEL_PRODUCT_TOKEN_CART is empty", "FENNEL_PRODUCT_DSN is unset",
				"FENNEL_PRODUCT_AMQP_URL is unset"},
		},
		{
			name:    "an unset broker URL",
			environ: []string{dsn, token},
			want:    []string{"FENNEL_PRODUCT_AMQP_URL is unset, empty or only whitespace"},
		},
		{
			name:    "an empty broker URL",
			environ: []string{dsn, token, "FENNEL_PRODUCT_AMQP_URL="},
			want:    []string{"FENNEL_PRODUCT_AMQP_URL is unset, empty or only whitespace"},
		},
		{
			name:    "a broker URL of only whitespace",
			environ: []string{dsn, token, "FENNEL_PRODUCT_AMQP_URL= \t "},
			want:    []string{"FENNEL_PRODUCT_AMQP_URL is unset, empty or only whitespace"},
		},
		{
			name:    "a broker URL that is not an AMQP URL",
			environ: []string{dsn, token, "FENNEL_PRODUCT_AMQP_URL=http://product:secret@rabbitmq:5672"},
			want:    []string{"FENNEL_PRODUCT_AMQP_URL is not an AMQP URL"},
		},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, err := loadConfig(c.environ)
			if err == nil {
				t.Fatal("loadConfig succeeded, want an error")
			}
			for _, w := range c.want {
				if !strings.Contains(err.Error(), w) {
					t.Errorf("error %q does not mention %q", err, w)
				}
			}
			// The broker URL holds the password, so no error repeats it.
			if strings.Contains(err.Error(), "secret") {
				t.Errorf("error %q holds the broker password", err)
			}
		})
	}
}

func TestLoadConfigReadsTheSeedSwitch(t *testing.T) {
	const dsn = "FENNEL_PRODUCT_DSN=postgres://product@db/product"
	const token = "FENNEL_PRODUCT_TOKEN_CART=cart-token"

	cases := []struct {
		name string
		seed []string
		want bool
	}{
		{"unset", nil, false},
		{"empty", []string{"FENNEL_PRODUCT_SEED="}, false},
		{"false", []string{"FENNEL_PRODUCT_SEED=false"}, false},
		{"true", []string{"FENNEL_PRODUCT_SEED=true"}, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			cfg, err := loadConfig(append([]string{dsn, token, amqpURL}, c.seed...))
			if err != nil {
				t.Fatalf("loadConfig: %v", err)
			}
			if cfg.Seed != c.want {
				t.Errorf("Seed = %v, want %v", cfg.Seed, c.want)
			}
		})
	}
}

func TestLoadConfigRejectsAnyOtherSeedValue(t *testing.T) {
	const dsn = "FENNEL_PRODUCT_DSN=postgres://product@db/product"
	const token = "FENNEL_PRODUCT_TOKEN_CART=cart-token"

	// The variable takes exactly true or false.
	for _, value := range []string{"TRUE", "True", "1", "yes", "on", " true", "true ", "false\t", "0"} {
		t.Run(value, func(t *testing.T) {
			_, err := loadConfig([]string{dsn, token, amqpURL, "FENNEL_PRODUCT_SEED=" + value})
			if err == nil {
				t.Fatal("loadConfig succeeded, want an error")
			}
			if !strings.Contains(err.Error(), "FENNEL_PRODUCT_SEED") {
				t.Errorf("error %q does not name FENNEL_PRODUCT_SEED", err)
			}
		})
	}
}
