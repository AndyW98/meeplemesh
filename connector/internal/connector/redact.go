package connector

import (
	"fmt"
	"io"
	"regexp"
	"strings"
	"sync"
	"time"
)

// Redacted replaces every secret in logs, errors, diagnostics and forwarded bodies.
const Redacted = "[redacted]"

// Patterns that look like credentials even when the exact key is unknown (for example a
// key the provider echoes back partially, or a key typed into the wrong field).
var secretPatterns = []*regexp.Regexp{
	regexp.MustCompile(`(?i)(bearer\s+)[^\s"',;]+`),
	regexp.MustCompile(`\bsk-[A-Za-z0-9_\-*.]{6,}`),
	regexp.MustCompile(`(?i)("?(api[_-]?key|authorization|x-api-key|token)"?\s*[:=]\s*"?)[^\s"',;}]+`),
}

// Redactor removes known secret values and credential-like patterns from text.
type Redactor struct {
	mu      sync.RWMutex
	secrets map[string]struct{}
}

// NewRedactor returns an empty redactor.
func NewRedactor() *Redactor {
	return &Redactor{secrets: map[string]struct{}{}}
}

// Add registers a secret value. Very short values are ignored: replacing them would
// mangle unrelated text, and real provider keys are long.
func (r *Redactor) Add(secret string) {
	if len(secret) < 8 {
		return
	}
	r.mu.Lock()
	r.secrets[secret] = struct{}{}
	r.mu.Unlock()
}

// Remove forgets a secret value (after the key is deleted).
func (r *Redactor) Remove(secret string) {
	r.mu.Lock()
	delete(r.secrets, secret)
	r.mu.Unlock()
}

// String returns s with every known secret and credential-like pattern replaced.
func (r *Redactor) String(s string) string {
	r.mu.RLock()
	for secret := range r.secrets {
		s = strings.ReplaceAll(s, secret, Redacted)
	}
	r.mu.RUnlock()
	for _, re := range secretPatterns {
		s = re.ReplaceAllStringFunc(s, func(m string) string {
			sub := re.FindStringSubmatch(m)
			if len(sub) > 1 {
				return sub[1] + Redacted
			}
			return Redacted
		})
	}
	return s
}

// Bytes redacts known secrets only (not the patterns) in a body forwarded to TTS, so
// provider JSON is left intact apart from the key itself.
func (r *Redactor) Bytes(b []byte) []byte {
	r.mu.RLock()
	defer r.mu.RUnlock()
	if len(r.secrets) == 0 {
		return b
	}
	s := string(b)
	changed := false
	for secret := range r.secrets {
		if strings.Contains(s, secret) {
			s = strings.ReplaceAll(s, secret, Redacted)
			changed = true
		}
	}
	if !changed {
		return b
	}
	return []byte(s)
}

// Log is the Connector's minimal logger: one line per event, every line redacted, and
// the last lines kept in memory for the "Copy diagnostics" report. Request and response
// bodies, headers and keys are never logged.
type Log struct {
	mu    sync.Mutex
	out   io.Writer
	red   *Redactor
	ring  []string
	limit int
	now   func() time.Time
}

// NewLog writes redacted lines to out (may be nil) and keeps the last 200 in memory.
func NewLog(out io.Writer, red *Redactor) *Log {
	return &Log{out: out, red: red, limit: 200, now: time.Now}
}

// Printf logs one redacted line.
func (l *Log) Printf(format string, args ...any) {
	line := l.red.String(fmt.Sprintf(format, args...))
	line = strings.ReplaceAll(line, "\n", " ")
	stamped := l.now().Format("15:04:05") + " " + line
	l.mu.Lock()
	defer l.mu.Unlock()
	l.ring = append(l.ring, stamped)
	if len(l.ring) > l.limit {
		l.ring = l.ring[len(l.ring)-l.limit:]
	}
	if l.out != nil {
		fmt.Fprintln(l.out, stamped)
	}
}

// Lines returns a copy of the remembered lines.
func (l *Log) Lines() []string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return append([]string(nil), l.ring...)
}
