package connector

// MOCK: mock HTTPS upstreams, in-memory or temporary-file key stores (see helpers_test.go).

import (
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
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
	if _, _, err := ListenLoopback([]int{busyPort}); err == nil || !strings.Contains(err.Error(), "busy") {
		t.Fatalf("expected busy error, got %v", err)
	}
	if DefaultPort != CandidatePorts[0] {
		t.Fatal("default port must be the first candidate")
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
