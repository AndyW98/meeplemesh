package connector

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// AppName identifies the Connector in the status endpoint; TTS checks it.
const AppName = "meeplemesh-connector"

// APIVersion of the endpoints TTS uses (status, check, models, chat). Bump it on an
// incompatible change; the TTS side shows "update the Connector" for unknown versions.
const APIVersion = 1

// Request and response size limits.
const (
	MaxRequestBody  = 2 << 20  // 2 MiB from TTS
	MaxUpstreamBody = 16 << 20 // 16 MiB from the provider
)

// MaxModels caps the model ids passed on from a provider's list. OpenRouter lists
// about 460 (December 2026); the cap only guards against a runaway list.
const MaxModels = 2000

// Options configure a Server.
type Options struct {
	Version  string
	Settings *SettingsFile
	Keys     KeyStore
	// KeyStoreNote explains a file fallback (shown on the settings page), or "".
	KeyStoreNote string
	// DataDir is the folder that holds the saved rulebook ("" disables rulebook
	// uploads; the rules endpoints then report "not loaded").
	DataDir   string
	Usage     *Usage
	Log       *Log
	Redactor  *Redactor
	Autostart Autostart
	// Transport for upstream requests (tests use httptest's). nil: a TLS-verifying default.
	Transport http.RoundTripper
	// upstreamOverride points a provider at an httptest TLS server (tests in this
	// package only; unexported so nothing outside can redirect an upstream).
	upstreamOverride map[string]string
	// Now is the clock (tests).
	Now func() time.Time
	// Presence is where the settings code is printed (the Connector's window, SA-3).
	// It must not be the log: the log is part of the diagnostics. nil prints nothing.
	Presence io.Writer
}

// Server is the Connector's HTTP handler. Create it with NewServer and serve it on a
// loopback listener from ListenLoopback.
type Server struct {
	opts      Options
	version   string
	settings  *SettingsFile
	keys      KeyStore
	usage     *Usage
	log       *Log
	red       *Redactor
	autostart Autostart
	client    *http.Client
	csrf      string
	started   time.Time
	now       func() time.Time

	mu       sync.Mutex
	port     int
	rules    *Rulebook // the loaded rulebook (nil when none); guarded by mu
	checks   map[string]checkEntry
	lastProb map[string]string
	presence *presence // guarded by mu
}

type checkEntry struct {
	at     time.Time
	result upstreamCheck
}

// NewServer creates a server with a fresh per-launch CSRF token.
func NewServer(o Options) *Server {
	if o.Redactor == nil {
		o.Redactor = NewRedactor()
	}
	if o.Log == nil {
		o.Log = NewLog(nil, o.Redactor)
	}
	if o.Now == nil {
		o.Now = time.Now
	}
	if o.Usage == nil {
		o.Usage = OpenUsage("", o.Now)
	}
	if o.Settings == nil {
		o.Settings = NewMemorySettings(DefaultSettings())
	}
	if o.Keys == nil {
		o.Keys = NewMemoryKeyStore()
	}
	if o.Autostart == nil {
		o.Autostart = noAutostart{}
	}
	transport := o.Transport
	if transport == nil {
		transport = &http.Transport{
			Proxy:               http.ProxyFromEnvironment,
			TLSClientConfig:     &tls.Config{MinVersion: tls.VersionTLS12}, // certificates are verified
			TLSHandshakeTimeout: 15 * time.Second,
			MaxIdleConnsPerHost: 4,
			IdleConnTimeout:     90 * time.Second,
		}
	}
	// The rulebook is optional: a damaged file must not stop the Connector. The log
	// line never carries the file's content or path.
	rulebook, err := LoadRulebook(o.DataDir)
	if err != nil {
		o.Log.Printf("rulebook could not be loaded")
		rulebook = nil
	}
	token := make([]byte, 32)
	if _, err := rand.Read(token); err != nil {
		panic("no secure random source")
	}
	s := &Server{
		opts: o, version: o.Version, settings: o.Settings, keys: o.Keys, usage: o.Usage,
		log: o.Log, red: o.Redactor, autostart: o.Autostart, now: o.Now, rules: rulebook,
		client: &http.Client{
			Transport: transport,
			// Never follow redirects: the upstream is fixed, and a redirect must not move
			// the key to another host.
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
		csrf:     hex.EncodeToString(token),
		started:  o.Now(),
		checks:   map[string]checkEntry{},
		lastProb: map[string]string{},
		presence: newPresence(o.Presence),
	}
	// Register stored keys with the redactor so they can never be logged.
	for _, p := range Catalog {
		if k, err := s.keys.Get(p.ID); err == nil {
			s.red.Add(k)
		}
	}
	return s
}

// SetPort records the port the server listens on (used for Host/Origin checks and URLs).
func (s *Server) SetPort(port int) {
	s.mu.Lock()
	s.port = port
	s.mu.Unlock()
}

func (s *Server) getPort() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.port
}

