// Generate and parse UUIDs (github.com/google/uuid)
package main

import (
	"fmt"

	"github.com/google/uuid"
)

func main() {
	id := uuid.New()
	fmt.Println("length:", len(id.String()))
	fmt.Println("version:", id.Version())

	parsed, err := uuid.Parse("6ba7b810-9dad-11d1-80b4-00c04fd430c8")
	fmt.Println("parsed:", parsed, err)

	// Name-based UUID (v5) is deterministic
	fmt.Println("v5:", uuid.NewSHA1(uuid.NameSpaceURL, []byte("https://example.com")))
}

// Output:
// length: 36
// version: VERSION_4
// parsed: 6ba7b810-9dad-11d1-80b4-00c04fd430c8 <nil>
// v5: 4fd35a71-71ef-5a55-a9d9-aa75c889a6d0
