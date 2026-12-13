package connector

// MOCK: every test in this package runs against mock upstreams (net/http/httptest TLS
// servers on 127.0.0.1) and an in-memory key store. No real provider, browser, OS
// credential store or Tabletop Simulator is involved. Results are "mocked", not "verified".

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

// testKey is a fake key with a recognisable shape (never a real key).
const testKey = "mmtest-0123456789abcdef-NOT-A-REAL-KEY"

const testPort = 47326

type upstreamRecord struct {
	mu       sync.Mutex
	requests []*http.Request
	bodies   []string
}

func (u *upstreamRecord) add(r *http.Request, body string) {
	u.mu.Lock()
	defer u.mu.Unlock()
	u.requests = append(u.requests, r)
	u.bodies = append(u.bodies, body)
}

func (u *upstreamRecord) count() int {
	u.mu.Lock()
	defer u.mu.Unlock()
	return len(u.requests)
}

func (u *upstreamRecord) last() (*http.Request, string) {
	u.mu.Lock()
	defer u.mu.Unlock()
	if len(u.requests) == 0 {
		return nil, ""
	}
	return u.requests[len(u.requests)-1], u.bodies[len(u.bodies)-1]
}

// MOCK: an HTTPS upstream. handler may be nil for a default chat completion reply.
func mockUpstream(t *testing.T, handler http.HandlerFunc) (*httptest.Server, *upstreamRecord) {
	t.Helper()
	rec := &upstreamRecord{}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		rec.add(r.Clone(r.Context()), string(body))
		if handler != nil {
			r.Body = io.NopCloser(bytes.NewReader(body))
			handler(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/v1/models":
			_, _ = io.WriteString(w, `{"data":[{"id":"model-b"},{"id":"model-a"}]}`)
		default:
			_, _ = io.WriteString(w, `{"id":"x","model":"model-a","choices":[{"message":{"role":"assistant","content":"OK"}}],"usage":{"total_tokens":7}}`)
		}
	}))
	t.Cleanup(srv.Close)
	return srv, rec
}

type fixture struct {
	srv      *Server
	handler  http.Handler
	up       *httptest.Server
	rec      *upstreamRecord
	keys     *MemoryKeyStore
	logBuf   *bytes.Buffer
	settings *SettingsFile
	auto     *fakeAutostart
	now      *time.Time
	// locked: requests carry no settings-code cookie (SA-3, #71). By default fixtures
	// act as a browser that was unlocked, so the other checks can be tested on their own.
	locked bool
}

type fakeAutostart struct {
	calls []bool
	fail  bool
}

func (f *fakeAutostart) Set(enabled bool) error {
	f.calls = append(f.calls, enabled)
	if f.fail {
		return io.ErrUnexpectedEOF
	}
	return nil
}

// newFixture: a Connector whose "openai" provider points at a mock HTTPS upstream, with a
// key stored unless withKey is false.
func newFixture(t *testing.T, handler http.HandlerFunc, withKey bool, mutate ...func(*Settings)) *fixture {
	t.Helper()
	up, rec := mockUpstream(t, handler)
	keys := NewMemoryKeyStore()
	if withKey {
		_ = keys.Set("openai", testKey)
	}
	set := DefaultSettings()
	set.Providers["openai"] = ProviderSettings{DefaultModel: "model-a"}
	for _, m := range mutate {
		m(&set)
	}
	settings := NewMemorySettings(set)
	now := time.Date(2026, 12, 6, 10, 0, 0, 0, time.Local)
	f := &fixture{up: up, rec: rec, keys: keys, logBuf: &bytes.Buffer{}, settings: settings, auto: &fakeAutostart{}, now: &now}
	red := NewRedactor()
	f.srv = NewServer(Options{
		Version: "1.2.3", Settings: settings, Keys: keys, Redactor: red,
		Log:       NewLog(f.logBuf, red),
		Usage:     OpenUsage("", func() time.Time { return *f.now }),
		Autostart: f.auto,
		Transport: up.Client().Transport,
		Now:       func() time.Time { return *f.now },
		upstreamOverride: map[string]string{
			"openai":     up.URL + "/v1",
			"openrouter": up.URL + "/v1",
		},
	})
	f.srv.SetPort(testPort)
	f.handler = f.srv.Handler()
	return f
}

// request builds a loopback request as TTS would send it.
func (f *fixture) request(method, target, body string, headers map[string]string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, strings.NewReader(body))
	req.RemoteAddr = "127.0.0.1:50000"
	req.Host = "127.0.0.1:47326"
	if body != "" && method == http.MethodPost {
		req.Header.Set("Content-Type", "application/json")
	}
	for k, v := range headers {
		if v == "" {
			req.Header.Del(k)
		} else {
			req.Header.Set(k, v)
		}
	}
	w := httptest.NewRecorder()
	f.handler.ServeHTTP(w, req)
	return w
}

const chatBody = `{"model":"model-a","messages":[{"role":"user","content":"hi"}],"stream":false}`

// assertNoKey fails if the test key appears in any of the texts.
func assertNoKey(t *testing.T, where string, texts ...string) {
	t.Helper()
	for _, s := range texts {
		if strings.Contains(s, testKey) || strings.Contains(s, testKey[:20]) {
			t.Fatalf("%s contains the key: %q", where, s)
		}
	}
}

func mustReq(method, target, body string) *http.Request {
	req := httptest.NewRequest(method, target, strings.NewReader(body))
	req.RemoteAddr = "127.0.0.1:50000"
	req.Header.Set("Content-Type", "application/json")
	return req
}

func serve(f *fixture, req *http.Request) *httptest.ResponseRecorder {
	if !f.locked {
		if _, err := req.Cookie(PresenceCookie); err != nil {
			f.srv.mu.Lock()
			req.AddCookie(&http.Cookie{Name: PresenceCookie, Value: f.srv.presence.session})
			f.srv.mu.Unlock()
		}
	}
	w := httptest.NewRecorder()
	f.handler.ServeHTTP(w, req)
	return w
}
