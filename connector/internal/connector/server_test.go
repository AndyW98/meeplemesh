package connector

// MOCK: mock HTTPS upstreams, in-memory or temporary-file key stores (see helpers_test.go).

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestGuardRefusesNonLoopbackPeers(t *testing.T) {
	f := newFixture(t, nil, true)
	for _, addr := range []string{"192.168.1.20:5000", "10.0.0.1:1", "[2001:db8::1]:80", "garbage"} {
		r := mustReq("GET", "/meeplemesh/status", "")
		r.Host = "127.0.0.1:47326"
		r.RemoteAddr = addr
		if w := serve(f, r); w.Code != http.StatusForbidden {
			t.Fatalf("%s: status %d", addr, w.Code)
		}
	}
	for _, addr := range []string{"127.0.0.1:5000", "[::1]:5000"} {
		r := mustReq("GET", "/meeplemesh/status", "")
		r.Host = "127.0.0.1:47326"
		r.RemoteAddr = addr
		if w := serve(f, r); w.Code != http.StatusOK {
			t.Fatalf("%s: status %d", addr, w.Code)
		}
	}
}

func TestGuardRefusesForeignHostAndOrigin(t *testing.T) {
	f := newFixture(t, nil, true)
	for _, host := range []string{"evil.example:47326", "127.0.0.1:9999", "127.0.0.1", "attacker.127.0.0.1.nip.io:47326"} {
		r := mustReq("GET", "/meeplemesh/status", "")
		r.Host = host
		if w := serve(f, r); w.Code != http.StatusForbidden {
			t.Fatalf("host %s: status %d", host, w.Code)
		}
	}
	for _, host := range []string{"localhost:47326", "[::1]:47326"} {
		r := mustReq("GET", "/meeplemesh/status", "")
		r.Host = host
		if w := serve(f, r); w.Code != http.StatusOK {
			t.Fatalf("host %s: status %d", host, w.Code)
		}
	}
	w := f.request("POST", "/v1/chat/completions", chatBody, map[string]string{"Origin": "https://evil.example"})
	if w.Code != http.StatusForbidden || f.rec.count() != 0 {
		t.Fatalf("cross-origin chat: %d", w.Code)
	}
	w = f.request("GET", "/meeplemesh/status", "", map[string]string{"Sec-Fetch-Site": "cross-site"})
	if w.Code != http.StatusForbidden {
		t.Fatalf("cross-site fetch: %d", w.Code)
	}
	w = f.request("GET", "/meeplemesh/status", "", map[string]string{"Origin": "http://127.0.0.1:47326"})
	if w.Code != http.StatusOK {
		t.Fatalf("same origin: %d", w.Code)
	}
}

func TestListenLoopbackOnlyWithFallback(t *testing.T) {
	// Find two free ports, occupy the first, and check the Connector moves on.
	busy, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer busy.Close()
	busyPort := busy.Addr().(*net.TCPAddr).Port
	free, _ := net.Listen("tcp4", "127.0.0.1:0")
	freePort := free.Addr().(*net.TCPAddr).Port
	free.Close()

	l, port, err := ListenLoopback([]int{busyPort, freePort})
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	if port != freePort {
		t.Fatalf("port %d, want %d", port, freePort)
	}
	addr := l.Addr().(*net.TCPAddr)
	if !addr.IP.IsLoopback() || addr.IP.String() != "127.0.0.1" {
		t.Fatalf("bound to %s", addr.IP)
	}
	_, _, err = ListenLoopback([]int{busyPort})
	want := strconv.Itoa(busyPort) + ": in use by another program"
	if err == nil || !strings.Contains(err.Error(), want) {
		t.Fatalf("expected %q in the error, got %v", want, err)
	}
	if DefaultPort != CandidatePorts[0] {
		t.Fatal("default port must be the first candidate")
	}
}

func TestBindReasonAndHelp(t *testing.T) {
	cases := map[string]error{
		"in use by another program": fmt.Errorf("listen: %w", syscall.EADDRINUSE),
		"access denied (on Windows, possibly a reserved port range)": errors.New(
			"listen tcp4 127.0.0.1:47326: bind: An attempt was made to access a socket in a way forbidden by its access permissions."),
		"strange": errors.New("strange"),
	}
	for want, err := range cases {
		if got := BindReason(err); got != want {
			t.Errorf("BindReason(%v) = %q, want %q", err, got, want)
		}
	}
	if got := BindReason(errors.New("bind: Only one usage of each socket address is normally permitted.")); got != "in use by another program" {
		t.Errorf("windows in-use text: %q", got)
	}
	help := BindHelp(CandidatePorts)
	for _, s := range []string{"47326, 47327, 47328, 47329", "excludedportrange", "--port"} {
		if !strings.Contains(help, s) {
			t.Errorf("help lacks %q: %s", s, help)
		}
	}
	if _, _, err := ListenLoopback([]int{0, -1}); err == nil || err.Error() != "no port to try" {
		t.Errorf("no ports: %v", err)
	}
}

func TestFindRunningAndRealServer(t *testing.T) {
	f := newFixture(t, nil, true)
	l, port, err := ListenLoopback([]int{0, 47390, 47391, 47392})
	if err != nil {
		t.Skip("no free port")
	}
	f.srv.SetPort(port)
	server := &http.Server{Handler: f.srv.Handler()}
	go func() { _ = server.Serve(l) }()
	defer server.Close()
	p, st := FindRunning([]int{port}, time.Second)
	if p != port || st == nil || st.App != AppName || st.Version != "1.2.3" {
		t.Fatalf("found %d %+v", p, st)
	}
	// A real TCP request from 127.0.0.1 works end to end.
	resp, err := http.Post("http://127.0.0.1:"+strconv.Itoa(port)+"/v1/chat/completions", "application/json", strings.NewReader(chatBody))
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatalf("status %d %s", resp.StatusCode, body)
	}
}

