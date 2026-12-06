package connector

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"unicode/utf8"
)

func mustRulebook(t *testing.T, src string) *Rulebook {
	t.Helper()
	rb, err := ParseRulebook("t.md", []byte(src))
	if err != nil {
		t.Fatalf("ParseRulebook: %v", err)
	}
	return rb
}

func TestParseRulebookHeadings(t *testing.T) {
	rb := mustRulebook(t, "intro line\n#hashtag is body\n# Alpha\nalpha body\n###### Deep heading\ndeep body\n####### seven hashes is body\n")
	if len(rb.Sections) != 3 {
		t.Fatalf("got %d sections: %+v", len(rb.Sections), rb.Sections)
	}
	want := []RuleSection{
		{ID: 1, Heading: "", Text: "intro line\n#hashtag is body"},
		{ID: 2, Heading: "Alpha", Text: "alpha body"},
		{ID: 3, Heading: "Deep heading", Text: "deep body\n####### seven hashes is body"},
	}
	for i, w := range want {
		if rb.Sections[i] != w {
			t.Fatalf("section %d = %+v, want %+v", i+1, rb.Sections[i], w)
		}
	}
	// Headings are cut to MaxHeadingChars runes.
	rb = mustRulebook(t, "# "+strings.Repeat("x", 130)+"\n")
	if got := rb.Sections[0].Heading; got != strings.Repeat("x", MaxHeadingChars) {
		t.Fatalf("heading not cut to %d runes: %q", MaxHeadingChars, got)
	}
}

func TestParseRulebookChunksWithoutHeadings(t *testing.T) {
	p1 := strings.Repeat("a", 800)
	p2 := strings.Repeat("b", 800)
	p3 := strings.Repeat("c", 400)
	rb := mustRulebook(t, p1+"\n\n"+p2+"\n\n\n"+p3+"\n")
	if len(rb.Sections) != 2 {
		t.Fatalf("got %d sections: %+v", len(rb.Sections), rb.Sections)
	}
	s1, s2 := rb.Sections[0], rb.Sections[1]
	if s1.ID != 1 || s1.Heading != "Part 1" || s1.Text != p1 {
		t.Fatalf("part 1 = %+v", s1)
	}
	if s2.ID != 2 || s2.Heading != "Part 2" || s2.Text != p2+"\n\n"+p3 {
		t.Fatalf("part 2 = %+v", s2)
	}
	for _, s := range rb.Sections {
		if n := utf8.RuneCountInString(s.Text); n > TargetChunkChars {
			t.Fatalf("chunk %d has %d runes, want <= %d", s.ID, n, TargetChunkChars)
		}
	}
}

func TestParseRulebookLongSectionSplit(t *testing.T) {
	// No space or newline anywhere: parts must fall on rune boundaries and
	// concatenate back to the original text (multibyte "é" guards the boundary).
	body := strings.Repeat("é", 4500)
	rb := mustRulebook(t, "# X\n"+body)
	if len(rb.Sections) != 3 {
		t.Fatalf("got %d sections, want 3", len(rb.Sections))
	}
	joined := ""
	for _, s := range rb.Sections {
		n := utf8.RuneCountInString(s.Text)
		if n == 0 || n > MaxSectionChars {
			t.Fatalf("part %d has %d runes, want 1..%d", s.ID, n, MaxSectionChars)
		}
		joined += s.Text
	}
	if joined != body {
		t.Fatal("split parts do not rebuild the text (rune boundary lost)")
	}
	for i, w := range []string{"X", "X (part 2)", "X (part 3)"} {
		if rb.Sections[i].Heading != w {
			t.Fatalf("part %d heading %q, want %q", i+1, rb.Sections[i].Heading, w)
		}
	}

	// A space in the window's second half is preferred over the hard cut, and
	// part headings stay within MaxHeadingChars.
	a := strings.Repeat("a", 1500)
	b := strings.Repeat("b", 1000)
	head := strings.Repeat("y", 118)
	rb = mustRulebook(t, "# "+head+"\n"+a+" "+b)
	if len(rb.Sections) != 2 {
		t.Fatalf("got %d sections, want 2", len(rb.Sections))
	}
	if rb.Sections[0].Text != a {
		t.Fatal("first part not cut at the space")
	}
	if rb.Sections[1].Text != b {
		t.Fatalf("second part %q", rb.Sections[1].Text)
	}
	if want := head + " ("; rb.Sections[1].Heading != want {
		t.Fatalf("part 2 heading %q, want %q", rb.Sections[1].Heading, want)
	}
}

