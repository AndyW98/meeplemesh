package connector

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"unicode"
)

// ProviderDef describes a provider the Connector knows. The upstream base URL is fixed
// here (or, for "custom", set on the Connector's own settings page): TTS can never
// choose where a request goes.
type ProviderDef struct {
	ID    string
	Label string
	// BaseURL of the OpenAI-compatible API (HTTPS). Empty for "custom".
	BaseURL string
	// Extra headers sent upstream (never secrets).
	Headers map[string]string
	// Help is shown on the settings page next to the key field.
	Help string
}

// Catalog lists the built-in providers. None has been run against the real service from
// this project yet (see docs/developer/connector.md, "Manual live-provider check").
var Catalog = []ProviderDef{
	{ID: "openai", Label: "OpenAI", BaseURL: "https://api.openai.com/v1",
		Help: "Create a key at platform.openai.com, under API keys."},
	{ID: "openrouter", Label: "OpenRouter", BaseURL: "https://openrouter.ai/api/v1",
		Headers: map[string]string{"X-Title": "MeepleMesh"},
		Help:    "Create a key at openrouter.ai, under Keys."},
	{ID: "custom", Label: "Other OpenAI-compatible service (HTTPS)",
		Help: "Enter the service's base URL (it starts with https:// and usually ends in /v1). " +
			"Changing the address deletes the saved key: paste it again with the new address."},
}

// ProviderByID returns the catalog entry or false.
func ProviderByID(id string) (ProviderDef, bool) {
	for _, p := range Catalog {
		if p.ID == id {
			return p, true
		}
	}
	return ProviderDef{}, false
}

// ProviderSettings are the non-secret per-provider settings.
type ProviderSettings struct {
	BaseURL      string `json:"base_url,omitempty"` // custom only
	DefaultModel string `json:"default_model,omitempty"`
}

// Settings are saved in settings.json in the data folder. They never contain a key.
type Settings struct {
	DefaultProvider       string                      `json:"default_provider"`
	Providers             map[string]ProviderSettings `json:"providers"`
	TimeoutSeconds        int                         `json:"timeout_seconds"`
	MaxRequestsPerSession int                         `json:"max_requests_per_session"`
	MaxRequestsPerDay     int                         `json:"max_requests_per_day"`
	MaxTokensPerDay       int                         `json:"max_tokens_per_day"`
	StartWithComputer     bool                        `json:"start_with_computer"`
}

// Limits for settings values.
const (
	DefaultTimeoutSeconds = 120
	MinTimeoutSeconds     = 5
	MaxTimeoutSeconds     = 600
	MaxCap                = 100_000_000
	MaxKeyLength          = 512
	// MinKeyLength: every supported provider's keys are far longer (SA-10, #74); a
	// shorter value is a typo, a truncated paste or a placeholder.
	MinKeyLength   = 20
	MaxModelLength = 200
)

// DefaultSettings: OpenAI selected, no caps, start with computer off.
func DefaultSettings() Settings {
	return Settings{
		DefaultProvider: "openai",
		Providers:       map[string]ProviderSettings{},
		TimeoutSeconds:  DefaultTimeoutSeconds,
	}
}

// ValidateUpstreamURL accepts only an absolute https URL with a host and no user info,
// query or fragment.
func ValidateUpstreamURL(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", errors.New("enter the service's address, starting with https://")
	}
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return "", errors.New("the address is not a valid URL")
	}
	if u.Scheme != "https" {
		return "", errors.New("the address must start with https:// (encrypted connections only)")
	}
	if u.User != nil || u.RawQuery != "" || u.Fragment != "" || strings.Contains(raw, "#") {
		return "", errors.New("the address must not contain a user name, password, ? or #")
	}
	return strings.TrimRight(u.String(), "/"), nil
}

// ValidateKey checks a pasted key's shape without inspecting its content otherwise.
func ValidateKey(key string) (string, error) {
	key = strings.TrimSpace(key)
	if key == "" {
		return "", errors.New("the key is empty")
	}
	if len(key) > MaxKeyLength {
		return "", errors.New("the key is too long")
	}
	for _, r := range key {
		if unicode.IsSpace(r) || unicode.IsControl(r) || r > unicode.MaxASCII {
			return "", errors.New("the key contains spaces or unusual characters; copy it again")
		}
	}
	if len(key) < MinKeyLength {
		return "", errors.New("the key is too short; copy the whole key again")
	}
	if isPlaceholderKey(key) {
		return "", errors.New("that looks like an example, not a real key; copy your key from your provider")
	}
	return key, nil
}

