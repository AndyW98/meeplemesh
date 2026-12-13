package connector

import (
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"html/template"
	"io"
	"net/http"
	"runtime"
	"strconv"
	"strings"
)

// Fixed messages for the page's notice line (the query parameter selects one; text from
// the request is never reflected into the page).
var notices = map[string]string{
	"saved":     "Saved.",
	"key_saved": "Saved. Your key is stored on this computer; it is never shown again or sent to Tabletop Simulator.",
	"forgot":    "The key was deleted from this computer.",
	"key_cleared": "Saved. The service's address changed, so its saved key was deleted: " +
		"paste the key for the new address. (A key is only ever sent to the address it was saved for.)",
	"bad_token":      "This page is out of date (the Connector was restarted). Reload the page and try again.",
	"autostart_fail": "Settings saved, but \"start with my computer\" could not be changed on this system.",
	"rules_saved":    "Rulebook saved. TTS can now look up rules from it.",
	"rules_forgot":   "Rulebook removed.",
	"e_rules_size":   "That file is too large (the limit is 2 MiB for a text file, 16 MiB for a PDF).",
	"e_rules_text":   "That file is neither plain text nor a PDF. Save the rules as a .txt, .md or .pdf file first.",
	"e_rules_empty":  "That file has no text.",
	"e_rules_store":  "The rulebook could not be saved on this computer.",
	"e_pdf_pages":    "That PDF has too many pages (the limit is 300). Split it, or save the rules you need as text.",
	"e_pdf_text":     "That PDF holds more than 2 MiB of text. Split it, or save the rules you need as text.",
	"e_pdf_locked":   "That PDF is encrypted or password-protected, so the Connector does not read it.",
	"e_pdf_broken":   "That PDF could not be read. Try saving or printing it again as a new PDF, or save the rules as text.",
	"e_pdf_no_text":  "No text was found in that PDF. Scanned rulebooks are pictures of pages; the Connector cannot read them (no OCR).",
	"e_pdf_slow":     "That PDF took too long to read. Try a smaller PDF, or save the rules as text.",
	"e_pdf_busy":     "The Connector is still busy with an earlier PDF. Restart the Connector and try again.",
	"locked":         "Settings are locked. Type the settings code shown in the Connector's window first.",
	"unlocked":       "Settings unlocked in this browser until the Connector stops.",
	"e_code":         "That settings code is not right. Look at the Connector's window and try again.",
	"e_code_renewed": "Too many wrong codes. The Connector's window now shows a new settings code.",
}

