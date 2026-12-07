package connector

// Rulebooks are user-provided, copyrighted text: the host picks a rulebook file on the
// Connector's settings page, and TTS later asks for the few sections relevant to a game
// decision. Rulebook text is never logged and never leaves this computer, except as the
// bounded excerpts TTS asks for over the loopback listener. Parsing and search are pure
// (no HTTP, no files, no settings); the storage helpers at the bottom are the only part
// that touches the disk.

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Rulebook size, sectioning and search limits.
const (
	MaxRulebookBytes   = 2 << 20 // 2 MiB of text
	MaxSectionChars    = 2000
	TargetChunkChars   = 1500
	MaxSections        = 2000
	MaxHeadingChars    = 120
	DefaultSearchLimit = 3
	MaxSearchLimit     = 5
	MaxSearchTextBytes = 6000
	MaxQueryChars      = 200
)

// RuleSection is one slice of a rulebook the TTS module may be given.
type RuleSection struct {
	ID      int    `json:"id"`
	Heading string `json:"heading"`
	Text    string `json:"text"`
}

// Rulebook is a parsed rulebook file.
type Rulebook struct {
	Name     string
	Sections []RuleSection
	Bytes    int
}

// RuleHit is one section returned by Search, with its match score.
type RuleHit struct {
	ID      int    `json:"id"`
	Heading string `json:"heading"`
	Text    string `json:"text"`
	Score   int    `json:"score"`
}

// Errors ParseRulebook returns for files that are not usable rulebooks.
var (
	ErrRulebookTooLarge = errors.New("rulebook is larger than 2 MiB")
	ErrRulebookNotText  = errors.New("rulebook must be UTF-8 text (PDFs are converted to text before parsing)")
	ErrRulebookEmpty    = errors.New("rulebook has no text")
)

// ParseRulebook turns rulebook file contents into bounded sections. Lines starting with
// one to six "#" and a space are Markdown headings and start a new section; without any
// heading the text is chunked into "Part N" sections instead.
func ParseRulebook(name string, data []byte) (*Rulebook, error) {
	if len(data) > MaxRulebookBytes {
		return nil, ErrRulebookTooLarge
	}
	if !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0 {
		return nil, ErrRulebookNotText
	}
	text := strings.TrimPrefix(string(data), "\ufeff") // a leading UTF-8 BOM
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")

	ruleName := cleanRulebookName(name)
	type draft struct {
		heading string
		lines   []string
	}
	var drafts []draft
	hasHeading := false
	for _, line := range strings.Split(text, "\n") {
		if h, ok := ruleHeading(line); ok {
			hasHeading = true
			drafts = append(drafts, draft{heading: h})
			continue
		}
		if len(drafts) == 0 {
			drafts = append(drafts, draft{}) // text before the first heading
		}
		drafts[len(drafts)-1].lines = append(drafts[len(drafts)-1].lines, line)
	}
	if !hasHeading {
		// No headings at all: chunk paragraphs into bounded "Part N" sections.
		drafts = nil
		var cur []string
		curRunes := 0
		for _, para := range ruleParagraphs(text) {
			n := utf8.RuneCountInString(para)
			if len(cur) > 0 && curRunes+2+n > TargetChunkChars {
				drafts = append(drafts, draft{heading: "Part " + strconv.Itoa(len(drafts)+1), lines: []string{strings.Join(cur, "\n\n")}})
				cur, curRunes = nil, 0
			}
			sep := 0
			if len(cur) > 0 {
				sep = 2 // the "\n\n" joining paragraphs
			}
			cur = append(cur, para)
			curRunes += sep + n
		}
		if len(cur) > 0 {
			drafts = append(drafts, draft{heading: "Part " + strconv.Itoa(len(drafts)+1), lines: []string{strings.Join(cur, "\n\n")}})
		}
	}

	var sections []RuleSection
	for _, d := range drafts {
		t := strings.TrimSpace(strings.Join(d.lines, "\n"))
		if t == "" && d.heading == "" {
			continue
		}
		if utf8.RuneCountInString(t) <= MaxSectionChars {
			sections = append(sections, RuleSection{Heading: d.heading, Text: t})
			continue
		}
		for i, part := range splitLongText(t) {
			h := d.heading
			if i > 0 {
				h = clipRunes(h+" (part "+strconv.Itoa(i+1)+")", MaxHeadingChars)
			}
			sections = append(sections, RuleSection{Heading: h, Text: part})
		}
	}
	if len(sections) > MaxSections {
		sections = sections[:MaxSections]
	}
	if len(sections) == 0 {
		return nil, ErrRulebookEmpty
	}
	for i := range sections {
		sections[i].ID = i + 1
	}
	return &Rulebook{Name: ruleName, Sections: sections, Bytes: len(data)}, nil
}