// SettingsURL is the settings page address.
func (s *Server) SettingsURL() string {
	return "http://127.0.0.1:" + strconv.Itoa(s.getPort()) + "/"
}

// upstreamBase returns the provider's fixed upstream (tests may override it).
func (s *Server) upstreamBase(set Settings, id string) string {
	if u, ok := s.opts.upstreamOverride[id]; ok {
		return u
	}
	return set.UpstreamBase(id)
}

// Handler returns the full HTTP handler, wrapped in the loopback/Host/Origin guard.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", s.handlePage)
	mux.HandleFunc("GET /meeplemesh/status", s.handleStatus)
	mux.HandleFunc("GET /meeplemesh/check", s.handleCheck)
	mux.HandleFunc("GET /meeplemesh/models", s.handleModels)
	mux.HandleFunc("POST /v1/chat/completions", s.handleChat)
	mux.HandleFunc("POST /p/{provider}/v1/chat/completions", s.handleChat)
	mux.HandleFunc("POST /settings/unlock", s.handleUnlock)
	mux.HandleFunc("POST /settings/save", s.handleSave)
	mux.HandleFunc("POST /settings/forget", s.handleForget)
	mux.HandleFunc("GET /meeplemesh/rules/status", s.handleRulesStatus)
	mux.HandleFunc("GET /meeplemesh/rules/search", s.handleRulesSearch)
	mux.HandleFunc("POST /settings/rules", s.handleRulesUpload)
	mux.HandleFunc("POST /settings/rules/forget", s.handleRulesForget)
	mux.HandleFunc("GET /settings/diagnostics", s.handleDiagnostics)
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusNotFound, "not_found",
			"The MeepleMesh Connector only forwards chat completions to the provider set on its settings page.")
	})
	return s.guard(mux)
}