var pageTemplate = template.Must(template.New("page").Parse(`<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>MeepleMesh Connector</title>
<style nonce="{{.Nonce}}">
body{font-family:system-ui,-apple-system,"Segoe UI",sans-serif;max-width:46rem;margin:2rem auto;padding:0 1rem;line-height:1.5;color:#1d1d1f;background:#fafafa}
h1{font-size:1.6rem;margin-bottom:.2rem} h2{font-size:1.15rem;margin-top:2rem}
.box{background:#fff;border:1px solid #ddd;border-radius:8px;padding:1rem 1.2rem;margin:1rem 0}
.ok{color:#17692b;font-weight:600} .warn{background:#fff6dd;border-color:#e7c35a} .err{background:#fde8e8;border-color:#e08b8b}
label{display:block;font-weight:600;margin-top:.8rem} input[type=text],input[type=password],input[type=number],select{width:100%;padding:.45rem;font-size:1rem;box-sizing:border-box}
.hint{color:#555;font-size:.9rem} button{font-size:1rem;padding:.5rem 1.1rem;margin-top:1rem;cursor:pointer}
table{border-collapse:collapse;width:100%} td,th{text-align:left;padding:.3rem;border-bottom:1px solid #eee}
textarea{width:100%;height:12rem;font-family:monospace;font-size:.8rem}
</style></head><body>
<h1>MeepleMesh Connector</h1>
<p class="hint">Version {{.Status.Version}} &middot; running on this computer at {{.Status.SettingsURL}}
&middot; Third-party licence notices: <code>THIRD_PARTY_NOTICES.txt</code>, next to this program in the download you installed it from</p>
{{if .Notice}}<div class="box {{if .NoticeBad}}err{{end}}" role="status">{{.Notice}}</div>{{end}}

<div class="box">
<strong>What this does.</strong> The Connector keeps your AI provider's API key on this computer and adds it to
requests from Tabletop Simulator. <strong>Your key never enters Tabletop Simulator</strong>: it is not in your save
files, chat or other players' games. Only this computer can talk to the Connector, and it only sends requests to the
provider you choose below. Keep it running while you play; close its window to stop it.
</div>

{{if .KeyStoreNote}}<div class="box warn"><strong>Where keys are kept:</strong> {{.KeyStoreNote}}
The file is <code>{{.KeyFile}}</code>.</div>
{{else}}<p class="hint">Keys are kept in your system's credential store ({{.KeyStoreName}}).</p>{{end}}

{{if not .Unlocked}}<div class="box warn"><strong>Settings are locked.</strong> To change keys, limits or the rulebook,
type the <strong>settings code</strong> shown in the Connector's window. Other programs on this computer can see this page, but
not that window, so they cannot change your settings.
<form method="post" action="/settings/unlock" autocomplete="off"><input type="hidden" name="token" value="{{.Token}}">
<label for="code">Settings code</label><input type="text" id="code" name="code" inputmode="numeric" maxlength="12" spellcheck="false">
<button type="submit">Unlock</button></form></div>{{end}}

<h2>Your providers</h2>
<table><tr><th>Provider</th><th>Key</th><th></th></tr>
{{range .Providers}}<tr><td>{{.Label}}{{if .UpstreamHost}} <span class="hint">({{.UpstreamHost}})</span>{{end}}</td>
<td>{{if .KeyConfigured}}<span class="ok">Key saved</span>{{if eq .LastProblem "key_rejected"}} &mdash; <strong>rejected by the provider, paste a new one</strong>{{end}}{{else}}No key yet{{end}}</td>
<td>{{if .KeyConfigured}}<form method="post" action="/settings/forget"><input type="hidden" name="token" value="{{$.Token}}"><input type="hidden" name="provider" value="{{.ID}}"><button type="submit">Delete key</button></form>{{end}}</td></tr>
{{end}}</table>

<h2>Add or change a key</h2>
<form method="post" action="/settings/save" autocomplete="off">
<input type="hidden" name="token" value="{{.Token}}">
<label for="provider">1. Choose your provider</label>
<select id="provider" name="provider">{{range .Catalog}}<option value="{{.ID}}"{{if eq .ID $.Settings.DefaultProvider}} selected{{end}}>{{.Label}}</option>{{end}}</select>
<p class="hint">{{range .Catalog}}<strong>{{.Label}}:</strong> {{.Help}}<br>{{end}}</p>
<label for="custom_base_url">Address (only for "Other")</label>
<input type="text" id="custom_base_url" name="custom_base_url" value="{{.CustomURL}}" placeholder="https://example.com/v1">
<label for="api_key">2. Paste your API key</label>
<input type="password" id="api_key" name="api_key" value="" placeholder="Leave empty to keep the saved key" spellcheck="false">
<label for="default_model">3. Default model (optional)</label>
<input type="text" id="default_model" name="default_model" value="{{.DefaultModel}}" placeholder="for example gpt-4o-mini">
<p class="hint">Used when Tabletop Simulator does not name a model. You can also pick a model in the MeepleMesh panel in the game.</p>

<h2>Limits (optional)</h2>
<p class="hint">0 means no limit. When a limit is reached, the game shows a clear message and the AI pauses.
The Connector counts requests and the tokens the provider reports; it cannot see your bill.</p>
<label for="max_req_session">Most requests per session (until the Connector is closed)</label>
<input type="number" min="0" id="max_req_session" name="max_req_session" value="{{.Settings.MaxRequestsPerSession}}">
<label for="max_req_day">Most requests per day</label>
<input type="number" min="0" id="max_req_day" name="max_req_day" value="{{.Settings.MaxRequestsPerDay}}">
<label for="max_tokens_day">Most tokens per day</label>
<input type="number" min="0" id="max_tokens_day" name="max_tokens_day" value="{{.Settings.MaxTokensPerDay}}">
<label for="timeout_s">How long to wait for the provider (seconds)</label>
<input type="number" min="5" max="600" id="timeout_s" name="timeout_s" value="{{.Settings.TimeoutSeconds}}">
<p class="hint">Today: {{.Status.Usage.DayRequests}} requests, {{.Status.Usage.DayTokens}} tokens. This session: {{.Status.Usage.SessionRequests}} requests.</p>

<label><input type="checkbox" name="start_with_computer" value="1"{{if .Settings.StartWithComputer}} checked{{end}}> Start the Connector when I log in to this computer</label>
<p class="hint">Off by default. You can always start it by opening the downloaded file.</p>
<button type="submit">Save</button>
</form>

<h2>Rulebook</h2>
<div class="box">
<p class="hint">Add your game's rules (a .txt or .md file up to 2 MiB, or a PDF with text up to 16 MiB and
300 pages) so Tabletop Simulator can look up rules while you play. A PDF's text is extracted on this computer;
scanned PDFs (pictures of pages) cannot be read. The rulebook stays on this computer and is never sent to MeepleMesh's
developers; Tabletop Simulator only receives the few short sections it asks for.</p>
{{if .RulebookLoaded}}<p>Loaded: {{.RulebookName}} &mdash; {{.RulebookSections}} sections.</p>{{else}}<p>No rulebook loaded.</p>{{end}}
<form method="post" action="/settings/rules" enctype="multipart/form-data">
<input type="hidden" name="token" value="{{$.Token}}">
<label for="rulebook_file">Rulebook file</label>
<input type="file" id="rulebook_file" name="rulebook" accept=".txt,.md,.pdf,text/plain,text/markdown,application/pdf">
<button type="submit">Upload rulebook</button>
</form>
{{if .RulebookLoaded}}<form method="post" action="/settings/rules/forget">
<input type="hidden" name="token" value="{{$.Token}}">
<button type="submit">Remove rulebook</button>
</form>{{end}}
</div>

<h2>Next step</h2>
<p>Go back to Tabletop Simulator. The MeepleMesh setup guide finds the Connector by itself within a few seconds.</p>

<h2>Problems?</h2>
<p>Copy a diagnostics report for a bug report. It never contains your key.</p>
<button type="button" id="diag">Copy diagnostics</button>
<textarea id="diagtext" readonly hidden></textarea>
<script nonce="{{.Nonce}}">
document.getElementById("diag").addEventListener("click", async function () {
  const r = await fetch("/settings/diagnostics", {headers: {"X-MeepleMesh-Token": "{{.Token}}"}});
  const text = await r.text();
  const area = document.getElementById("diagtext");
  area.value = text; area.hidden = false; area.select();
  try { await navigator.clipboard.writeText(text); this.textContent = "Copied"; }
  catch (e) { this.textContent = "Select the text below and copy it"; }
});
</script>
</body></html>
`))