func TestParseRulebookNormalisation(t *testing.T) {
	rb := mustRulebook(t, "a\r\nb\r\n# H\r\nc\r")
	if len(rb.Sections) != 2 || rb.Sections[0] != (RuleSection{ID: 1, Heading: "", Text: "a\nb"}) ||
		rb.Sections[1] != (RuleSection{ID: 2, Heading: "H", Text: "c"}) {
		t.Fatalf("CRLF/CR not normalised: %+v", rb.Sections)
	}
	rb = mustRulebook(t, "x\ry\rz")
	if len(rb.Sections) != 1 || rb.Sections[0].Heading != "Part 1" || rb.Sections[0].Text != "x\ny\nz" {
		t.Fatalf("CR not normalised: %+v", rb.Sections)
	}
	bom := "\ufeff# H\nbody"
	rb = mustRulebook(t, bom)
	if len(rb.Sections) != 1 || rb.Sections[0].Heading != "H" || rb.Sections[0].Text != "body" {
		t.Fatalf("BOM not stripped: %+v", rb.Sections)
	}
	if rb.Bytes != len(bom) {
		t.Fatalf("Bytes = %d, want the original %d", rb.Bytes, len(bom))
	}
}

func TestParseRulebookNameCleanup(t *testing.T) {
	cases := []struct{ in, want string }{
		{`C:\games\Rules.md`, "Rules.md"},
		{"/home/pi/docs/Rule Book.txt", "Rule Book.txt"},
		{"dir\\sub\\core rules", "core rules"},
		{"\x01\x02only control\x03", "only control"},
		{"", "rulebook"},
		{"///", "rulebook"},
		{"  padded  ", "padded"},
		{strings.Repeat("a", 81), strings.Repeat("a", 80)},
	}
	for _, c := range cases {
		rb := mustRulebook(t, "# A\nbody\n")
		if got := cleanRulebookName(c.in); got != c.want {
			t.Fatalf("cleanRulebookName(%q) = %q, want %q", c.in, got, c.want)
		}
		if rb.Name != "t.md" {
			t.Fatalf("name %q", rb.Name)
		}
	}
}

func TestParseRulebookErrors(t *testing.T) {
	cases := []struct {
		name string
		data []byte
		want error
	}{
		{"too large", make([]byte, MaxRulebookBytes+1), ErrRulebookTooLarge},
		{"invalid utf-8", []byte("# H\n\xff\xfe\n"), ErrRulebookNotText},
		{"NUL byte", []byte("# H\nab\x00cd\n"), ErrRulebookNotText},
		{"empty", nil, ErrRulebookEmpty},
		{"empty string", []byte(""), ErrRulebookEmpty},
		{"whitespace only", []byte(" \n\t\n  \n"), ErrRulebookEmpty},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if _, err := ParseRulebook("x.md", c.data); !errors.Is(err, c.want) {
				t.Fatalf("err = %v, want %v", err, c.want)
			}
		})
	}
}

func TestParseRulebookMaxSections(t *testing.T) {
	var src strings.Builder
	for i := 1; i <= MaxSections+500; i++ {
		src.WriteString("# h" + strconv.Itoa(i) + "\nbody\n")
	}
	rb := mustRulebook(t, src.String())
	if len(rb.Sections) != MaxSections {
		t.Fatalf("got %d sections, want the cap %d", len(rb.Sections), MaxSections)
	}
	if rb.Sections[0].ID != 1 || rb.Sections[MaxSections-1].ID != MaxSections {
		t.Fatal("IDs not numbered 1..n in order")
	}
	if want := "h" + strconv.Itoa(MaxSections); rb.Sections[MaxSections-1].Heading != want {
		t.Fatalf("last kept heading %q, want %q", rb.Sections[MaxSections-1].Heading, want)
	}
}

func TestSearchRanksHeadingsAndTies(t *testing.T) {
	rb := mustRulebook(t, "# bridge rules\nhow to shuffle\n# setup\nplace the bridge card\n# misc\nnothing here\n")
	hits := rb.Search("bridge", MaxSearchLimit)
	if len(hits) != 2 {
		t.Fatalf("got %d hits: %+v", len(hits), hits)
	}
	if hits[0].ID != 1 || hits[0].Score != 3 {
		t.Fatalf("heading hit = %+v, want ID 1 score 3", hits[0])
	}
	if hits[1].ID != 2 || hits[1].Score != 1 {
		t.Fatalf("body hit = %+v, want ID 2 score 1", hits[1])
	}
	// Equal scores are ordered by ID.
	rb = mustRulebook(t, "# alpha\nshared text here\n# beta\nshared text here\n")
	hits = rb.Search("shared", MaxSearchLimit)
	if len(hits) != 2 || hits[0].ID != 1 || hits[1].ID != 2 || hits[0].Score != hits[1].Score {
		t.Fatalf("tie order wrong: %+v", hits)
	}
}

