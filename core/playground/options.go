package playground

import (
	"errors"
	"strings"
	"unicode"
)

// RunOptions configures ExecuteWith. Create it with NewRunOptions.
type RunOptions struct {
	// TimeLimitSeconds is the maximum running time; 0 means no limit.
	// Time spent waiting for standard input is not counted.
	TimeLimitSeconds int
	// Args are the command-line arguments (os.Args[1:], flag.Parse), parsed
	// like a shell: spaces separate, quotes group, backslash escapes.
	Args string
	// WorkDir becomes the working directory while the program runs
	// (relative paths in os.Open, os.Create, … resolve against it).
	WorkDir string
	// Input is given to standard input before anything else.
	Input string
	// Interactive keeps standard input open for SendInput until CloseInput;
	// otherwise standard input ends after Input.
	Interactive bool
}

// NewRunOptions returns the defaults: a 5 second limit, no arguments, no
// working directory change, empty non-interactive input.
func NewRunOptions() *RunOptions {
	return &RunOptions{TimeLimitSeconds: int(Timeout.Seconds())}
}

// ProgramName is os.Args[0] for user programs.
const ProgramName = "prog"

// splitArgs splits a command line like a POSIX shell (without expansion).
func splitArgs(s string) ([]string, error) {
	var args []string
	var cur strings.Builder
	inArg := false
	var quote rune
	escaped := false
	for _, r := range s {
		switch {
		case escaped:
			cur.WriteRune(r)
			escaped = false
		case r == '\\' && quote != '\'':
			escaped, inArg = true, true
		case quote != 0:
			if r == quote {
				quote = 0
			} else {
				cur.WriteRune(r)
			}
		case r == '"' || r == '\'':
			quote, inArg = r, true
		case unicode.IsSpace(r):
			if inArg {
				args = append(args, cur.String())
				cur.Reset()
				inArg = false
			}
		default:
			cur.WriteRune(r)
			inArg = true
		}
	}
	if quote != 0 {
		return nil, errors.New("unterminated quote in arguments")
	}
	if inArg {
		args = append(args, cur.String())
	}
	return args, nil
}
