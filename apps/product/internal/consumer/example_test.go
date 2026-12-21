package consumer

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// eventsContract holds the example message each test body starts from, so
// no test writes an order.accepted by hand (ADR-0015).
const eventsContract = "../../../../contracts/events.md"

// example returns the order.accepted example message in contracts/events.md:
// the json block under "#### Example" in the section "### `order.accepted`".
func example(t *testing.T) map[string]any {
	t.Helper()
	text, err := os.ReadFile(eventsContract)
	if err != nil {
		t.Fatalf("read the events contract: %v", err)
	}
	lines := strings.Split(string(text), "\n")
	rest := after(t, lines, "### `order.accepted`")
	for i, l := range rest {
		if strings.HasPrefix(l, "### ") {
			rest = rest[:i]
			break
		}
	}
	rest = after(t, rest, "#### Example")
	rest = after(t, rest, "```json")
	for i, l := range rest {
		if l == "```" {
			var msg map[string]any
			if err := json.Unmarshal([]byte(strings.Join(rest[:i], "\n")), &msg); err != nil {
				t.Fatalf("the order.accepted example is not JSON: %v", err)
			}
			return msg
		}
	}
	t.Fatal("the order.accepted example has no end to its json block")
	return nil
}

// after returns the lines that follow the first that equals line.
func after(t *testing.T, lines []string, line string) []string {
	t.Helper()
	for i, l := range lines {
		if l == line {
			return lines[i+1:]
		}
	}
	t.Fatalf("%s has no line %q in the order.accepted section", eventsContract, line)
	return nil
}

// data returns the data object of msg.
func data(msg map[string]any) map[string]any {
	return msg["data"].(map[string]any)
}

// firstLine returns the first entry of the lines of msg.
func firstLine(msg map[string]any) map[string]any {
	return data(msg)["lines"].([]any)[0].(map[string]any)
}

// body returns the example message, changed by edit, as JSON.
func body(t *testing.T, edit func(msg map[string]any)) string {
	t.Helper()
	msg := example(t)
	if edit != nil {
		edit(msg)
	}
	out, err := json.Marshal(msg)
	if err != nil {
		t.Fatal(err)
	}
	return string(out)
}