type pageData struct {
	Token, Nonce, Notice string
	NoticeBad, Unlocked  bool
	Status               Status
	Settings             Settings
	Catalog              []ProviderDef
	Providers            []ProviderStatus
	KeyStoreNote         string
	KeyFile              string
	KeyStoreName         string
	CustomURL            string
	DefaultModel         string
	RulebookLoaded       bool
	RulebookName         string
	RulebookSections     int
}

func keyStoreName() string {
	switch runtime.GOOS {
	case "windows":
		return "Windows Credential Manager"
	case "darwin":
		return "macOS Keychain"
	default:
		return "Secret Service"
	}
}

func (s *Server) handlePage(w http.ResponseWriter, r *http.Request) {
	nonce := make([]byte, 16)
	_, _ = rand.Read(nonce)
	set := s.settings.Get()
	st := s.StatusSnapshot()
	rb := s.currentRulebook()
	rbName, rbSections, _ := rb.Summary()
	code := r.URL.Query().Get("n")
	d := pageData{
		Token: s.csrf, Nonce: base64.StdEncoding.EncodeToString(nonce), Notice: notices[code],
		NoticeBad: code == "bad_token" || code == "autostart_fail" || code == "locked" || strings.HasPrefix(code, "e_"),
		Unlocked:  s.present(r),
		Status:    st, Settings: set, Catalog: Catalog, Providers: st.Providers,
		KeyStoreNote: s.opts.KeyStoreNote, KeyStoreName: keyStoreName(),
		CustomURL: set.Providers["custom"].BaseURL, DefaultModel: set.Providers[set.DefaultProvider].DefaultModel,
		RulebookLoaded: rb != nil, RulebookName: rbName, RulebookSections: rbSections,
	}
	if s.keys.Kind() == "file" {
		if fs, ok := s.keys.(*fileStore); ok {
			d.KeyFile = fs.path
		}
	}
	if msg, ok := formErrors[code]; ok {
		d.Notice = msg
	}
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'nonce-"+d.Nonce+"'; script-src 'nonce-"+d.Nonce+
		"'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_ = pageTemplate.Execute(w, d)
}