func TestSearchQueryHandling(t *testing.T) {
	rb := mustRulebook(t, "# the\nthe the the\n# keep\ncards here\n")
	// Stopwords and tokens shorter than 3 runes leave nothing to search for.
	for _, q := range []string{"the", "of", "the and or", ""} {
		hits := rb.Search(q, 5)
		if hits == nil || len(hits) != 0 {
			t.Fatalf("query %q: hits = %v, want an empty non-nil slice", q, hits)
		}
	}
	// "the" is ignored, so only the section with "cards" matches.
	hits := rb.Search("the cards", 5)
	if len(hits) != 1 || hits[0].ID != 2 {
		t.Fatalf("query %q: hits = %+v", "the cards", hits)
	}
	// Repeating a query word does not change the scores.
	bridge := mustRulebook(t, "# bridge\nbridge once\n")
	one := bridge.Search("bridge", 5)
	two := bridge.Search("bridge bridge   bridge", 5)
	if len(one) != 1 || one[0].Score != 4 {
		t.Fatalf("setup broken: %+v", one)
	}
	if len(one) != len(two) {
		t.Fatalf("dedup changed hit count: %d vs %d", len(one), len(two))
	}
	for i := range one {
		if one[i].ID != two[i].ID || one[i].Score != two[i].Score {
			t.Fatalf("dedup changed scores: %+v vs %+v", one, two)
		}
	}
	// The query is cut to MaxQueryChars runes: the 203-rune query below loses
	// "token" and must match nothing.
	rb = mustRulebook(t, "# t\nthe token lives here\n")
	long := strings.Repeat("z", 197) + " token"
	if hits := rb.Search(long, 5); len(hits) != 0 {
		t.Fatalf("query not truncated to %d runes: %+v", MaxQueryChars, hits)
	}
}

func TestSearchLimitsDefaultAndClamp(t *testing.T) {
	var src strings.Builder
	for i := 1; i <= 7; i++ {
		src.WriteString("# s" + strconv.Itoa(i) + "\ntoken here\n")
	}
	rb := mustRulebook(t, src.String())
	for _, limit := range []int{0, -3} {
		if got := rb.Search("token", limit); len(got) != DefaultSearchLimit {
			t.Fatalf("limit %d: got %d hits, want the default %d", limit, len(got), DefaultSearchLimit)
		}
	}
	got := rb.Search("token", 99)
	if len(got) != MaxSearchLimit {
		t.Fatalf("limit 99: got %d hits, want the cap %d", len(got), MaxSearchLimit)
	}
	for i, h := range got {
		if h.ID != i+1 {
			t.Fatalf("tied hits not in ID order: %+v", got)
		}
	}
}

func TestSearchTextByteCap(t *testing.T) {
	// Each section text is 1988 runes / 3692 bytes (two-byte runes separated by
	// hyphens, so it stays under MaxSectionChars and tokenises into 284 matches);
	// the first hit fits, the second must be cut short with "…" on a rune
	// boundary, and then the search stops.
	text := strings.Repeat("áéíóúü-", 284)
	var src strings.Builder
	for i := 1; i <= 3; i++ {
		src.WriteString("# s" + strconv.Itoa(i) + "\n" + text + "\n")
	}
	rb := mustRulebook(t, src.String())
	hits := rb.Search("áéíóúü", MaxSearchLimit)
	if len(hits) != 2 {
		t.Fatalf("got %d hits, want the cap to stop after 2", len(hits))
	}
	if hits[0].Text != text || hits[0].ID != 1 || hits[0].Score != 284 {
		t.Fatalf("first hit altered: %+v", hits[0])
	}
	second := hits[1].Text
	if hits[1].ID != 2 || hits[1].Score != 284 {
		t.Fatalf("second hit = %+v", hits[1])
	}
	if !strings.HasSuffix(second, "…") {
		t.Fatalf("truncated hit does not end with an ellipsis: %q", second)
	}
	if !utf8.ValidString(second) {
		t.Fatal("truncated hit is not valid UTF-8")
	}
	if trimmed := strings.TrimSuffix(second, "…"); !strings.HasPrefix(text, trimmed) {
		t.Fatal("truncated text is not a prefix of the section text")
	}
	if total := len(hits[0].Text) + len(second); total > MaxSearchTextBytes {
		t.Fatalf("total %d bytes exceeds the cap %d", total, MaxSearchTextBytes)
	}
}

