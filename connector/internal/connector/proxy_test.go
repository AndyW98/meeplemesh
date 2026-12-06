package connector

// MOCK: mock HTTPS upstreams only (see helpers_test.go).

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestChatForwardsWithInjectedKey(t *testing.T) {
	f := newFixture(t, nil, true)
	w := f.request("POST", "/v1/chat/completions", chatBody, map[string]string{
		"Authorization":    "Bearer tts-supplied-should-be-ignored",
		"X-Forwarded-Host": "evil.example",
		"X-Custom":         "from-tts",
	})
	if w.Code != 200 {
		t.Fatalf("status %d body %s", w.Code, w.Body.String())
	}
	req, body := f.rec.last()
	if got := req.Header.Get("Authorization"); got != "Bearer "+testKey {
		t.Fatalf("upstream Authorization = %q", got)
	}
	if req.URL.Path != "/v1/chat/completions" || req.Method != "POST" {
		t.Fatalf("upstream %s %s", req.Method, req.URL.Path)
	}
	for _, h := range []string{"X-Forwarded-Host", "X-Custom"} {
		if req.Header.Get(h) != "" {
			t.Fatalf("header %s from TTS was forwarded", h)
		}
	}
	if req.Header.Get("Content-Type") != "application/json" {
		t.Fatalf("content type %q", req.Header.Get("Content-Type"))
	}
	var sent map[string]any
	if err := json.Unmarshal([]byte(body), &sent); err != nil || sent["model"] != "model-a" {
		t.Fatalf("forwarded body %s", body)
	}
	if !strings.Contains(w.Body.String(), `"content":"OK"`) {
		t.Fatalf("reply %s", w.Body.String())
	}
	assertNoKey(t, "reply", w.Body.String())
	assertNoKey(t, "log", f.logBuf.String())
}

func TestChatProviderHeadersAndNamedProvider(t *testing.T) {
	f := newFixture(t, nil, true)
	_ = f.keys.Set("openrouter", testKey+"-OR")
	w := f.request("POST", "/p/openrouter/v1/chat/completions", chatBody, nil)
	if w.Code != 200 {
		t.Fatalf("status %d", w.Code)
	}
	req, _ := f.rec.last()
	if req.Header.Get("Authorization") != "Bearer "+testKey+"-OR" || req.Header.Get("X-Title") != "MeepleMesh" {
		t.Fatalf("headers %v", req.Header)
	}
}

func TestChatDefaultModelIsFilledIn(t *testing.T) {
	f := newFixture(t, nil, true)
	w := f.request("POST", "/v1/chat/completions", `{"messages":[{"role":"user","content":"hi"}]}`, nil)
	if w.Code != 200 {
		t.Fatalf("status %d %s", w.Code, w.Body.String())
	}
	_, body := f.rec.last()
	if !strings.Contains(body, `"model":"model-a"`) {
		t.Fatalf("body %s", body)
	}
}

func TestRefusesTTSChosenUpstreams(t *testing.T) {
	f := newFixture(t, nil, true)
	cases := []struct {
		name, method, target string
		headers              map[string]string
		want                 int
	}{
		{"unknown provider in path", "POST", "/p/evil.example/v1/chat/completions", nil, 404},
		{"provider not set up", "POST", "/p/custom/v1/chat/completions", nil, 404},
		{"other API path", "POST", "/v1/embeddings", nil, 404},
		{"absolute-form target", "POST", "http://evil.example/v1/chat/completions", map[string]string{"Host": "evil.example"}, 403},
		{"path traversal", "POST", "/p/../../v1/chat/completions", nil, 0},
		{"GET is not forwarded", "GET", "/v1/chat/completions", nil, 404},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			before := f.rec.count()
			req := chatBody
			var w *httptest.ResponseRecorder
			if c.headers != nil {
				// The Host header the client chose.
				r := mustReq(c.method, c.target, req)
				r.Host = c.headers["Host"]
				w = serve(f, r)
			} else {
				w = f.request(c.method, c.target, req, nil)
			}
			if (c.want == 0 && w.Code < 300) || (c.want != 0 && w.Code != c.want && !(c.want == 404 && w.Code == 405)) {
				t.Fatalf("status %d, want %d (%s)", w.Code, c.want, w.Body.String())
			}
			if f.rec.count() != before {
				t.Fatalf("request reached the upstream")
			}
		})
	}
	// Destination fields in the body are ignored: the request still goes to the fixed upstream.
	w := f.request("POST", "/v1/chat/completions",
		`{"model":"model-a","messages":[{"role":"user","content":"x"}],"base_url":"https://evil.example/v1","url":"https://evil.example"}`, nil)
	if w.Code != 200 {
		t.Fatalf("status %d", w.Code)
	}
	req, _ := f.rec.last()
	if !strings.HasPrefix(f.up.URL, "https://"+req.Host) {
		t.Fatalf("went to %s", req.Host)
	}
}