// Search returns the sections whose tokens best match the query, most relevant first.
// Hits are copies, and the texts they carry never exceed MaxSearchTextBytes in total.
func (rb *Rulebook) Search(query string, limit int) []RuleHit {
	if limit <= 0 {
		limit = DefaultSearchLimit
	}
	if limit > MaxSearchLimit {
		limit = MaxSearchLimit
	}
	query = clipRunes(query, MaxQueryChars)

	// Tokenise the query, dropping duplicates but keeping the first-seen order.
	var qTokens []string
	seen := map[string]bool{}
	for _, t := range ruleTokens(query) {
		if !seen[t] {
			seen[t] = true
			qTokens = append(qTokens, t)
		}
	}
	if len(qTokens) == 0 {
		return []RuleHit{}
	}

	type scored struct {
		sec   RuleSection
		score int
	}
	var hits []scored
	for _, sec := range rb.Sections {
		headToks := ruleTokens(sec.Heading)
		textToks := ruleTokens(sec.Text)
		score := 0
		for _, t := range qTokens {
			n := 0
			for _, h := range headToks {
				if h == t {
					n++
				}
			}
			score += 3 * n // a heading mention outranks body mentions
			for _, x := range textToks {
				if x == t {
					score++
				}
			}
		}
		if score > 0 {
			hits = append(hits, scored{sec: sec, score: score})
		}
	}
	sort.Slice(hits, func(i, j int) bool {
		if hits[i].score != hits[j].score {
			return hits[i].score > hits[j].score
		}
		return hits[i].sec.ID < hits[j].sec.ID
	})

	// Keep at most `limit` hits, capped in total by MaxSearchTextBytes; the last one
	// may be cut short (with "…") to fit the remaining budget.
	out := make([]RuleHit, 0, len(hits))
	total := 0
	for _, h := range hits {
		if len(out) >= limit {
			break
		}
		n := len(h.sec.Text)
		if total+n <= MaxSearchTextBytes {
			out = append(out, ruleHitOf(h.sec, h.score))
			total += n
			continue
		}
		room := MaxSearchTextBytes - total
		const ell = "…"
		if room <= len(ell) {
			break // not even room for the ellipsis; stop here
		}
		cut := ruleHitOf(h.sec, h.score)
		cut.Text = clipBytes(cut.Text, room-len(ell)) + ell
		out = append(out, cut)
		break
	}
	return out
}

// Summary reports the rulebook's name, section count and size; a nil rulebook is empty.
func (rb *Rulebook) Summary() (name string, sections int, bytes int) {
	if rb == nil {
		return "", 0, 0
	}
	return rb.Name, len(rb.Sections), rb.Bytes
}

func ruleHitOf(sec RuleSection, score int) RuleHit {
	return RuleHit{ID: sec.ID, Heading: sec.Heading, Text: sec.Text, Score: score}
}

// ruleHeading reports whether line is a Markdown heading ("# " up to "###### ") and
// returns its (trimmed, bounded) heading text.
func ruleHeading(line string) (string, bool) {
	n := 0
	for n < len(line) && n < 6 && line[n] == '#' {
		n++
	}
	if n == 0 || n >= len(line) || line[n] != ' ' {
		return "", false
	}
	return clipRunes(strings.TrimSpace(line[n:]), MaxHeadingChars), true
}

// ruleParagraphs splits text into paragraphs separated by blank lines.
func ruleParagraphs(text string) []string {
	var paras []string
	var cur []string
	for _, line := range strings.Split(text, "\n") {
		if strings.TrimSpace(line) == "" {
			if len(cur) > 0 {
				paras = append(paras, strings.Join(cur, "\n"))
				cur = nil
			}
			continue
		}
		cur = append(cur, line)
	}
	if len(cur) > 0 {
		paras = append(paras, strings.Join(cur, "\n"))
	}
	return paras
}