// Form problems, by code (never the submitted text).
var formErrors = map[string]string{
	"e_provider": "Choose a provider from the list.",
	"e_key":      "That key does not look right (too short, too long, an example key, or it contains spaces). Copy it again from your provider.",
	"e_url":      "The address for \"Other\" must start with https:// and must not contain a user name, password, ? or #.",
	"e_model":    "The model name is not valid.",
	"e_number":   "Limits must be 0 or a positive whole number, and the wait time between 5 and 600 seconds.",
	"e_store":    "The key could not be saved on this computer. Copy diagnostics and report the problem.",
	"e_save":     "The settings could not be saved. Copy diagnostics and report the problem.",
}

func redirect(w http.ResponseWriter, r *http.Request, code string) {
	http.Redirect(w, r, "/?n="+code, http.StatusSeeOther)
}

func formInt(r *http.Request, name string) (int, bool) {
	v := strings.TrimSpace(r.PostFormValue(name))
	if v == "" {
		return 0, true
	}
	n, err := strconv.Atoi(v)
	return n, err == nil && n >= 0 && n <= MaxCap
}

func (s *Server) handleSave(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
	if !s.checkCSRF(r) {
		s.log.Printf("settings save refused: bad token")
		redirect(w, r, "bad_token")
		return
	}
	if !s.requirePresence(w, r, "settings save") {
		return
	}
	set := s.settings.Get()
	id := r.PostFormValue("provider")
	if _, ok := ProviderByID(id); !ok {
		redirect(w, r, "e_provider")
		return
	}
	ps := set.Providers[id]
	// A saved key is bound to the address it was saved for (audit SA-1). Anything on
	// this computer can read this page and its token (the token only stops other web
	// pages), so without this a local program, or a script in any TTS mod, could point
	// "custom" at its own server and receive the saved key with the next request.
	addressChanged := false
	if id == "custom" {
		u, err := ValidateUpstreamURL(r.PostFormValue("custom_base_url"))
		if err != nil {
			redirect(w, r, "e_url")
			return
		}
		// From "" too: a key left over from lost settings must not follow a new address.
		addressChanged = u != ps.BaseURL
		ps.BaseURL = u
	}
	model, err := ValidateModel(r.PostFormValue("default_model"))
	if err != nil {
		redirect(w, r, "e_model")
		return
	}
	ps.DefaultModel = model
	set.Providers[id] = ps
	set.DefaultProvider = id
	var ok1, ok2, ok3, ok4 bool
	set.MaxRequestsPerSession, ok1 = formInt(r, "max_req_session")
	set.MaxRequestsPerDay, ok2 = formInt(r, "max_req_day")
	set.MaxTokensPerDay, ok3 = formInt(r, "max_tokens_day")
	set.TimeoutSeconds, ok4 = formInt(r, "timeout_s")
	if !ok1 || !ok2 || !ok3 || !ok4 || set.Validate() != nil {
		redirect(w, r, "e_number")
		return
	}
	wantAutostart := r.PostFormValue("start_with_computer") == "1"

	notice := "saved"
	raw := r.PostFormValue("api_key")
	newKey := strings.TrimSpace(raw) != ""
	if newKey {
		if _, err := ValidateKey(raw); err != nil {
			redirect(w, r, "e_key")
			return
		}
	}
	if addressChanged && !newKey && s.hasKey(id) {
		// Delete before the new address is saved: if deleting fails, nothing changes.
		if err := s.keys.Delete(id); err != nil {
			s.log.Printf("settings: key store delete failed for %s", id)
			redirect(w, r, "e_store")
			return
		}
		s.mu.Lock()
		delete(s.checks, id)
		delete(s.lastProb, id)
		s.mu.Unlock()
		notice = "key_cleared"
		s.log.Printf("settings: address changed, key deleted for %s", id)
	}
	if newKey {
		key, _ := ValidateKey(raw)
		s.red.Add(key)
		if err := s.keys.Set(id, key); err != nil {
			s.log.Printf("settings: key store write failed for %s", id)
			redirect(w, r, "e_store")
			return
		}
		s.mu.Lock()
		delete(s.checks, id)
		delete(s.lastProb, id)
		s.mu.Unlock()
		notice = "key_saved"
		s.log.Printf("settings: key saved for %s (%s store)", id, s.keys.Kind())
	}
	autostartFailed := false
	if wantAutostart != set.StartWithComputer {
		if err := s.autostart.Set(wantAutostart); err != nil {
			autostartFailed = true
			s.log.Printf("settings: start with computer could not be changed")
		} else {
			set.StartWithComputer = wantAutostart
		}
	}
	if err := s.settings.Update(set); err != nil {
		redirect(w, r, "e_save")
		return
	}
	s.log.Printf("settings saved: default provider %s", id)
	if autostartFailed {
		notice = "autostart_fail"
	}
	redirect(w, r, notice)
}

