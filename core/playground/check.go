package playground

import (
	"encoding/json"
	"go/format"
)

const maxDiagnostics = 20

// Check parses and type-checks code with go/types, as the go command would
// (see typecheck.go), without running it.
// It returns a JSON array of {"line","col","msg"} objects ("[]" if OK).
func Check(code string) string {
	b, _ := json.Marshal(check(code))
	return string(b)
}

func check(code string) (diags []diagnostic) {
	return checkTypes(code)
}

// Format formats code with go/format (gofmt). If code has a syntax error,
// it is returned unchanged.
func Format(code string) string {
	out, err := format.Source([]byte(code))
	if err != nil {
		return code
	}
	return string(out)
}