// IsLoopback reports whether a "host:port" remote address is a loopback address.
func IsLoopback(remoteAddr string) bool {
	host, _, err := net.SplitHostPort(remoteAddr)
	if err != nil {
		host = remoteAddr
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

// guard refuses non-loopback peers, unexpected Host headers (DNS rebinding) and
// requests made by other web sites (Origin / Sec-Fetch-Site), and sets safe headers.
func (s *Server) guard(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Cache-Control", "no-store")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		// Not "no-referrer": with it, browsers send "Origin: null" on the settings
		// page's own form POSTs and the Origin check below refuses them. "same-origin"
		// still sends no referrer to any other site.
		h.Set("Referrer-Policy", "same-origin")
		if !IsLoopback(r.RemoteAddr) {
			writeError(w, http.StatusForbidden, "not_loopback", "The MeepleMesh Connector only accepts connections from this computer.")
			return
		}
		if !s.hostAllowed(r.Host) {
			writeError(w, http.StatusForbidden, "bad_host", "Unexpected Host header.")
			return
		}
		if o := r.Header.Get("Origin"); o != "" && !s.originAllowed(o) {
			writeError(w, http.StatusForbidden, "cross_origin", "Requests from other web pages are refused.")
			return
		}
		if site := r.Header.Get("Sec-Fetch-Site"); site == "cross-site" || site == "same-site" {
			writeError(w, http.StatusForbidden, "cross_origin", "Requests from other web pages are refused.")
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) hostAllowed(host string) bool {
	name, port, err := net.SplitHostPort(host)
	if err != nil {
		return false
	}
	if p := s.getPort(); p != 0 && port != strconv.Itoa(p) {
		return false
	}
	switch strings.ToLower(name) {
	case "127.0.0.1", "localhost", "::1":
		return true
	}
	return false
}

func (s *Server) originAllowed(origin string) bool {
	p := strconv.Itoa(s.getPort())
	for _, h := range []string{"127.0.0.1", "localhost", "[::1]"} {
		if origin == "http://"+h+":"+p {
			return true
		}
	}
	return false
}

func (s *Server) checkCSRF(r *http.Request) bool {
	token := r.Header.Get("X-MeepleMesh-Token")
	if token == "" {
		token = r.PostFormValue("token")
	}
	return subtle.ConstantTimeCompare([]byte(token), []byte(s.csrf)) == 1
}

// errorBody is OpenAI-shaped so TTS's provider module shows the message.
type errorBody struct {
	Error struct {
		Message string `json:"message"`
		Type    string `json:"type"`
		Code    string `json:"code"`
	} `json:"error"`
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, code, message string) {
	var b errorBody
	b.Error.Message = message
	b.Error.Type = "meeplemesh_connector"
	b.Error.Code = code
	writeJSON(w, status, b)
}

// ProviderStatus is one provider in the status endpoint. It never holds a key.
type ProviderStatus struct {
	ID            string `json:"id"`
	Label         string `json:"label"`
	KeyConfigured bool   `json:"key_configured"`
	DefaultModel  string `json:"default_model,omitempty"`
	UpstreamHost  string `json:"upstream_host,omitempty"`
	LastProblem   string `json:"last_problem,omitempty"`
}

// Status is the body of GET /meeplemesh/status.
type Status struct {
	App             string           `json:"app"`
	API             int              `json:"api"`
	Version         string           `json:"version"`
	DefaultProvider string           `json:"default_provider"`
	Providers       []ProviderStatus `json:"providers"`
	KeyStore        string           `json:"key_store"`
	SettingsURL     string           `json:"settings_url"`
	Usage           UsageSnapshot    `json:"usage"`
	Limits          map[string]int   `json:"limits"`
}

func (s *Server) hasKey(id string) bool {
	_, err := s.keys.Get(id)
	return err == nil
}

func hostOf(raw string) string {
	if i := strings.Index(raw, "://"); i >= 0 {
		raw = raw[i+3:]
	}
	if i := strings.IndexByte(raw, '/'); i >= 0 {
		raw = raw[:i]
	}
	return raw
}

// StatusSnapshot builds the status (also used by the settings page and diagnostics).
func (s *Server) StatusSnapshot() Status {
	set := s.settings.Get()
	st := Status{
		App: AppName, API: APIVersion, Version: s.version, DefaultProvider: set.DefaultProvider,
		KeyStore: s.keys.Kind(), SettingsURL: s.SettingsURL(), Usage: s.usage.Snapshot(),
		Limits: map[string]int{
			"timeout_seconds":          set.TimeoutSeconds,
			"max_requests_per_session": set.MaxRequestsPerSession,
			"max_requests_per_day":     set.MaxRequestsPerDay,
			"max_tokens_per_day":       set.MaxTokensPerDay,
		},
	}
	s.mu.Lock()
	probs := map[string]string{}
	for k, v := range s.lastProb {
		probs[k] = v
	}
	s.mu.Unlock()
	for _, p := range Catalog {
		base := set.UpstreamBase(p.ID)
		if p.ID == "custom" && base == "" {
			continue
		}
		st.Providers = append(st.Providers, ProviderStatus{
			ID: p.ID, Label: p.Label, KeyConfigured: s.hasKey(p.ID),
			DefaultModel: set.Providers[p.ID].DefaultModel, UpstreamHost: hostOf(base),
			LastProblem: probs[p.ID],
		})
	}
	return st
}

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.StatusSnapshot())
}

// currentRulebook returns the loaded rulebook (nil when none) under the mutex.
func (s *Server) currentRulebook() *Rulebook {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.rules
}

func (s *Server) handleRulesStatus(w http.ResponseWriter, r *http.Request) {
	rb := s.currentRulebook()
	name, sections, size := rb.Summary() // nil-safe: zero values when none is loaded
	writeJSON(w, http.StatusOK, map[string]any{
		"loaded": rb != nil, "name": name, "sections": sections, "bytes": size,
	})
}

func (s *Server) handleRulesSearch(w http.ResponseWriter, r *http.Request) {
	rb := s.currentRulebook()
	if rb == nil {
		writeError(w, http.StatusNotFound, "no_rulebook",
			"No rulebook is loaded in the MeepleMesh Connector. Open its settings page to add one.")
		return
	}
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if q == "" {
		writeError(w, http.StatusBadRequest, "bad_query", "Give the words to look up in q.")
		return
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit")) // missing or invalid: 0, which Search replaces
	hits := rb.Search(q, limit)
	// The query and the hits are user data: never log them.
	writeJSON(w, http.StatusOK, map[string]any{"sections": hits, "total_sections": len(rb.Sections)})
}

func (s *Server) setProblem(id, problem string) {
	s.mu.Lock()
	if problem == "" {
		delete(s.lastProb, id)
	} else {
		s.lastProb[id] = problem
	}
	s.mu.Unlock()
}

// providerFor resolves the provider named in the request (or the default). It returns
// the settings, the provider definition and its key.
func (s *Server) providerFor(id string) (Settings, ProviderDef, string, int, string, string) {
	set := s.settings.Get()
	if id == "" {
		id = set.DefaultProvider
	}
	def, ok := ProviderByID(id)
	if !ok || s.upstreamBase(set, id) == "" {
		return set, def, "", http.StatusNotFound, "unknown_provider",
			"This provider is not set up in the MeepleMesh Connector. Open its settings page to add it."
	}
	key, err := s.keys.Get(id)
	if err != nil {
		return set, def, "", http.StatusUnauthorized, "no_key",
			"No API key is saved in the MeepleMesh Connector for " + def.Label + ". Open its settings page and paste your key."
	}
	return set, def, key, 0, "", ""
}

// upstreamCheck is the result of a lightweight request to the provider's model list.
type upstreamCheck struct {
	Result  string   `json:"result"` // ok, unverified, no_key, key_rejected, unreachable, timeout, provider_error
	Message string   `json:"message"`
	Models  []string `json:"-"`
}

const checkCacheTTL = 20 * time.Second

func (s *Server) checkProvider(r *http.Request, id string, fresh bool) (string, upstreamCheck) {
	set, def, key, status, code, msg := s.providerFor(id)
	if id == "" {
		id = set.DefaultProvider
	}
	if status != 0 {
		res := "unknown_provider"
		if code == "no_key" {
			res = "no_key"
		}
		return id, upstreamCheck{Result: res, Message: msg}
	}
	s.mu.Lock()
	cached, ok := s.checks[id]
	s.mu.Unlock()
	if ok && !fresh && s.now().Sub(cached.at) < checkCacheTTL {
		return id, cached.result
	}
	timeout := time.Duration(set.TimeoutSeconds) * time.Second
	if timeout > 20*time.Second {
		timeout = 20 * time.Second
	}
	ctx, cancel := contextWithTimeout(r, timeout)
	defer cancel()
	base := s.upstreamBase(set, id)
	var res upstreamCheck
	if path := keyCheckPaths[id]; path != "" {
		// A 404 or 405 here means the provider moved the endpoint: fall back to the model list.
		res, _ = s.upstreamGet(ctx, base+path, def, key)
		if res.Result == "ok" || res.Result == "unverified" {
			res = upstreamCheck{}
		}
	}
	if res.Result == "" {
		var body []byte
		res, body = s.upstreamGet(ctx, base+"/models", def, key)
		if res.Result == "ok" {
			res.Models = parseModelIDs(body)
		}
	}
	switch res.Result {
	case "ok", "unverified":
		s.setProblem(id, "")
	default:
		s.setProblem(id, res.Result)
	}
	s.mu.Lock()
	s.checks[id] = checkEntry{at: s.now(), result: res}
	s.mu.Unlock()
	s.log.Printf("check provider=%s result=%s", id, res.Result)
	return id, res
}

// keyCheckPaths names, per provider, an endpoint that refuses a bad key. OpenRouter
// serves its model list without a key (authentication "Optional" in its API
// reference), so a successful /models call there says nothing about the key;
// GET /key needs one and answers 401 to a bad one.
var keyCheckPaths = map[string]string{"openrouter": "/key"}

// upstreamGet makes one authenticated GET to the provider and sorts the answer into
// a check result. On a 2xx answer the result is "ok" and the body is returned.
func (s *Server) upstreamGet(ctx context.Context, target string, def ProviderDef, key string) (upstreamCheck, []byte) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return upstreamCheck{Result: "provider_error", Message: "The provider address is not valid."}, nil
	}
	s.setUpstreamHeaders(req, def, key)
	resp, err := s.client.Do(req)
	if err != nil && isTimeout(err) {
		return upstreamCheck{Result: "timeout", Message: def.Label + " did not answer in time."}, nil
	}
	if err != nil {
		return upstreamCheck{Result: "unreachable", Message: "The Connector could not reach " + def.Label + ". Check your internet connection."}, nil
	}
	body, _ := readLimited(resp, MaxUpstreamBody)
	switch {
	case resp.StatusCode == 401 || resp.StatusCode == 403:
		return upstreamCheck{Result: "key_rejected", Message: def.Label + " rejected the API key saved in the Connector."}, nil
	case resp.StatusCode >= 200 && resp.StatusCode < 300:
		return upstreamCheck{Result: "ok", Message: "Connected to " + def.Label + "."}, body
	case resp.StatusCode == 404 || resp.StatusCode == 405:
		return upstreamCheck{Result: "unverified", Message: def.Label + " does not list its models, so the key could not be checked in advance."}, nil
	default:
		return upstreamCheck{Result: "provider_error", Message: def.Label + " answered with HTTP " + strconv.Itoa(resp.StatusCode) + "."}, nil
	}
}