// placeholderParts are pieces of example keys from documentation and templates.
var placeholderParts = []string{
	"your-api-key", "your_api_key", "yourapikey", "your-key", "your_key", "api-key-here", "api_key_here",
	"insert", "replace", "placeholder", "changeme", "example", "dummy", "xxxxxxxx", "...", "<", ">", "{", "}",
}

// isPlaceholderKey reports example keys and keys made of one repeated character (SA-10).
func isPlaceholderKey(key string) bool {
	lower := strings.ToLower(key)
	for _, p := range placeholderParts {
		if strings.Contains(lower, p) {
			return true
		}
	}
	return strings.Count(key, key[:1]) == len(key)
}

// ValidateModel checks a model name.
func ValidateModel(model string) (string, error) {
	model = strings.TrimSpace(model)
	if len(model) > MaxModelLength {
		return "", errors.New("the model name is too long")
	}
	for _, r := range model {
		if unicode.IsControl(r) {
			return "", errors.New("the model name contains control characters")
		}
	}
	return model, nil
}

// Validate normalises s and reports the first problem.
func (s *Settings) Validate() error {
	if _, ok := ProviderByID(s.DefaultProvider); !ok {
		return fmt.Errorf("unknown provider %q", s.DefaultProvider)
	}
	if s.Providers == nil {
		s.Providers = map[string]ProviderSettings{}
	}
	for id, ps := range s.Providers {
		if _, ok := ProviderByID(id); !ok {
			delete(s.Providers, id)
			continue
		}
		if id == "custom" && ps.BaseURL != "" {
			u, err := ValidateUpstreamURL(ps.BaseURL)
			if err != nil {
				return err
			}
			ps.BaseURL = u
		} else if id != "custom" {
			ps.BaseURL = ""
		}
		m, err := ValidateModel(ps.DefaultModel)
		if err != nil {
			return err
		}
		ps.DefaultModel = m
		s.Providers[id] = ps
	}
	if s.TimeoutSeconds == 0 {
		s.TimeoutSeconds = DefaultTimeoutSeconds
	}
	if s.TimeoutSeconds < MinTimeoutSeconds || s.TimeoutSeconds > MaxTimeoutSeconds {
		return fmt.Errorf("the timeout must be between %d and %d seconds", MinTimeoutSeconds, MaxTimeoutSeconds)
	}
	for _, v := range []int{s.MaxRequestsPerSession, s.MaxRequestsPerDay, s.MaxTokensPerDay} {
		if v < 0 || v > MaxCap {
			return errors.New("limits must be 0 (no limit) or a positive number")
		}
	}
	return nil
}

// UpstreamBase returns the fixed upstream base URL for a provider, or "" if it has none.
func (s Settings) UpstreamBase(id string) string {
	def, ok := ProviderByID(id)
	if !ok {
		return ""
	}
	if def.BaseURL != "" {
		return def.BaseURL
	}
	return s.Providers[id].BaseURL
}

// SettingsFile loads and saves settings.json (mode 0600) in the data folder.
type SettingsFile struct {
	mu   sync.Mutex
	path string
	cur  Settings
}

// SettingsFileName is the settings file inside the data folder.
const SettingsFileName = "settings.json"

// OpenSettings loads settings from dir, or defaults if the file does not exist or is
// damaged (a damaged file is reported but does not stop the Connector).
func OpenSettings(dir string) (*SettingsFile, error) {
	f := &SettingsFile{path: filepath.Join(dir, SettingsFileName), cur: DefaultSettings()}
	data, err := os.ReadFile(f.path)
	if errors.Is(err, os.ErrNotExist) {
		return f, nil
	}
	if err != nil {
		return f, errors.New("could not read settings; using defaults")
	}
	s := DefaultSettings()
	if json.Unmarshal(data, &s) != nil || s.Validate() != nil {
		return f, errors.New("settings file is damaged; using defaults")
	}
	f.cur = s
	return f, nil
}

// NewMemorySettings returns settings that are not saved (tests).
func NewMemorySettings(s Settings) *SettingsFile {
	return &SettingsFile{cur: s}
}

// Get returns a copy of the current settings.
func (f *SettingsFile) Get() Settings {
	f.mu.Lock()
	defer f.mu.Unlock()
	c := f.cur
	c.Providers = map[string]ProviderSettings{}
	for k, v := range f.cur.Providers {
		c.Providers[k] = v
	}
	return c
}

// Update validates and saves new settings.
func (f *SettingsFile) Update(s Settings) error {
	if err := s.Validate(); err != nil {
		return err
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.path != "" {
		if err := os.MkdirAll(filepath.Dir(f.path), 0o700); err != nil {
			return errors.New("could not create the data folder")
		}
		data, _ := json.MarshalIndent(s, "", "  ")
		if err := writeFilePrivate(f.path, data); err != nil {
			return err
		}
	}
	f.cur = s
	return nil
}