func TestStatusHasFlagsButNoSecrets(t *testing.T) {
	f := newFixture(t, nil, true)
	w := f.request("GET", "/meeplemesh/status", "", nil)
	if w.Code != 200 {
		t.Fatalf("status %d", w.Code)
	}
	var st Status
	if err := json.Unmarshal(w.Body.Bytes(), &st); err != nil {
		t.Fatal(err)
	}
	if st.App != AppName || st.API != APIVersion || st.Version != "1.2.3" || st.KeyStore != "memory" {
		t.Fatalf("status %+v", st)
	}
	flags := map[string]bool{}
	for _, p := range st.Providers {
		flags[p.ID] = p.KeyConfigured
	}
	if !flags["openai"] || flags["openrouter"] {
		t.Fatalf("flags %v", flags)
	}
	if _, listed := flags["custom"]; listed {
		t.Fatal("custom listed without an address")
	}
	if st.SettingsURL != "http://127.0.0.1:47326/" {
		t.Fatalf("settings url %q", st.SettingsURL)
	}
	assertNoKey(t, "status", w.Body.String())
	if strings.Contains(strings.ToLower(w.Body.String()), "bearer") {
		t.Fatal("status mentions bearer")
	}
}

func TestCheckResults(t *testing.T) {
	status := 200
	f := newFixture(t, func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(status)
		_, _ = io.WriteString(w, `{"data":[{"id":"b"},{"id":"a"},{"id":"bad\u0001"},{"id":"a"}]}`)
	}, true)
	check := func(fresh bool) map[string]string {
		target := "/meeplemesh/check?provider=openai"
		if fresh {
			target += "&fresh=1"
		}
		w := f.request("GET", target, "", nil)
		var m map[string]string
		_ = json.Unmarshal(w.Body.Bytes(), &m)
		return m
	}
	if m := check(false); m["result"] != "ok" {
		t.Fatalf("%v", m)
	}
	req, _ := f.rec.last()
	if req.URL.Path != "/v1/models" || req.Header.Get("Authorization") != "Bearer "+testKey {
		t.Fatalf("check request %s %v", req.URL.Path, req.Header)
	}
	// Cached within the TTL.
	n := f.rec.count()
	check(false)
	if f.rec.count() != n {
		t.Fatal("check was not cached")
	}
	status = 401
	if m := check(true); m["result"] != "key_rejected" {
		t.Fatalf("%v", m)
	}
	if f.srv.StatusSnapshot().Providers[0].LastProblem != "key_rejected" {
		t.Fatal("last problem not recorded")
	}
	status = 404
	if m := check(true); m["result"] != "unverified" {
		t.Fatalf("%v", m)
	}
	status = 500
	if m := check(true); m["result"] != "provider_error" {
		t.Fatalf("%v", m)
	}
	f.up.Close()
	if m := check(true); m["result"] != "unreachable" {
		t.Fatalf("%v", m)
	}
	if m := f.request("GET", "/meeplemesh/check?provider=openrouter", "", nil); !strings.Contains(m.Body.String(), `"no_key"`) {
		t.Fatalf("%s", m.Body.String())
	}
	if m := f.request("GET", "/meeplemesh/check?provider=nope", "", nil); !strings.Contains(m.Body.String(), `"unknown_provider"`) {
		t.Fatalf("%s", m.Body.String())
	}
}

// MOCK: OpenRouter serves its model list without a key, so the check must ask GET /key.
func TestOpenRouterCheckVerifiesTheKey(t *testing.T) {
	keyStatus := 401
	f := newFixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/key" {
			w.WriteHeader(keyStatus)
			_, _ = io.WriteString(w, `{"data":{"label":"x"}}`)
			return
		}
		_, _ = io.WriteString(w, `{"data":[{"id":"b"},{"id":"a"}]}`)
	}, true)
	_ = f.keys.Set("openrouter", testKey)
	check := func(provider string) map[string]string {
		w := f.request("GET", "/meeplemesh/check?fresh=1&provider="+provider, "", nil)
		var m map[string]string
		_ = json.Unmarshal(w.Body.Bytes(), &m)
		return m
	}
	if m := check("openrouter"); m["result"] != "key_rejected" {
		t.Fatalf("bad key: %v", m)
	}
	req, _ := f.rec.last()
	if req.URL.Path != "/v1/key" || req.Header.Get("Authorization") != "Bearer "+testKey {
		t.Fatalf("key check request %s", req.URL.Path)
	}
	keyStatus = 200
	if m := check("openrouter"); m["result"] != "ok" {
		t.Fatalf("good key: %v", m)
	}
	if req, _ := f.rec.last(); req.URL.Path != "/v1/models" {
		t.Fatalf("models not listed after the key check: %s", req.URL.Path)
	}
	keyStatus = 404 // endpoint moved: fall back to the model list
	if m := check("openrouter"); m["result"] != "ok" {
		t.Fatalf("fallback: %v", m)
	}
	n := f.rec.count()
	if m := check("openai"); m["result"] != "ok" {
		t.Fatalf("openai: %v", m)
	}
	if req, _ := f.rec.last(); f.rec.count() != n+1 || req.URL.Path != "/v1/models" {
		t.Fatalf("openai should list models only, last %s", req.URL.Path)
	}
}