func TestCustomProviderMustBeHTTPS(t *testing.T) {
	for _, bad := range []string{"http://example.com/v1", "ftp://x/v1", "https://user:pw@example.com/v1",
		"https://example.com/v1?x=1", "https://example.com/v1#f", "example.com/v1", ""} {
		if _, err := ValidateUpstreamURL(bad); err == nil {
			t.Fatalf("%q accepted", bad)
		}
	}
	if u, err := ValidateUpstreamURL(" https://example.com/v1/ "); err != nil || u != "https://example.com/v1" {
		t.Fatalf("got %q %v", u, err)
	}
	s := DefaultSettings()
	s.Providers["custom"] = ProviderSettings{BaseURL: "http://example.com/v1"}
	if s.Validate() == nil {
		t.Fatal("http custom upstream accepted by Validate")
	}
}

func TestUpstreamCertificateIsVerified(t *testing.T) {
	// The default transport (used outside tests) must reject the mock server's
	// self-signed certificate.
	up, rec := mockUpstream(t, nil)
	keys := NewMemoryKeyStore()
	_ = keys.Set("openai", testKey)
	srv := NewServer(Options{Keys: keys, upstreamOverride: map[string]string{"openai": up.URL + "/v1"}})
	srv.SetPort(testPort)
	f := &fixture{handler: srv.Handler(), rec: rec}
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != http.StatusBadGateway || rec.count() != 0 {
		t.Fatalf("status %d, upstream saw %d requests", w.Code, rec.count())
	}
}

func TestRedirectsAreNotFollowed(t *testing.T) {
	f := newFixture(t, func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "https://evil.example/steal", http.StatusTemporaryRedirect)
	}, true)
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != http.StatusTemporaryRedirect || f.rec.count() != 1 {
		t.Fatalf("status %d count %d", w.Code, f.rec.count())
	}
}

func TestKeyRedactedFromUpstreamErrorsAndBodies(t *testing.T) {
	// A provider that echoes the key in a 401 and in a 200 body.
	status := 401
	f := newFixture(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_, _ = io.WriteString(w, `{"error":{"message":"Incorrect API key provided: `+testKey+`"}}`)
	}, true)
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != 401 || !strings.Contains(w.Body.String(), "upstream_auth") {
		t.Fatalf("status %d %s", w.Code, w.Body.String())
	}
	assertNoKey(t, "401 reply", w.Body.String())
	status = 400
	w = f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != 400 {
		t.Fatalf("status %d", w.Code)
	}
	assertNoKey(t, "400 reply", w.Body.String())
	if !strings.Contains(w.Body.String(), Redacted) {
		t.Fatalf("expected redaction marker: %s", w.Body.String())
	}
	status = 200
	w = f.request("POST", "/v1/chat/completions", chatBody, nil)
	assertNoKey(t, "200 reply", w.Body.String())
	assertNoKey(t, "log", f.logBuf.String())
	assertNoKey(t, "diagnostics", f.srv.Diagnostics())
	st := f.request("GET", "/meeplemesh/status", "", nil)
	assertNoKey(t, "status", st.Body.String())
}

func TestTimeout(t *testing.T) {
	release := make(chan struct{})
	f := newFixture(t, func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-release:
		case <-r.Context().Done():
		}
	}, true, func(s *Settings) { s.TimeoutSeconds = 1 })
	defer close(release)
	start := time.Now()
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != http.StatusGatewayTimeout || !strings.Contains(w.Body.String(), "upstream_timeout") {
		t.Fatalf("status %d %s", w.Code, w.Body.String())
	}
	if time.Since(start) > 5*time.Second {
		t.Fatalf("took %s", time.Since(start))
	}
	if got := f.srv.StatusSnapshot().Providers[0].LastProblem; got != "timeout" {
		t.Fatalf("last problem %q", got)
	}
}

func TestUnreachableUpstream(t *testing.T) {
	f := newFixture(t, nil, true)
	f.up.Close()
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != http.StatusBadGateway || !strings.Contains(w.Body.String(), "upstream_unreachable") {
		t.Fatalf("status %d %s", w.Code, w.Body.String())
	}
}

func TestNoKeyConfigured(t *testing.T) {
	f := newFixture(t, nil, false)
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != 401 || !strings.Contains(w.Body.String(), `"code":"no_key"`) || f.rec.count() != 0 {
		t.Fatalf("status %d %s", w.Code, w.Body.String())
	}
}

