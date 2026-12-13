package connector

// SA-3 (#71): user presence for settings changes.
//
// The settings page's CSRF token only stops other web pages: any program on this
// computer can read the page and its token. So every settings change also needs the
// browser to have been unlocked with a short code that the Connector prints only in
// its own window (Options.Presence, normally the console), never in the log ring,
// the diagnostics, the page or any HTTP answer. A program that can only make HTTP
// requests to the Connector cannot complete this step alone.
//
// Unlocking sets a random, HttpOnly, SameSite=Strict session cookie that is valid
// until the Connector stops. Five wrong codes replace the code with a new one, printed
// in the window again, so guessing is not practical (1 in 200,000 per code).

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"strings"
)

// PresenceCookie is the session cookie set by a successful unlock.
const PresenceCookie = "mm_presence"

// MaxPresenceFailures wrong codes replace the code.
const MaxPresenceFailures = 5

type presence struct {
	out     io.Writer
	code    string
	session string
	fails   int
}

func newPresenceCode() string {
	n, err := rand.Int(rand.Reader, big.NewInt(1_000_000))
	if err != nil {
		panic("no secure random source")
	}
	return fmt.Sprintf("%06d", n.Int64())
}

func newPresence(out io.Writer) *presence {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		panic("no secure random source")
	}
	p := &presence{out: out, session: hex.EncodeToString(b), code: newPresenceCode()}
	return p
}

// announce prints the code in the Connector's window (never through the log).
func (p *presence) announce(prefix string) {
	if p.out != nil {
		fmt.Fprintf(p.out, " %sSettings code: %s  (type it on the settings page to change settings)\n", prefix, spaced(p.code))
	}
}

func spaced(code string) string { return code[:3] + " " + code[3:] }

// PrintPresenceCode prints the current settings code in the Connector's window.
func (s *Server) PrintPresenceCode() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.presence.announce("")
}

// present reports whether r comes from a browser that was unlocked.
func (s *Server) present(r *http.Request) bool {
	c, err := r.Cookie(PresenceCookie)
	if err != nil || c.Value == "" {
		return false
	}
	s.mu.Lock()
	session := s.presence.session
	s.mu.Unlock()
	return subtle.ConstantTimeCompare([]byte(c.Value), []byte(session)) == 1
}

// requirePresence refuses a settings change from a browser that was not unlocked.
func (s *Server) requirePresence(w http.ResponseWriter, r *http.Request, what string) bool {
	if s.present(r) {
		return true
	}
	s.log.Printf("%s refused: settings are locked (no settings code entered)", what)
	redirect(w, r, "locked")
	return false
}

func (s *Server) handleUnlock(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 4<<10)
	if !s.checkCSRF(r) {
		redirect(w, r, "bad_token")
		return
	}
	given := strings.Join(strings.Fields(r.PostFormValue("code")), "")
	s.mu.Lock()
	ok := len(given) == len(s.presence.code) &&
		subtle.ConstantTimeCompare([]byte(given), []byte(s.presence.code)) == 1
	session := s.presence.session
	renewed := false
	if ok {
		s.presence.fails = 0
	} else {
		s.presence.fails++
		if s.presence.fails >= MaxPresenceFailures {
			s.presence.fails = 0
			s.presence.code = newPresenceCode()
			s.presence.announce("Too many wrong codes. New ")
			renewed = true
		}
	}
	s.mu.Unlock()
	if !ok {
		s.log.Printf("settings unlock refused: wrong code")
		if renewed {
			redirect(w, r, "e_code_renewed")
		} else {
			redirect(w, r, "e_code")
		}
		return
	}
	http.SetCookie(w, &http.Cookie{
		Name: PresenceCookie, Value: session, Path: "/",
		HttpOnly: true, SameSite: http.SameSiteStrictMode,
	})
	s.log.Printf("settings unlocked in a browser")
	redirect(w, r, "unlocked")
}
