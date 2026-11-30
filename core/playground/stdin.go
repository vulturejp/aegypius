package playground

import "os"

// SendInput sends text (usually a line ending in "\n") to the running
// program's standard input and echoes it to the output, like a terminal.
// It reports false if no program is running or its input is closed.
func SendInput(text string) bool {
	stateMu.Lock()
	st := current
	var f *os.File
	if st != nil {
		f = st.inputPipe
	}
	stateMu.Unlock()
	if f == nil {
		return false
	}
	if st.echo != nil {
		st.echo.Write([]byte(text))
	}
	st.pipeWait.Store(false) // the reader has data now
	_, err := f.WriteString(text)
	return err == nil
}

// CloseInput signals end of input (like Ctrl-D in a terminal).
func CloseInput() {
	stateMu.Lock()
	defer stateMu.Unlock()
	if current != nil && current.inputPipe != nil {
		current.inputPipe.Close()
		current.inputPipe = nil
	}
}

// IsWaitingForInput reports whether the running program is blocked reading
// standard input.
func IsWaitingForInput() bool {
	stateMu.Lock()
	st := current
	stateMu.Unlock()
	return st != nil && st.waiting()
}
