// Package seeds embeds the demo catalogue, so the service binary can seed a
// database it has just migrated.
//
// Each seed is a goose migration that holds rows rather than schema. The
// service applies them with a goose provider of their own, which records
// them in the table SeedVersionTable rather than in goose's default, so the
// seeds and the schema keep separate versions and goose applies each seed
// once for each database.
package seeds

import "embed"

// SeedVersionTable is where goose records the seeds it has applied.
const SeedVersionTable = "goose_seed_version"

// FS holds every seed in this directory.
//
//go:embed *.sql
var FS embed.FS
