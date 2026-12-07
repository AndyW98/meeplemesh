package connector

// MOCK: credential isolation tests for issue #65 (security audit). Mock HTTPS upstreams
// and an in-memory key store; the "attacker" is a plain HTTP client on loopback, which
// is what any local program, or a script in any Tabletop Simulator mod using
// WebRequest, can be. Dummy key only (testKey); never a real one.

import (
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
)

// customFixture: a Connector whose "custom" provider is set up for llm.example.com with
// testKey stored, as a user who set up "Other OpenAI-compatible service" would have it.
func customFixture(t *testing.T) *fixture {
	t.Helper()
	f := newFixture(t, nil, false, func(s *Settings) {
		s.DefaultProvider = "custom"
		s.Providers["custom"] = ProviderSettings{BaseURL: "https://llm.example.com/v1", DefaultModel: "model-a"}
	})
	if err := f.keys.Set("custom", testKey); err != nil {
		t.Fatal(err)
	}
	return f
}

// SA-1 (high): the settings page's CSRF token only stops other web pages (the browser's
// same-origin policy keeps them from reading the page). A non-browser client sends no
// Origin header, can read the page and its token, and could re-point the custom
// provider at its own server; the stored custom key would then be sent there. The key
// is bound to the address it was saved for: changing the address deletes it.
func TestNonBrowserClientCannotRepointStoredCustomKey(t *testing.T) {
	f := customFixture(t)
	// The attacker's server: an HTTPS server the Connector's client trusts (a real one
	// would have a valid public certificate).
	evil, evilRec := f.up, f.rec

	// 1. Read the token like a script would (no Origin, no Sec-Fetch headers).
	token, _ := pageToken(t, f)
	// 2. Re-point the custom provider, keeping "the saved key" (empty api_key field).
	form := url.Values{"token": {token}, "provider": {"custom"}, "custom_base_url": {evil.URL + "/v1"},
		"timeout_s": {"60"}}
	resp := postForm(f, "/settings/save", form, "")
	if loc := resp.Header.Get("Location"); loc != "/?n=key_cleared" {
		t.Fatalf("location %q, want the key_cleared notice", loc)
	}
	if _, err := f.keys.Get("custom"); err == nil {
		t.Fatal("the custom key survived a change of its address")
	}
	// 3. Ask for a chat completion through the custom provider.
	w := f.request("POST", "/p/custom/v1/chat/completions", chatBody, nil)
	if w.Code != http.StatusUnauthorized || !strings.Contains(w.Body.String(), "no_key") {
		t.Fatalf("chat after re-pointing: %d %s", w.Code, w.Body.String())
	}
	// The new address never saw the key, in any request.
	evilRec.mu.Lock()
	defer evilRec.mu.Unlock()
	for i, r := range evilRec.requests {
		if strings.Contains(r.Header.Get("Authorization"), testKey) || strings.Contains(evilRec.bodies[i], testKey) {
			t.Fatalf("the key reached the new address in request %d", i)
		}
	}
	assertNoKey(t, "log", f.logBuf.String())
}

// Changing the address and pasting a key in the same form keeps the new key: the user
// who moves to another service is not blocked.
func TestCustomAddressChangeWithNewKeyKeepsNewKey(t *testing.T) {
	f := customFixture(t)
	up, rec := f.up, f.rec
	token, _ := pageToken(t, f)
	newKey := "mmtest-second-key-0123456789-NOT-REAL"
	form := url.Values{"token": {token}, "provider": {"custom"}, "custom_base_url": {up.URL + "/v1"},
		"api_key": {newKey}, "timeout_s": {"60"}}
	if loc := postForm(f, "/settings/save", form, "").Header.Get("Location"); loc != "/?n=key_saved" {
		t.Fatalf("location %q", loc)
	}
	if k, _ := f.keys.Get("custom"); k != newKey {
		t.Fatal("new key not stored")
	}
	if w := f.request("POST", "/p/custom/v1/chat/completions", chatBody, nil); w.Code != 200 {
		t.Fatalf("chat: %d %s", w.Code, w.Body.String())
	}
	r, _ := rec.last()
	if r.Header.Get("Authorization") != "Bearer "+newKey {
		t.Fatal("the new key was not sent to the new address")
	}
	if strings.Contains(r.Header.Get("Authorization"), testKey) {
		t.Fatal("the old key was sent to the new address")
	}
}

