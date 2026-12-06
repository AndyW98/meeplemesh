package connector

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// CapError is returned when a request would go over a limit set on the settings page.
type CapError struct {
	Which string // "session_requests", "day_requests" or "day_tokens"
	Limit int
}

func (e *CapError) Error() string {
	switch e.Which {
	case "session_requests":
		return fmt.Sprintf("The MeepleMesh Connector's limit of %d requests per session was reached. "+
			"Restart the Connector or raise the limit on its settings page.", e.Limit)
	case "day_requests":
		return fmt.Sprintf("The MeepleMesh Connector's daily limit of %d requests was reached. "+
			"It resets at midnight, or raise the limit on the Connector's settings page.", e.Limit)
	default:
		return fmt.Sprintf("The MeepleMesh Connector's daily limit of %d tokens was reached. "+
			"It resets at midnight, or raise the limit on the Connector's settings page.", e.Limit)
	}
}

// UsageSnapshot is shown on the settings page, in the status endpoint and diagnostics.
type UsageSnapshot struct {
	SessionRequests int    `json:"session_requests"`
	Day             string `json:"day"`
	DayRequests     int    `json:"day_requests"`
	DayTokens       int    `json:"day_tokens"`
}

// Usage counts requests and tokens. Session counters start at zero on each launch; daily
// counters are saved to usage.json so a restart does not reset them.
type Usage struct {
	mu      sync.Mutex
	path    string
	now     func() time.Time
	session int
	day     string
	dayReq  int
	dayTok  int
}

// UsageFileName is the usage file inside the data folder.
const UsageFileName = "usage.json"

// OpenUsage loads the daily counters from dir ("" keeps them in memory only).
func OpenUsage(dir string, now func() time.Time) *Usage {
	if now == nil {
		now = time.Now
	}
	u := &Usage{now: now}
	if dir != "" {
		u.path = filepath.Join(dir, UsageFileName)
		if data, err := os.ReadFile(u.path); err == nil {
			var s UsageSnapshot
			if json.Unmarshal(data, &s) == nil {
				u.day, u.dayReq, u.dayTok = s.Day, s.DayRequests, s.DayTokens
			}
		}
	}
	u.rollover()
	return u
}

func (u *Usage) today() string { return u.now().Format("2006-01-02") }

func (u *Usage) rollover() {
	if d := u.today(); d != u.day {
		u.day, u.dayReq, u.dayTok = d, 0, 0
	}
}

// Reserve checks the limits and counts one request. Requests already in flight count
// against the request caps, so parallel requests cannot overshoot them.
func (u *Usage) Reserve(s Settings) error {
	u.mu.Lock()
	defer u.mu.Unlock()
	u.rollover()
	if s.MaxRequestsPerSession > 0 && u.session >= s.MaxRequestsPerSession {
		return &CapError{Which: "session_requests", Limit: s.MaxRequestsPerSession}
	}
	if s.MaxRequestsPerDay > 0 && u.dayReq >= s.MaxRequestsPerDay {
		return &CapError{Which: "day_requests", Limit: s.MaxRequestsPerDay}
	}
	if s.MaxTokensPerDay > 0 && u.dayTok >= s.MaxTokensPerDay {
		return &CapError{Which: "day_tokens", Limit: s.MaxTokensPerDay}
	}
	u.session++
	u.dayReq++
	u.save()
	return nil
}

// AddTokens records tokens reported by the provider's "usage" field.
func (u *Usage) AddTokens(n int) {
	if n <= 0 {
		return
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	u.rollover()
	u.dayTok += n
	u.save()
}

// Snapshot returns the current counters.
func (u *Usage) Snapshot() UsageSnapshot {
	u.mu.Lock()
	defer u.mu.Unlock()
	u.rollover()
	return UsageSnapshot{SessionRequests: u.session, Day: u.day, DayRequests: u.dayReq, DayTokens: u.dayTok}
}

func (u *Usage) save() {
	if u.path == "" {
		return
	}
	data, _ := json.Marshal(UsageSnapshot{Day: u.day, DayRequests: u.dayReq, DayTokens: u.dayTok})
	_ = os.MkdirAll(filepath.Dir(u.path), 0o700)
	_ = writeFilePrivate(u.path, data)
}