func (s *Server) handleCheck(w http.ResponseWriter, r *http.Request) {
	id, res := s.checkProvider(r, r.URL.Query().Get("provider"), r.URL.Query().Get("fresh") == "1")
	writeJSON(w, http.StatusOK, map[string]any{"provider": id, "result": res.Result, "message": s.red.String(res.Message)})
}

func (s *Server) handleModels(w http.ResponseWriter, r *http.Request) {
	id, res := s.checkProvider(r, r.URL.Query().Get("provider"), false)
	models := res.Models
	if models == nil {
		models = []string{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"provider": id, "result": res.Result, "models": models})
}

// parseModelIDs reads an OpenAI-style {"data":[{"id":...}]} list: printable ids only,
// at most MaxModels, sorted.
func parseModelIDs(body []byte) []string {
	var list struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	if json.Unmarshal(body, &list) != nil {
		return nil
	}
	out := []string{}
	seen := map[string]bool{}
	for _, m := range list.Data {
		id := m.ID
		if id == "" || len(id) > MaxModelLength || seen[id] || strings.IndexFunc(id, func(r rune) bool { return r < 0x20 || r == 0x7f }) >= 0 {
			continue
		}
		seen[id] = true
		out = append(out, id)
		if len(out) >= MaxModels {
			break
		}
	}
	sortStrings(out)
	return out
}

func isTimeout(err error) bool {
	var ne net.Error
	if errors.As(err, &ne) && ne.Timeout() {
		return true
	}
	return errors.Is(err, errDeadline)
}