func (s *Server) handleForget(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 16<<10)
	if !s.checkCSRF(r) {
		redirect(w, r, "bad_token")
		return
	}
	if !s.requirePresence(w, r, "key delete") {
		return
	}
	id := r.PostFormValue("provider")
	if _, ok := ProviderByID(id); !ok {
		redirect(w, r, "e_provider")
		return
	}
	// The redactor keeps the old value for the rest of this run.
	if err := s.keys.Delete(id); err != nil {
		redirect(w, r, "e_store")
		return
	}
	s.mu.Lock()
	delete(s.checks, id)
	delete(s.lastProb, id)
	s.mu.Unlock()
	s.log.Printf("settings: key deleted for %s", id)
	redirect(w, r, "forgot")
}

// handleRulesUpload stores a rulebook file the host picked. The body is bounded, the
// form is parsed before the CSRF check (the token rides inside the multipart form), and
// nothing user-supplied is ever logged or reflected: failures use fixed notice codes.
// A PDF (sniffed from its first bytes) is turned into text first; only that text is kept.
// The whole upload fits the in-memory form limit, so it is never spooled to a temp file.
func (s *Server) handleRulesUpload(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, MaxPDFBytes+(64<<10))
	if err := r.ParseMultipartForm(MaxPDFBytes + (64 << 10)); err != nil {
		redirect(w, r, "e_rules_size")
		return
	}
	if !s.checkCSRF(r) {
		s.log.Printf("rulebook upload refused: bad token")
		redirect(w, r, "bad_token")
		return
	}
	if !s.requirePresence(w, r, "rulebook upload") {
		return
	}
	if s.opts.DataDir == "" {
		redirect(w, r, "e_rules_store")
		return
	}
	file, header, err := r.FormFile("rulebook")
	if err != nil {
		redirect(w, r, "e_rules_empty")
		return
	}
	defer func() { _ = file.Close() }()
	// One byte over the limit is enough to tell "too large" from "just fits"; the
	// checks below reject it. A stream error can only come from this read.
	data, err := io.ReadAll(io.LimitReader(file, MaxPDFBytes+1))
	if err != nil {
		redirect(w, r, "e_rules_size")
		return
	}
	fromPDF := IsPDF(data)
	if fromPDF {
		text, err := ExtractPDFText(data)
		if code := pdfNotice(err); code != "" {
			s.log.Printf("rulebook upload refused: PDF %s", code)
			redirect(w, r, code)
			return
		}
		data = text // only the extracted text is parsed and saved
	}
	rb, err := ParseRulebook(header.Filename, data)
	switch {
	case errors.Is(err, ErrRulebookTooLarge):
		redirect(w, r, "e_rules_size")
		return
	case errors.Is(err, ErrRulebookNotText):
		redirect(w, r, "e_rules_text")
		return
	case errors.Is(err, ErrRulebookEmpty):
		redirect(w, r, "e_rules_empty")
		return
	case err != nil:
		redirect(w, r, "e_rules_size")
		return
	}
	if err := SaveRulebook(s.opts.DataDir, rb, data); err != nil {
		s.log.Printf("rulebook: could not be saved on this computer")
		redirect(w, r, "e_rules_store")
		return
	}
	s.mu.Lock()
	s.rules = rb
	s.mu.Unlock()
	source := ""
	if fromPDF {
		source = " (from a PDF)"
	}
	s.log.Printf("rulebook saved: %d sections, %d bytes%s", len(rb.Sections), rb.Bytes, source)
	redirect(w, r, "rules_saved")
}