func TestParseModelIDsKeepsLargeLists(t *testing.T) {
	var b strings.Builder
	b.WriteString(`{"data":[`)
	for i := 0; i < MaxModels+5; i++ {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":"vendor/model-` + strconv.Itoa(100000+i) + `"}`)
	}
	b.WriteString(`]}`)
	got := parseModelIDs([]byte(b.String()))
	if len(got) != MaxModels || got[0] != "vendor/model-100000" {
		t.Fatalf("got %d ids, first %q", len(got), got[0])
	}
}

func TestModelsList(t *testing.T) {
	f := newFixture(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, `{"data":[{"id":"b"},{"id":"a"},{"id":"bad\u0001"},{"id":"a"},{"id":""}]}`)
	}, true)
	w := f.request("GET", "/meeplemesh/models", "", nil)
	var m struct {
		Provider string   `json:"provider"`
		Models   []string `json:"models"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &m); err != nil {
		t.Fatal(err)
	}
	if m.Provider != "openai" || strings.Join(m.Models, ",") != "a,b" {
		t.Fatalf("%+v", m)
	}
}

// --- settings page ---

func pageToken(t *testing.T, f *fixture) (string, string) {
	t.Helper()
	w := f.request("GET", "/", "", nil)
	if w.Code != 200 {
		t.Fatalf("page status %d", w.Code)
	}
	body := w.Body.String()
	i := strings.Index(body, `name="token" value="`)
	if i < 0 {
		t.Fatal("no token in page")
	}
	rest := body[i+len(`name="token" value="`):]
	return rest[:strings.IndexByte(rest, '"')], body
}

func postForm(f *fixture, path string, form url.Values, origin string) *http.Response {
	r := mustReq("POST", path, form.Encode())
	r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	r.Host = "127.0.0.1:47326"
	if origin != "" {
		r.Header.Set("Origin", origin)
	}
	return serve(f, r).Result()
}

// Browsers send "Origin: null" on form POSTs when the page's referrer policy is
// "no-referrer" (Fetch standard, "append a request Origin header"), and the guard
// rightly refuses a null origin. So the settings page must use a policy that keeps
// the origin on same-origin requests, or its own forms are refused (found in TTS
// testing, Connector 1.2.0).
func TestReferrerPolicyKeepsOriginOnOwnFormPosts(t *testing.T) {
	f := newFixture(t, nil, false)
	for _, path := range []string{"/", "/meeplemesh/status"} {
		if got := f.request("GET", path, "", nil).Header().Get("Referrer-Policy"); got != "same-origin" {
			t.Fatalf("%s: Referrer-Policy %q, want same-origin", path, got)
		}
	}
	// A null origin (sandboxed frames, data: pages) stays refused.
	token, _ := pageToken(t, f)
	form := url.Values{"provider": {"openai"}, "api_key": {testKey}, "token": {token}}
	if code := postForm(f, "/settings/save", form, "null").StatusCode; code != 403 {
		t.Fatalf("null origin: %d", code)
	}
}

func TestSettingsPageSavesKeyWithCSRFToken(t *testing.T) {
	f := newFixture(t, nil, false)
	token, page := pageToken(t, f)
	for _, want := range []string{"never enters Tabletop Simulator", "Copy diagnostics", "Start the Connector when I log in"} {
		if !strings.Contains(page, want) {
			t.Fatalf("page lacks %q", want)
		}
	}
	w := f.request("GET", "/", "", nil)
	csp := w.Header().Get("Content-Security-Policy")
	if !strings.Contains(csp, "frame-ancestors 'none'") || !strings.Contains(csp, "form-action 'self'") {
		t.Fatalf("csp %q", csp)
	}

	form := url.Values{"provider": {"openai"}, "api_key": {"  " + testKey + " "}, "default_model": {"model-z"},
		"timeout_s": {"90"}, "max_req_day": {"100"}}
	// No token: refused, nothing stored.
	resp := postForm(f, "/settings/save", form, "http://127.0.0.1:47326")
	if loc := resp.Header.Get("Location"); loc != "/?n=bad_token" {
		t.Fatalf("location %q", loc)
	}
	if _, err := f.keys.Get("openai"); err == nil {
		t.Fatal("key stored without a token")
	}
	// Wrong token.
	form.Set("token", strings.Repeat("0", len(token)))
	if loc := postForm(f, "/settings/save", form, "").Header.Get("Location"); loc != "/?n=bad_token" {
		t.Fatalf("location %q", loc)
	}
	// Cross-origin with the right token: refused by the Origin check.
	form.Set("token", token)
	if code := postForm(f, "/settings/save", form, "https://evil.example").StatusCode; code != 403 {
		t.Fatalf("cross origin: %d", code)
	}
	// Right token, same origin.
	resp = postForm(f, "/settings/save", form, "http://127.0.0.1:47326")
	if loc := resp.Header.Get("Location"); loc != "/?n=key_saved" {
		t.Fatalf("location %q", loc)
	}
	if k, _ := f.keys.Get("openai"); k != testKey {
		t.Fatalf("stored %q", k)
	}
	set := f.settings.Get()
	if set.TimeoutSeconds != 90 || set.MaxRequestsPerDay != 100 || set.Providers["openai"].DefaultModel != "model-z" {
		t.Fatalf("settings %+v", set)
	}
	_, page = pageToken(t, f)
	assertNoKey(t, "page", page)
	if !strings.Contains(page, "Key saved") {
		t.Fatal("page does not show the key flag")
	}
	assertNoKey(t, "log", f.logBuf.String())
	if len(f.auto.calls) != 0 {
		t.Fatal("autostart changed without being asked")
	}
}