func TestSearchHitsAreCopies(t *testing.T) {
	rb := mustRulebook(t, "# s\nfind the tokens here\n")
	hits := rb.Search("tokens", 5)
	if len(hits) != 1 {
		t.Fatalf("got %d hits", len(hits))
	}
	origText, origHead := rb.Sections[0].Text, rb.Sections[0].Heading
	hits[0].Text = "mutated"
	hits[0].Heading = "mutated"
	if rb.Sections[0].Text != origText || rb.Sections[0].Heading != origHead {
		t.Fatal("mutating a hit changed the rulebook")
	}
	if again := rb.Search("tokens", 5); again[0].Text != origText {
		t.Fatal("a later search returned mutated text")
	}
}

func TestRuleTokens(t *testing.T) {
	got := ruleTokens("The Bridge, bridge!! the")
	want := []string{"bridge", "bridge"} // lowercased, stopwords and short words dropped, duplicates kept
	if len(got) != len(want) {
		t.Fatalf("ruleTokens = %v, want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("ruleTokens = %v, want %v", got, want)
		}
	}
	if got := ruleTokens("a bb ccc d4"); len(got) != 1 || got[0] != "ccc" {
		t.Fatalf("ruleTokens = %v, want [ccc]", got)
	}
}

func TestSummary(t *testing.T) {
	rb := mustRulebook(t, "# A\nbody\n")
	name, sections, bytes := rb.Summary()
	if name != "t.md" || sections != 1 || bytes != len("# A\nbody\n") {
		t.Fatalf("Summary = %q %d %d", name, sections, bytes)
	}
	var none *Rulebook
	if name, sections, bytes := none.Summary(); name != "" || sections != 0 || bytes != 0 {
		t.Fatalf("nil Summary = %q %d %d", name, sections, bytes)
	}
}

// --- storage helpers ---

func TestSaveLoadRulebookRoundTrip(t *testing.T) {
	dir := t.TempDir()
	src := []byte("# Bridge rules\nhow to shuffle the deck\n# Setup\nplace the bridge card\n")
	rb := mustRulebook(t, string(src))
	if err := SaveRulebook(dir, rb, src); err != nil {
		t.Fatal(err)
	}
	got, err := LoadRulebook(dir)
	if err != nil {
		t.Fatal(err)
	}
	if got == nil {
		t.Fatal("rulebook not loaded back")
	}
	if got.Name != rb.Name || got.Bytes != rb.Bytes {
		t.Fatalf("loaded name %q / %d bytes, want %q / %d", got.Name, got.Bytes, rb.Name, rb.Bytes)
	}
	if len(got.Sections) != len(rb.Sections) {
		t.Fatalf("loaded %d sections, want %d", len(got.Sections), len(rb.Sections))
	}
	for i := range rb.Sections {
		if got.Sections[i] != rb.Sections[i] {
			t.Fatalf("section %d = %+v, want %+v", i+1, got.Sections[i], rb.Sections[i])
		}
	}
	if runtime.GOOS != "windows" {
		for _, name := range []string{RulebookFileName, RulebookNameFile} {
			info, err := os.Stat(filepath.Join(dir, name))
			if err != nil {
				t.Fatal(err)
			}
			if info.Mode().Perm() != 0o600 {
				t.Fatalf("%s mode %v, want 0600", name, info.Mode().Perm())
			}
		}
	}
}

func TestLoadRulebookWithoutOne(t *testing.T) {
	if rb, err := LoadRulebook(""); rb != nil || err != nil {
		t.Fatalf("empty dir: rulebook %v, err %v", rb, err)
	}
	if rb, err := LoadRulebook(t.TempDir()); rb != nil || err != nil {
		t.Fatalf("empty folder: rulebook %v, err %v", rb, err)
	}
}

func TestDeleteRulebook(t *testing.T) {
	dir := t.TempDir()
	src := []byte("# A\nbody\n")
	rb := mustRulebook(t, string(src))
	if err := SaveRulebook(dir, rb, src); err != nil {
		t.Fatal(err)
	}
	if err := DeleteRulebook(dir); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{RulebookFileName, RulebookNameFile} {
		if _, err := os.Stat(filepath.Join(dir, name)); !os.IsNotExist(err) {
			t.Fatalf("%s still there: %v", name, err)
		}
	}
	if err := DeleteRulebook(dir); err != nil {
		t.Fatalf("deleting an already-removed rulebook: %v", err)
	}
}
