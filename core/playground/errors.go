package playground

import (
	"errors"
	"fmt"
	"go/scanner"
	"regexp"
	"strconv"
	"strings"
)

// FileName is the name used for the user's program in messages.
const FileName = "prog.go"

// diagnostic is one positioned error message.
type diagnostic struct {
	File string `json:"file,omitempty"` // "" means the edited file / prog.go
	Line int    `json:"line"`
	Col  int    `json:"col"`
	Msg  string `json:"msg"`
}

func (d diagnostic) String() string {
	if d.Line == 0 {
		return d.Msg
	}
	file := d.File
	if file == "" {
		file = FileName
	}
	return fmt.Sprintf("%s:%d:%d: %s", file, d.Line, d.Col, d.Msg)
}

// Yaegi positions look like "5:2: msg" or "_.go:5:2: msg".
var posRE = regexp.MustCompile(`^(?:([^\s:]*\.go):)?(\d+):(\d+): (.*)$`)

func splitErrors(err error) []diagnostic {
	var list scanner.ErrorList
	if errors.As(err, &list) {
		out := make([]diagnostic, 0, len(list))
		for _, e := range list {
			out = append(out, diagnostic{Line: e.Pos.Line, Col: e.Pos.Column, Msg: e.Msg})
		}
		return out
	}
	var out []diagnostic
	for _, line := range strings.Split(strings.TrimSpace(err.Error()), "\n") {
		out = append(out, parseDiagnostic(line))
	}
	return out
}

func parseDiagnostic(s string) diagnostic {
	s = strings.TrimSpace(s)
	m := posRE.FindStringSubmatch(s)
	if m == nil {
		return diagnostic{Msg: s}
	}
	file := m[1]
	if file == "_.go" || file == FileName {
		file = ""
	}
	l, _ := strconv.Atoi(m[2])
	c, _ := strconv.Atoi(m[3])
	return diagnostic{File: file, Line: l, Col: c, Msg: m[4]}
}