func TestSettingsFormValidation(t *testing.T) {
	f := newFixture(t, nil, false)
	token, _ := pageToken(t, f)
	cases := map[string]url.Values{
		"e_provider": {"provider": {"evil"}},
		"e_url":      {"provider": {"custom"}, "custom_base_url": {"http://example.com/v1"}},
		"e_key":      {"provider": {"openai"}, "api_key": {"has space inside"}},
		"e_number":   {"provider": {"openai"}, "timeout_s": {"2"}},
	}
	for code, form := range cases {
		form.Set("token", token)
		if loc := postForm(f, "/settings/save", form, "").Header.Get("Location"); loc != "/?n="+code {
			t.Fatalf("%s: location %q", code, loc)
		}
	}
	// SA-10 (#74): a short key and an example key are refused like a malformed one.
	for _, key := range []string{"short-key", "your-api-key-goes-here-123456"} {
		form := url.Values{"provider": {"openai"}, "api_key": {key}, "token": {token}}
		if loc := postForm(f, "/settings/save", form, "").Header.Get("Location"); loc != "/?n=e_key" {
			t.Fatalf("%s: location %q", key, loc)
		}
		if _, err := f.keys.Get("openai"); !errors.Is(err, ErrNoKey) {
			t.Fatalf("%s was stored", key)
		}
	}
	// Notices come from a fixed table: arbitrary text is not reflected.
	w := f.request("GET", "/?n=<script>alert(1)</script>", "", nil)
	if strings.Contains(w.Body.String(), "alert(1)") {
		t.Fatal("notice reflected")
	}
}

func TestCustomProviderViaSettings(t *testing.T) {
	f := newFixture(t, nil, false)
	token, _ := pageToken(t, f)
	form := url.Values{"token": {token}, "provider": {"custom"}, "custom_base_url": {"https://llm.example.com/v1/"}, "api_key": {testKey}}
	if loc := postForm(f, "/settings/save", form, "").Header.Get("Location"); loc != "/?n=key_saved" {
		t.Fatalf("location %q", loc)
	}
	st := f.srv.StatusSnapshot()
	found := false
	for _, p := range st.Providers {
		if p.ID == "custom" {
			found = p.KeyConfigured && p.UpstreamHost == "llm.example.com"
		}
	}
	if !found || st.DefaultProvider != "custom" {
		t.Fatalf("%+v", st)
	}
}

func TestForgetKeyAndAutostartToggle(t *testing.T) {
	f := newFixture(t, nil, true)
	token, _ := pageToken(t, f)
	form := url.Values{"token": {token}, "provider": {"openai"}, "start_with_computer": {"1"}}
	if loc := postForm(f, "/settings/save", form, "").Header.Get("Location"); loc != "/?n=saved" {
		t.Fatalf("location %q", loc)
	}
	if len(f.auto.calls) != 1 || !f.auto.calls[0] || !f.settings.Get().StartWithComputer {
		t.Fatalf("autostart calls %v", f.auto.calls)
	}
	f.auto.fail = true
	form.Del("start_with_computer")
	if loc := postForm(f, "/settings/save", form, "").Header.Get("Location"); loc != "/?n=autostart_fail" {
		t.Fatalf("location %q", loc)
	}
	if !f.settings.Get().StartWithComputer {
		t.Fatal("setting changed although the OS change failed")
	}
	if loc := postForm(f, "/settings/forget", url.Values{"provider": {"openai"}}, "").Header.Get("Location"); loc != "/?n=bad_token" {
		t.Fatalf("forget without token: %q", loc)
	}
	if loc := postForm(f, "/settings/forget", url.Values{"token": {token}, "provider": {"openai"}}, "").Header.Get("Location"); loc != "/?n=forgot" {
		t.Fatalf("forget: %q", loc)
	}
	if _, err := f.keys.Get("openai"); err == nil {
		t.Fatal("key not deleted")
	}
}

func TestDiagnosticsNeedTokenAndAreRedacted(t *testing.T) {
	f := newFixture(t, nil, true)
	f.srv.log.Printf("oops someone logged %s and Authorization: Bearer %s", testKey, "other-secret-token-value")
	if w := f.request("GET", "/settings/diagnostics", "", nil); w.Code != 403 {
		t.Fatalf("no token: %d", w.Code)
	}
	token, _ := pageToken(t, f)
	w := f.request("GET", "/settings/diagnostics", "", map[string]string{"X-MeepleMesh-Token": token})
	if w.Code != 200 || !strings.Contains(w.Body.String(), "key_configured=true") {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
	assertNoKey(t, "diagnostics", w.Body.String())
	if strings.Contains(w.Body.String(), "other-secret-token-value") {
		t.Fatal("bearer value not redacted")
	}
}

// --- key stores, settings file, redactor, autostart ---

func TestFileKeyStoreIsUserOnly(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	ks, note, err := OpenKeyStore(dir, "file")
	if err != nil || ks.Kind() != "file" || note == "" {
		t.Fatalf("%v %q %v", ks, note, err)
	}
	if _, err := ks.Get("openai"); err != ErrNoKey {
		t.Fatalf("empty store: %v", err)
	}
	if err := ks.Set("openai", testKey); err != nil {
		t.Fatal(err)
	}
	if k, _ := ks.Get("openai"); k != testKey {
		t.Fatal("round trip")
	}
	info, err := os.Stat(filepath.Join(dir, FileKeyStoreName))
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" && info.Mode().Perm() != 0o600 {
		t.Fatalf("mode %v", info.Mode().Perm())
	}
	if err := ks.Delete("openai"); err != nil {
		t.Fatal(err)
	}
	if _, err := ks.Get("openai"); err != ErrNoKey {
		t.Fatal("not deleted")
	}
	if _, _, err := OpenKeyStore(dir, "bogus"); err == nil {
		t.Fatal("bogus mode accepted")
	}
}

