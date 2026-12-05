package playground

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"strconv"
)

// SQLite for user programs: database/sql runs natively (the host's
// package), so a driver registered here is the one programs get with
//
//	db, err := sql.Open("sqlite", "data.db")
//
// modernc.org/sqlite is pure Go (no cgo) but uses unsafe and syscall,
// which user code may not import: it is compiled into the core instead of
// being downloaded and interpreted.
import _ "modernc.org/sqlite"

// builtinPkgs are packages compiled into the core for their init (a
// database/sql driver). Programs copied from elsewhere often import them
// for that (import _ "modernc.org/sqlite"): such a blank import is
// accepted and does nothing more, and they are never downloaded.
var builtinPkgs = map[string]bool{
	"modernc.org/sqlite": true,
}

func isBuiltin(p string) bool { return builtinPkgs[p] }

// builtinTypesPackage is what the type checker sees for a built-in package:
// an empty package (only a blank import makes sense).
func builtinTypesPackage(p string) *types.Package {
	pkg := types.NewPackage(p, "sqlite")
	pkg.MarkComplete()
	return pkg
}

// builtinImport is an import of a built-in package in a file.
type builtinImport struct {
	spec  *ast.ImportSpec
	decl  *ast.GenDecl
	path  string
	blank bool
}

func builtinImports(fset *token.FileSet, f *ast.File) []builtinImport {
	var out []builtinImport
	for _, d := range f.Decls {
		gd, ok := d.(*ast.GenDecl)
		if !ok || gd.Tok != token.IMPORT {
			continue
		}
		for _, s := range gd.Specs {
			is := s.(*ast.ImportSpec)
			p, _ := strconv.Unquote(is.Path.Value)
			if isBuiltin(p) {
				out = append(out, builtinImport{spec: is, decl: gd, path: p, blank: is.Name != nil && is.Name.Name == "_"})
			}
		}
	}
	return out
}

// stripBuiltinImports blanks out the blank imports of built-in packages of
// a single-file program before it is loaded (the interpreter would look
// for their sources), keeping every other byte, so lines and columns stay.
func stripBuiltinImports(code string) string {
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, FileName, code, parser.ImportsOnly)
	if err != nil || f == nil {
		return code
	}
	b := []byte(code)
	blankOut := func(from, to token.Pos) {
		for i := fset.Position(from).Offset; i < fset.Position(to).Offset && i < len(b); i++ {
			if b[i] != '\n' {
				b[i] = ' '
			}
		}
	}
	for _, im := range builtinImports(fset, f) {
		if !im.blank {
			continue
		}
		if im.decl.Lparen.IsValid() {
			blankOut(im.spec.Pos(), im.spec.End())
		} else {
			blankOut(im.decl.Pos(), im.decl.End()) // import _ "modernc.org/sqlite"
		}
	}
	return string(b)
}

// checkBuiltinImports refuses what cannot work with a built-in package:
// using it by name (its API is not available, only its driver), or, in a
// project, importing it at all (the project's files are loaded as saved).
func checkBuiltinImports(code, file string, project bool) *Result {
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, file, code, parser.ImportsOnly)
	if err != nil || f == nil {
		return nil
	}
	for _, im := range builtinImports(fset, f) {
		var msg string
		switch {
		case !im.blank:
			msg = fmt.Sprintf("%s is built into this app as a database/sql driver: import it as _ (or not at all) and use sql.Open(\"sqlite\", ...)", im.path)
		case project:
			msg = fmt.Sprintf("%s is built into this app: remove this import and use sql.Open(\"sqlite\", ...) from database/sql", im.path)
		default:
			continue
		}
		pos := fset.Position(im.spec.Path.Pos())
		d := diagnostic{File: file, Line: pos.Line, Col: pos.Column, Msg: msg}
		return &Result{Status: "error", ErrorFile: file, ErrorLine: d.Line, ErrorColumn: d.Col, ErrorMessage: d.Msg,
			Output: d.String() + "\n\nGo build failed.\n"}
	}
	return nil
}