func TestMalformedRequests(t *testing.T) {
	f := newFixture(t, nil, true, func(s *Settings) { s.Providers["openai"] = ProviderSettings{} })
	cases := map[string]struct {
		body    string
		ctype   string
		status  int
		message string
	}{
		"not json":         {`{nope`, "application/json", 400, "not a JSON object"},
		"array":            {`[1,2]`, "application/json", 400, "not a JSON object"},
		"trailing data":    {chatBody + `{}`, "application/json", 400, "extra data"},
		"no messages":      {`{"model":"m"}`, "application/json", 400, "messages"},
		"empty messages":   {`{"model":"m","messages":[]}`, "application/json", 400, "messages"},
		"bad message":      {`{"model":"m","messages":["hi"]}`, "application/json", 400, "JSON object"},
		"model not text":   {`{"model":5,"messages":[{"role":"user"}]}`, "application/json", 400, "model"},
		"no model":         {`{"messages":[{"role":"user"}]}`, "application/json", 400, "No model"},
		"control in model": {`{"model":"a\u0001b","messages":[{"role":"user"}]}`, "application/json", 400, "model name"},
		"streaming":        {`{"model":"m","messages":[{"role":"user"}],"stream":true}`, "application/json", 400, "Streaming"},
		"bad stream":       {`{"model":"m","messages":[{"role":"user"}],"stream":"yes"}`, "application/json", 400, "stream"},
		"text/plain":       {chatBody, "text/plain", 415, "application/json"},
		"no content type":  {chatBody, "", 415, "application/json"},
		"too large":        {`{"model":"m","messages":[{"role":"user","content":"` + strings.Repeat("a", MaxRequestBody) + `"}]}`, "application/json", 413, "too large"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			hdr := map[string]string{"Content-Type": c.ctype}
			w := f.request("POST", "/v1/chat/completions", c.body, hdr)
			if w.Code != c.status || !strings.Contains(w.Body.String(), c.message) {
				t.Fatalf("status %d body %s", w.Code, w.Body.String())
			}
		})
	}
	if f.rec.count() != 0 {
		t.Fatalf("malformed requests reached the upstream")
	}
}

func TestSessionAndDailyCaps(t *testing.T) {
	f := newFixture(t, nil, true, func(s *Settings) {
		s.MaxRequestsPerSession = 2
	})
	for i := 0; i < 2; i++ {
		if w := f.request("POST", "/v1/chat/completions", chatBody, nil); w.Code != 200 {
			t.Fatalf("request %d: %d", i, w.Code)
		}
	}
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != 429 || !strings.Contains(w.Body.String(), "meeplemesh_cap_reached") || !strings.Contains(w.Body.String(), "per session") {
		t.Fatalf("status %d %s", w.Code, w.Body.String())
	}
	if f.rec.count() != 2 {
		t.Fatalf("upstream saw %d", f.rec.count())
	}
}

func TestDailyRequestAndTokenCapsResetAtMidnight(t *testing.T) {
	f := newFixture(t, nil, true, func(s *Settings) {
		s.MaxRequestsPerDay = 5
		s.MaxTokensPerDay = 10 // the mock reports 7 tokens per reply
	})
	for i := 0; i < 2; i++ {
		if w := f.request("POST", "/v1/chat/completions", chatBody, nil); w.Code != 200 {
			t.Fatalf("request %d: %d", i, w.Code)
		}
	}
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	if w.Code != 429 || !strings.Contains(w.Body.String(), "tokens") {
		t.Fatalf("token cap: %d %s", w.Code, w.Body.String())
	}
	*f.now = f.now.Add(24 * time.Hour)
	if w := f.request("POST", "/v1/chat/completions", chatBody, nil); w.Code != 200 {
		t.Fatalf("after midnight: %d", w.Code)
	}
	snap := f.srv.usage.Snapshot()
	if snap.DayRequests != 1 || snap.DayTokens != 7 || snap.SessionRequests != 3 {
		t.Fatalf("snapshot %+v", snap)
	}
}

func TestDailyCountersPersist(t *testing.T) {
	dir := t.TempDir()
	now := time.Date(2026, 12, 6, 9, 0, 0, 0, time.Local)
	clock := func() time.Time { return now }
	u := OpenUsage(dir, clock)
	s := DefaultSettings()
	s.MaxRequestsPerDay = 2
	if u.Reserve(s) != nil || u.Reserve(s) != nil {
		t.Fatal("reserve failed")
	}
	u.AddTokens(42)
	u2 := OpenUsage(dir, clock)
	if err := u2.Reserve(s); err == nil {
		t.Fatal("daily cap not kept across restart")
	}
	if snap := u2.Snapshot(); snap.SessionRequests != 0 || snap.DayTokens != 42 {
		t.Fatalf("snapshot %+v", snap)
	}
}
