package playground

import "testing"

const benchSrc = "package main\n\nimport (\n\t\"fmt\"\n\t\"strings\"\n)\n\nfunc main() {\n\tfmt.Println(strings.ToUpper(\"hi\"))\n}\n"

func BenchmarkCheck(b *testing.B) {
	for i := 0; i < b.N; i++ {
		Check(benchSrc)
	}
}

func BenchmarkComplete(b *testing.B) {
	Complete("", "fmt.P")
	for i := 0; i < b.N; i++ {
		Complete(benchSrc, "\tfmt.P")
	}
}