func TestSettingsFileNeverHoldsKeys(t *testing.T) {
	dir := t.TempDir()
	sf, err := OpenSettings(dir)
	if err != nil {
		t.Fatal(err)
	}
	s := sf.Get()
	s.Providers["openai"] = ProviderSettings{DefaultModel: "m"}
	s.MaxTokensPerDay = 5
	if err := sf.Update(s); err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(filepath.Join(dir, SettingsFileName))
	if strings.Contains(strings.ToLower(string(data)), "key\"") {
		t.Fatalf("settings mention a key: %s", data)
	}
	sf2, err := OpenSettings(dir)
	if err != nil || sf2.Get().MaxTokensPerDay != 5 {
		t.Fatalf("reload: %v %+v", err, sf2.Get())
	}
	_ = os.WriteFile(filepath.Join(dir, SettingsFileName), []byte("{broken"), 0o600)
	sf3, err := OpenSettings(dir)
	if err == nil || sf3.Get().DefaultProvider != "openai" {
		t.Fatal("damaged file should fall back to defaults with a warning")
	}
	bad := DefaultSettings()
	bad.TimeoutSeconds = 1
	if sf.Update(bad) == nil {
		t.Fatal("bad timeout accepted")
	}
}

func TestRedactor(t *testing.T) {
	r := NewRedactor()
	r.Add(testKey)
	r.Add("short") // ignored: too short to redact safely
	in := "key=" + testKey + " Authorization: Bearer abc.def-123 sk-proj-ABCDEFGH12345678 short " + `"api_key":"zzz-secret"`
	out := r.String(in)
	for _, leak := range []string{testKey, "abc.def-123", "sk-proj-ABCDEFGH12345678", "zzz-secret"} {
		if strings.Contains(out, leak) {
			t.Fatalf("%q leaked in %q", leak, out)
		}
	}
	if !strings.Contains(out, "short") {
		t.Fatal("short value should not be redacted")
	}
	if got := string(r.Bytes([]byte(`{"a":"` + testKey + `"}`))); got != `{"a":"`+Redacted+`"}` {
		t.Fatalf("bytes: %s", got)
	}
	l := NewLog(nil, r)
	for i := 0; i < 250; i++ {
		l.Printf("line %d %s", i, testKey)
	}
	lines := l.Lines()
	if len(lines) != 200 || strings.Contains(strings.Join(lines, "\n"), testKey) {
		t.Fatalf("lines %d", len(lines))
	}
}

func TestAutostartFiles(t *testing.T) {
	dir := t.TempDir()
	exe := `/opt/My Apps/meeplemesh-connector`
	x := XDGAutostart(filepath.Join(dir, "config"), exe)
	if err := x.Set(true); err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(x.Path)
	if !strings.Contains(string(data), `Exec="/opt/My Apps/meeplemesh-connector" --background`) {
		t.Fatalf("desktop file:\n%s", data)
	}
	if err := x.Set(false); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(x.Path); !os.IsNotExist(err) {
		t.Fatal("not removed")
	}
	if err := x.Set(false); err != nil {
		t.Fatal("removing twice must be fine")
	}
	la := LaunchAgent(dir, "/Applications/a&b/meeplemesh-connector")
	if !strings.Contains(la.Content, "<string>/Applications/a&amp;b/meeplemesh-connector</string><string>--background</string>") ||
		!strings.HasSuffix(la.Path, filepath.Join("Library", "LaunchAgents", "com.meeplemesh.connector.plist")) {
		t.Fatalf("plist %s\n%s", la.Path, la.Content)
	}
}

func TestIsLoopback(t *testing.T) {
	for addr, want := range map[string]bool{"127.0.0.1:1": true, "[::1]:2": true, "127.8.8.8:1": true,
		"192.168.0.1:1": false, "[::ffff:10.0.0.1]:1": false, "": false, "localhost:1": false} {
		if IsLoopback(addr) != want {
			t.Fatalf("%q", addr)
		}
	}
}

// --- rulebook endpoints ---

// testRulebook is a small Markdown rulebook (its words must never reach the log).
const testRulebook = "# Bridge rules\nHow to shuffle the deck.\n# Setup\nPlace the bridge card.\n"

// rulesFixture is newFixture with the Server rebuilt around dir as its DataDir, so the
// rulebook is stored on disk. The replacement server keeps the fixture's settings, keys,
// log buffer and mock upstream.
func rulesFixture(t *testing.T, dir string) *fixture {
	t.Helper()
	f := newFixture(t, nil, true)
	red := NewRedactor()
	srv := NewServer(Options{
		Version: "1.2.3", Settings: f.settings, Keys: f.keys, Redactor: red,
		Log:       NewLog(f.logBuf, red),
		Usage:     OpenUsage("", func() time.Time { return *f.now }),
		Autostart: f.auto,
		Transport: f.up.Client().Transport,
		Now:       func() time.Time { return *f.now },
		DataDir:   dir,
		upstreamOverride: map[string]string{
			"openai":     f.up.URL + "/v1",
			"openrouter": f.up.URL + "/v1",
		},
	})
	srv.SetPort(testPort)
	f.srv = srv
	f.handler = srv.Handler()
	return f
}