// pdfNotice maps an ExtractPDFText error to its fixed notice code ("" for no error).
func pdfNotice(err error) string {
	switch {
	case err == nil:
		return ""
	case errors.Is(err, ErrPDFTooLarge):
		return "e_rules_size"
	case errors.Is(err, ErrPDFTooManyPages):
		return "e_pdf_pages"
	case errors.Is(err, ErrPDFTextTooLarge):
		return "e_pdf_text"
	case errors.Is(err, ErrPDFEncrypted):
		return "e_pdf_locked"
	case errors.Is(err, ErrPDFNoText):
		return "e_pdf_no_text"
	case errors.Is(err, ErrPDFTimeout):
		return "e_pdf_slow"
	case errors.Is(err, ErrPDFBusy):
		return "e_pdf_busy"
	default:
		return "e_pdf_broken"
	}
}

func (s *Server) handleRulesForget(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 16<<10)
	if !s.checkCSRF(r) {
		redirect(w, r, "bad_token")
		return
	}
	if !s.requirePresence(w, r, "rulebook removal") {
		return
	}
	if err := DeleteRulebook(s.opts.DataDir); err != nil {
		redirect(w, r, "e_rules_store")
		return
	}
	s.mu.Lock()
	s.rules = nil
	s.mu.Unlock()
	s.log.Printf("rulebook removed")
	redirect(w, r, "rules_forgot")
}

// Diagnostics returns a redacted plain-text report for bug reports.
func (s *Server) Diagnostics() string {
	st := s.StatusSnapshot()
	var b strings.Builder
	fmt.Fprintf(&b, "MeepleMesh Connector diagnostics (no keys are included)\n")
	fmt.Fprintf(&b, "version: %s\napi: %d\nos: %s/%s\nport: %d\nkey store: %s\n", st.Version, st.API, runtime.GOOS, runtime.GOARCH, s.getPort(), st.KeyStore)
	if s.opts.KeyStoreNote != "" {
		fmt.Fprintf(&b, "key store note: %s\n", s.opts.KeyStoreNote)
	}
	fmt.Fprintf(&b, "default provider: %s\n", st.DefaultProvider)
	for _, p := range st.Providers {
		fmt.Fprintf(&b, "provider %s: key_configured=%t default_model=%q upstream=%s last_problem=%s\n",
			p.ID, p.KeyConfigured, p.DefaultModel, p.UpstreamHost, p.LastProblem)
	}
	fmt.Fprintf(&b, "limits: %v\nusage: %+v\nuptime: %s\n", st.Limits, st.Usage, s.now().Sub(s.started).Round(1e9))
	b.WriteString("recent log:\n")
	for _, l := range s.log.Lines() {
		b.WriteString("  " + l + "\n")
	}
	return s.red.String(b.String())
}

func (s *Server) handleDiagnostics(w http.ResponseWriter, r *http.Request) {
	if !s.checkCSRF(r) {
		writeError(w, http.StatusForbidden, "bad_token", "Reload the settings page and try again.")
		return
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	_, _ = w.Write([]byte(s.Diagnostics()))
}