// splitLongText cuts text into consecutive parts of at most MaxSectionChars runes,
// preferring the last line break or space in each window's second half. Parts are
// trimmed; the result is never empty.
func splitLongText(text string) []string {
	var parts []string
	runes := []rune(text)
	for len(runes) > MaxSectionChars {
		cut := MaxSectionChars
		for i := MaxSectionChars - 1; i >= MaxSectionChars/2; i-- {
			if runes[i] == '\n' || runes[i] == ' ' {
				cut = i
				break
			}
		}
		parts = append(parts, strings.TrimSpace(string(runes[:cut])))
		runes = runes[cut:]
	}
	return append(parts, strings.TrimSpace(string(runes)))
}

// ruleTokens splits s into lowercase words of at least 3 letters/digits, dropping a
// small fixed set of stopwords. Duplicates are kept (callers count occurrences).
var ruleStopwords = map[string]bool{
	"the": true, "and": true, "for": true, "are": true, "with": true, "that": true,
	"this": true, "from": true, "you": true, "your": true, "can": true, "not": true,
	"but": true, "its": true, "into": true, "when": true, "then": true, "than": true,
	"each": true, "any": true, "all": true, "has": true, "have": true, "may": true,
	"must": true, "one": true,
}

func ruleTokens(s string) []string {
	var out []string
	var cur []rune
	for _, r := range strings.ToLower(s) {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			cur = append(cur, r)
			continue
		}
		if len(cur) >= 3 {
			if t := string(cur); !ruleStopwords[t] {
				out = append(out, t)
			}
		}
		cur = nil
	}
	if len(cur) >= 3 {
		if t := string(cur); !ruleStopwords[t] {
			out = append(out, t)
		}
	}
	return out
}

// cleanRulebookName keeps a display name for a rulebook file: the part after the last
// path separator, printable runes only, trimmed, at most 80 runes.
func cleanRulebookName(name string) string {
	if i := strings.LastIndexAny(name, `/\`); i >= 0 {
		name = name[i+1:]
	}
	var b strings.Builder
	for _, r := range name {
		if unicode.IsPrint(r) {
			b.WriteRune(r)
		}
	}
	s := strings.Trim(b.String(), " ")
	if s == "" {
		return "rulebook"
	}
	return clipRunes(s, 80)
}

// clipRunes cuts s to at most n runes, on a rune boundary.
func clipRunes(s string, n int) string {
	if utf8.RuneCountInString(s) <= n {
		return s
	}
	return string([]rune(s)[:n])
}

// clipBytes cuts s to at most n bytes, on a rune boundary.
func clipBytes(s string, n int) string {
	if len(s) <= n {
		return s
	}
	i := 0
	for {
		_, size := utf8.DecodeRuneInString(s[i:])
		if i+size > n {
			break
		}
		i += size
	}
	return s[:i]
}

// --- storage in the Connector's data folder ---

// File names of the saved rulebook inside the data folder.
const (
	RulebookFileName = "rulebook.txt"
	RulebookNameFile = "rulebook-name.txt"
)

// LoadRulebook reads the rulebook stored in dir. An empty dir or a missing rulebook
// file means "no rulebook": it returns (nil, nil). The display name comes from the
// name file; a missing, empty or unreadable name file falls back to "rulebook".
func LoadRulebook(dir string) (*Rulebook, error) {
	if dir == "" {
		return nil, nil
	}
	data, err := os.ReadFile(filepath.Join(dir, RulebookFileName))
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, err
	}
	name := "rulebook"
	if b, err := os.ReadFile(filepath.Join(dir, RulebookNameFile)); err == nil {
		if n := strings.TrimSpace(string(b)); n != "" {
			name = n
		}
	}
	return ParseRulebook(name, data)
}

// SaveRulebook stores the original bytes and the display name in dir as private files.
func SaveRulebook(dir string, rb *Rulebook, data []byte) error {
	if err := writeFilePrivate(filepath.Join(dir, RulebookFileName), data); err != nil {
		return err
	}
	return writeFilePrivate(filepath.Join(dir, RulebookNameFile), []byte(rb.Name))
}

// DeleteRulebook removes both files; a missing file is not an error. An empty dir has
// nothing to remove (it would name a file in the working directory otherwise).
func DeleteRulebook(dir string) error {
	if dir == "" {
		return nil
	}
	for _, name := range []string{RulebookFileName, RulebookNameFile} {
		if err := os.Remove(filepath.Join(dir, name)); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return nil
}