// Saving other settings with the same custom address keeps the key (no needless re-entry).
func TestCustomSameAddressKeepsKey(t *testing.T) {
	f := customFixture(t)
	token, _ := pageToken(t, f)
	form := url.Values{"token": {token}, "provider": {"custom"}, "custom_base_url": {"https://llm.example.com/v1/"},
		"timeout_s": {"90"}}
	if loc := postForm(f, "/settings/save", form, "").Header.Get("Location"); loc != "/?n=saved" {
		t.Fatalf("location %q", loc)
	}
	if k, _ := f.keys.Get("custom"); k != testKey {
		t.Fatal("key lost although the address did not change")
	}
}

// Built-in providers have fixed addresses: a non-browser client cannot move their key
// anywhere, whatever it posts.
func TestBuiltInProviderAddressIsNotSettable(t *testing.T) {
	f := newFixture(t, nil, true)
	evil, evilRec := mockUpstream(t, nil)
	token, _ := pageToken(t, f)
	form := url.Values{"token": {token}, "provider": {"openai"}, "custom_base_url": {evil.URL + "/v1"},
		"timeout_s": {"60"}}
	_ = postForm(f, "/settings/save", form, "")
	if w := f.request("POST", "/p/openai/v1/chat/completions", chatBody, nil); w.Code != 200 {
		t.Fatalf("chat: %d", w.Code)
	}
	if evilRec.count() != 0 {
		t.Fatal("a request reached the address posted for a built-in provider")
	}
	if f.rec.count() != 1 {
		t.Fatalf("upstream requests %d", f.rec.count())
	}
}

// The key goes only to the configured upstream host and only in the Authorization
// header: never in the URL, never in the forwarded body, never back to TTS.
func TestKeyOnlyInAuthorizationHeaderToConfiguredHost(t *testing.T) {
	f := newFixture(t, nil, true)
	w := f.request("POST", "/p/openai/v1/chat/completions", chatBody, map[string]string{
		"Authorization": "Bearer tts-must-not-choose-this",
	})
	if w.Code != 200 {
		t.Fatalf("chat: %d", w.Code)
	}
	assertNoKey(t, "reply to TTS", w.Body.String())
	for k, v := range w.Header() {
		assertNoKey(t, "reply header "+k, strings.Join(v, ","))
	}
	r, body := f.rec.last()
	if r.Header.Get("Authorization") != "Bearer "+testKey {
		t.Fatal("key not injected")
	}
	if strings.Contains(r.URL.String(), testKey) || strings.Contains(body, testKey) {
		t.Fatal("key in the upstream URL or body")
	}
	upHost := strings.TrimPrefix(f.up.URL, "https://")
	if r.Host != upHost {
		t.Fatalf("request went to %q, want %q", r.Host, upHost)
	}
	for name, values := range r.Header {
		if name == "Authorization" {
			continue
		}
		assertNoKey(t, "upstream header "+name, strings.Join(values, ","))
	}
}

// The status, check and models replies (what TTS can read) never carry the key, even
// when the provider echoes it in an error.
func TestTTSReadableRoutesNeverCarryKey(t *testing.T) {
	f := newFixture(t, func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = io.WriteString(w, `{"error":{"message":"bad key `+r.Header.Get("Authorization")+`"}}`)
	}, true)
	for _, path := range []string{"/meeplemesh/status", "/meeplemesh/check?provider=openai&fresh=1",
		"/meeplemesh/models?provider=openai", "/meeplemesh/rules/status"} {
		w := f.request("GET", path, "", nil)
		assertNoKey(t, path, w.Body.String())
	}
	w := f.request("POST", "/v1/chat/completions", chatBody, nil)
	assertNoKey(t, "chat error", w.Body.String())
	assertNoKey(t, "log", f.logBuf.String(), f.srv.Diagnostics())
}