// postMultipart posts the settings form with an optional "rulebook" file part. An empty
// token or filename omits that part.
func postMultipart(t *testing.T, f *fixture, path, token, filename string, content []byte) *http.Response {
	t.Helper()
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	if token != "" {
		_ = mw.WriteField("token", token)
	}
	if filename != "" {
		part, err := mw.CreateFormFile("rulebook", filename)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := part.Write(content); err != nil {
			t.Fatal(err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	r := mustReq("POST", path, body.String())
	r.Header.Set("Content-Type", mw.FormDataContentType())
	r.Host = "127.0.0.1:47326"
	return serve(f, r).Result()
}

type rulesStatusBody struct {
	Loaded   bool   `json:"loaded"`
	Name     string `json:"name"`
	Sections int    `json:"sections"`
	Bytes    int    `json:"bytes"`
}

func getRulesStatus(t *testing.T, f *fixture) rulesStatusBody {
	t.Helper()
	w := f.request("GET", "/meeplemesh/rules/status", "", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("rules status: %d", w.Code)
	}
	var m rulesStatusBody
	if err := json.Unmarshal(w.Body.Bytes(), &m); err != nil {
		t.Fatal(err)
	}
	return m
}

func errorCode(t *testing.T, body string) string {
	t.Helper()
	var m struct {
		Error struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	if err := json.Unmarshal([]byte(body), &m); err != nil {
		t.Fatal(err)
	}
	return m.Error.Code
}

func TestRulesStatusWithoutRulebook(t *testing.T) {
	f := newFixture(t, nil, true) // no DataDir: rulebook storage off
	if m := getRulesStatus(t, f); m.Loaded || m.Name != "" || m.Sections != 0 || m.Bytes != 0 {
		t.Fatalf("%+v", m)
	}
	w := f.request("GET", "/meeplemesh/rules/search?q=bridge", "", nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("search without a rulebook: %d", w.Code)
	}
	if code := errorCode(t, w.Body.String()); code != "no_rulebook" {
		t.Fatalf("code %q in %s", code, w.Body.String())
	}
}

func TestRulesUploadSearchAndForget(t *testing.T) {
	dir := t.TempDir()
	f := rulesFixture(t, dir)
	token, page := pageToken(t, f)
	for _, want := range []string{"No rulebook loaded.", `action="/settings/rules"`, `accept=".txt,.md,.pdf,text/plain,text/markdown,application/pdf"`} {
		if !strings.Contains(page, want) {
			t.Fatalf("page lacks %q", want)
		}
	}

	// Upload with the right token: 303 and the rules_saved notice.
	resp := postMultipart(t, f, "/settings/rules", token, "Core Rules.md", []byte(testRulebook))
	if resp.StatusCode != http.StatusSeeOther {
		t.Fatalf("upload status %d", resp.StatusCode)
	}
	if loc := resp.Header.Get("Location"); loc != "/?n=rules_saved" {
		t.Fatalf("upload location %q", loc)
	}
	m := getRulesStatus(t, f)
	if !m.Loaded || m.Name != "Core Rules.md" || m.Sections != 2 || m.Bytes != len(testRulebook) {
		t.Fatalf("status after upload %+v", m)
	}
	_, page = pageToken(t, f)
	for _, want := range []string{"Core Rules.md", "2 sections", "/settings/rules/forget"} {
		if !strings.Contains(page, want) {
			t.Fatalf("page after upload lacks %q", want)
		}
	}

	// Search returns the expected hits, and total_sections counts them all.
	w := f.request("GET", "/meeplemesh/rules/search?q=bridge", "", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("search: %d", w.Code)
	}
	var sb struct {
		Sections []struct {
			ID    int `json:"id"`
			Score int `json:"score"`
		} `json:"sections"`
		TotalSections int `json:"total_sections"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &sb); err != nil {
		t.Fatal(err)
	}
	if sb.TotalSections != 2 || len(sb.Sections) != 2 {
		t.Fatalf("hits %+v, total %d", sb.Sections, sb.TotalSections)
	}
	if sb.Sections[0].ID != 1 || sb.Sections[1].ID != 2 || sb.Sections[0].Score <= sb.Sections[1].Score {
		t.Fatalf("hits not ranked %+v", sb.Sections)
	}
	// limit=1 clamps to a single hit.
	w = f.request("GET", "/meeplemesh/rules/search?q=bridge&limit=1", "", nil)
	_ = json.Unmarshal(w.Body.Bytes(), &sb)
	if len(sb.Sections) != 1 {
		t.Fatalf("limit=1 returned %d hits", len(sb.Sections))
	}

	// An empty (or missing) query is refused.
	for _, q := range []string{"/meeplemesh/rules/search", "/meeplemesh/rules/search?q=%20%20"} {
		w = f.request("GET", q, "", nil)
		if w.Code != http.StatusBadRequest || errorCode(t, w.Body.String()) != "bad_query" {
			t.Fatalf("%s: %d %s", q, w.Code, w.Body.String())
		}
	}

	// A new server on the same folder loads the rulebook from disk.
	f2 := rulesFixture(t, dir)
	if m := getRulesStatus(t, f2); !m.Loaded || m.Name != "Core Rules.md" || m.Sections != 2 {
		t.Fatalf("reloaded server %+v", m)
	}

	// Forget with the token: not loaded any more, and both files are gone.
	if loc := postForm(f, "/settings/rules/forget", url.Values{"token": {token}}, "").Header.Get("Location"); loc != "/?n=rules_forgot" {
		t.Fatalf("forget location %q", loc)
	}
	if m := getRulesStatus(t, f); m.Loaded {
		t.Fatalf("still loaded after forget: %+v", m)
	}
	for _, name := range []string{RulebookFileName, RulebookNameFile} {
		if _, err := os.Stat(filepath.Join(dir, name)); !os.IsNotExist(err) {
			t.Fatalf("%s still stored: %v", name, err)
		}
	}
	if m := getRulesStatus(t, rulesFixture(t, dir)); m.Loaded {
		t.Fatalf("a new server still loads it: %+v", m)
	}

	// The log carries numbers only: never the rulebook text, the file name, the data
	// dir, or the query. (The extra servers above log nothing; their own buffers stay
	// empty, and every request here went through f.)
	logged := f.logBuf.String()
	for _, leak := range []string{"shuffle", "bridge", "Core Rules", ".md", "q=", dir} {
		if strings.Contains(logged, leak) {
			t.Fatalf("log leaks %q:\n%s", leak, logged)
		}
	}
	if !strings.Contains(logged, "rulebook saved:") || !strings.Contains(logged, "rulebook removed") {
		t.Fatalf("log lacks the expected lines:\n%s", logged)
	}
}

func TestRulesUploadRefusals(t *testing.T) {
	dir := t.TempDir()
	f := rulesFixture(t, dir)
	token, _ := pageToken(t, f)
	cases := []struct {
		name, filename, want string
		content              []byte
		token                string
	}{
		{"bad token", "Core Rules.md", "bad_token", []byte(testRulebook), strings.Repeat("0", len(token))},
		{"missing token", "Core Rules.md", "bad_token", []byte(testRulebook), ""},
		{"too large", "big.md", "e_rules_size", bytes.Repeat([]byte("a"), MaxRulebookBytes+1), token},
		{"text over 2 MiB but under the PDF limit", "big.md", "e_rules_size", bytes.Repeat([]byte("a"), MaxPDFBytes-1024), token},
		{"over the PDF limit", "big.pdf", "e_rules_size", append(buildPDF(testPDFPages, ""), make([]byte, MaxPDFBytes)...), token},
		{"PDF with too many pages", "many.pdf", "e_pdf_pages", buildPDF(make([][]string, MaxPDFPages+1), ""), token},
		{"broken PDF", "broken.pdf", "e_pdf_broken", []byte("%PDF-1.4\nnot really\n"), token},
		{"scanned PDF", "scan.pdf", "e_pdf_no_text", buildPDF([][]string{{}}, ""), token},
		{"encrypted PDF", "locked.pdf", "e_pdf_locked", buildPDF(testPDFPages,
			"/Encrypt 8 0 R /ID [(0123456789abcdef) (0123456789abcdef)] ",
			"<< /Filter /Standard /V 1 /R 2 /Length 40 /P -4 /O ("+strings.Repeat("A", 32)+") /U ("+strings.Repeat("A", 32)+") >>"), token},
		{"binary", "bin.md", "e_rules_text", []byte("# H\n\xff\xfe\n"), token},
		{"empty file", "empty.md", "e_rules_empty", nil, token},
		{"no file part", "", "e_rules_empty", nil, token},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			resp := postMultipart(t, f, "/settings/rules", c.token, c.filename, c.content)
			if loc := resp.Header.Get("Location"); loc != "/?n="+c.want {
				t.Fatalf("location %q, want /?n=%s", loc, c.want)
			}
			if m := getRulesStatus(t, f); m.Loaded {
				t.Fatalf("loaded despite the refusal: %+v", m)
			}
			if _, err := os.Stat(filepath.Join(dir, RulebookFileName)); !os.IsNotExist(err) {
				t.Fatalf("stored despite the refusal: %v", err)
			}
		})
	}
	// The refused upload did log the bad-token refusals, but never file contents.
	logged := f.logBuf.String()
	if !strings.Contains(logged, "rulebook upload refused: bad token") {
		t.Fatalf("bad token not logged:\n%s", logged)
	}
	if !strings.Contains(logged, "rulebook upload refused: PDF e_pdf_locked") {
		t.Fatalf("PDF refusal code not logged:\n%s", logged)
	}
	for _, leak := range []string{"shuffle", "bridge", "Bridge", "Shuffle", "big.md", "bin.md", "empty.md", "Core Rules",
		".pdf", "not really", "encrypt", "malformed", "startxref"} {
		if strings.Contains(logged, leak) {
			t.Fatalf("log leaks %q:\n%s", leak, logged)
		}
	}
}

func TestRulesUploadWithoutDataDir(t *testing.T) {
	f := newFixture(t, nil, true) // DataDir "": storage off
	token, _ := pageToken(t, f)
	resp := postMultipart(t, f, "/settings/rules", token, "Core Rules.md", []byte(testRulebook))
	if loc := resp.Header.Get("Location"); loc != "/?n=e_rules_store" {
		t.Fatalf("location %q", loc)
	}
}

func TestRulesForgetNeedsToken(t *testing.T) {
	dir := t.TempDir()
	f := rulesFixture(t, dir)
	token, _ := pageToken(t, f)
	if loc := postMultipart(t, f, "/settings/rules", token, "Core Rules.md", []byte(testRulebook)).Header.Get("Location"); loc != "/?n=rules_saved" {
		t.Fatalf("upload location %q", loc)
	}
	if loc := postForm(f, "/settings/rules/forget", url.Values{}, "").Header.Get("Location"); loc != "/?n=bad_token" {
		t.Fatalf("forget without a token: %q", loc)
	}
	if m := getRulesStatus(t, f); !m.Loaded {
		t.Fatalf("the rulebook vanished on a refused forget: %+v", m)
	}
	if _, err := os.Stat(filepath.Join(dir, RulebookFileName)); err != nil {
		t.Fatalf("the file vanished on a refused forget: %v", err)
	}
}

func TestRulesRoutesAreGuarded(t *testing.T) {
	dir := t.TempDir()
	f := rulesFixture(t, dir)
	// A cross-origin search is refused by the guard, before anything else.
	w := f.request("GET", "/meeplemesh/rules/search?q=bridge", "", map[string]string{"Origin": "https://evil.example"})
	if w.Code != http.StatusForbidden || errorCode(t, w.Body.String()) != "cross_origin" {
		t.Fatalf("cross-origin search: %d %s", w.Code, w.Body.String())
	}
	// Non-loopback peers are refused on the read and both write routes.
	for _, method := range []string{http.MethodGet, http.MethodPost} {
		target := "/meeplemesh/rules/search?q=bridge"
		if method == http.MethodPost {
			target = "/settings/rules"
		}
		r := mustReq(method, target, "")
		r.Host = "127.0.0.1:47326"
		r.RemoteAddr = "192.168.1.20:5000"
		if w := serve(f, r); w.Code != http.StatusForbidden {
			t.Fatalf("%s %s from a non-loopback peer: %d", method, target, w.Code)
		}
	}
	r := mustReq("POST", "/settings/rules/forget", "")
	r.Host = "127.0.0.1:47326"
	r.RemoteAddr = "10.0.0.1:1"
	if w := serve(f, r); w.Code != http.StatusForbidden {
		t.Fatalf("non-loopback forget: %d", w.Code)
	}
}

// A PDF upload goes through the text path: only the extracted text is stored, the
// display name is the PDF's file name, and the log carries numbers only.
func TestRulesUploadPDF(t *testing.T) {
	dir := t.TempDir()
	f := rulesFixture(t, dir)
	token, _ := pageToken(t, f)
	pdfBytes := buildPDF(testPDFPages, "")
	resp := postMultipart(t, f, "/settings/rules", token, "Bridge Rules.pdf", pdfBytes)
	if loc := resp.Header.Get("Location"); loc != "/?n=rules_saved" {
		t.Fatalf("upload location %q", loc)
	}
	want, err := ExtractPDFText(pdfBytes)
	if err != nil {
		t.Fatal(err)
	}
	stored, err := os.ReadFile(filepath.Join(dir, RulebookFileName))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(stored, want) || IsPDF(stored) {
		t.Fatalf("stored %q, want the extracted text %q", stored, want)
	}
	m := getRulesStatus(t, f)
	if !m.Loaded || m.Name != "Bridge Rules.pdf" || m.Bytes != len(want) || m.Sections < 1 {
		t.Fatalf("status %+v", m)
	}
	w := f.request("GET", "/meeplemesh/rules/search?q=bridge+card", "", nil)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "Place the bridge card") {
		t.Fatalf("search %d %s", w.Code, w.Body.String())
	}
	// A new server on the same folder loads the stored text, not a PDF.
	if m2 := getRulesStatus(t, rulesFixture(t, dir)); m2 != m {
		t.Fatalf("reloaded %+v, want %+v", m2, m)
	}
	// A file named .pdf that holds text is sniffed as text (bytes decide, not names).
	resp = postMultipart(t, f, "/settings/rules", token, "notes.pdf", []byte(testRulebook))
	if loc := resp.Header.Get("Location"); loc != "/?n=rules_saved" {
		t.Fatalf("text named .pdf: location %q", loc)
	}
	logged := f.logBuf.String()
	if !strings.Contains(logged, "rulebook saved: ") || !strings.Contains(logged, "bytes (from a PDF)") {
		t.Fatalf("log lacks the expected lines:\n%s", logged)
	}
	for _, leak := range []string{"Bridge", "bridge", "Shuffle", "shuffle", ".pdf", "notes", dir} {
		if strings.Contains(logged, leak) {
			t.Fatalf("log leaks %q:\n%s", leak, logged)
		}
	}
}

// Every PDF error maps to a notice the page knows; unknown errors are "broken".
func TestPDFNoticeCodes(t *testing.T) {
	cases := map[error]string{
		nil: "", ErrPDFTooLarge: "e_rules_size", ErrPDFTooManyPages: "e_pdf_pages",
		ErrPDFTextTooLarge: "e_pdf_text", ErrPDFEncrypted: "e_pdf_locked", ErrPDFMalformed: "e_pdf_broken",
		ErrPDFNoText: "e_pdf_no_text", ErrPDFTimeout: "e_pdf_slow", ErrPDFBusy: "e_pdf_busy",
		errors.New("other"): "e_pdf_broken",
	}
	for err, want := range cases {
		got := pdfNotice(err)
		if got != want {
			t.Fatalf("pdfNotice(%v) = %q, want %q", err, got, want)
		}
		if got != "" && notices[got] == "" {
			t.Fatalf("notice %q has no text", got)
		}
	}
}
