package connector

import (
	"bytes"
	"crypto/md5"
	"crypto/rc4"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"
)

// buildPDF writes a minimal, valid PDF 1.4 by hand: one Helvetica (WinAnsi) font and one
// page per entry of pages, each page showing its lines with Tj. extraTrailer is appended
// inside the trailer dictionary (e.g. an /Encrypt entry); extraObjs are appended as extra
// numbered objects after the pages. All text is made up for these tests.
func buildPDF(pages [][]string, extraTrailer string, extraObjs ...string) []byte {
	var objs []string
	// 1: catalog, 2: pages tree, 3: font; then (page, content) pairs; then extras.
	n := len(pages)
	kids := make([]string, n)
	for i := 0; i < n; i++ {
		kids[i] = fmt.Sprintf("%d 0 R", 4+2*i)
	}
	objs = append(objs,
		"<< /Type /Catalog /Pages 2 0 R >>",
		fmt.Sprintf("<< /Type /Pages /Kids [%s] /Count %d >>", strings.Join(kids, " "), n),
		"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
	)
	for i, lines := range pages {
		var content strings.Builder
		for j, line := range lines {
			fmt.Fprintf(&content, "BT /F1 12 Tf 72 %d Td (%s) Tj ET\n", 720-14*j, line)
		}
		objs = append(objs,
			fmt.Sprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents %d 0 R >>", 5+2*i),
			fmt.Sprintf("<< /Length %d >>\nstream\n%sendstream", content.Len(), content.String()),
		)
	}
	objs = append(objs, extraObjs...)

	var b bytes.Buffer
	b.WriteString("%PDF-1.4\n")
	offsets := make([]int, len(objs))
	for i, o := range objs {
		offsets[i] = b.Len()
		fmt.Fprintf(&b, "%d 0 obj\n%s\nendobj\n", i+1, o)
	}
	xref := b.Len()
	fmt.Fprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(objs)+1)
	for _, off := range offsets {
		fmt.Fprintf(&b, "%010d 00000 n \n", off)
	}
	fmt.Fprintf(&b, "trailer\n<< /Size %d /Root 1 0 R %s>>\nstartxref\n%d\n%%%%EOF\n", len(objs)+1, extraTrailer, xref)
	return b.Bytes()
}

// The tiny rulebook used by the happy-path tests (invented text).
var testPDFPages = [][]string{
	{"Bridge rules", "Shuffle the deck before every round."},
	{"Setup", "Place the bridge card in the middle."},
}

func TestIsPDF(t *testing.T) {
	if !IsPDF(buildPDF(testPDFPages, "")) {
		t.Fatal("a PDF was not recognised")
	}
	for _, s := range []string{"", "%PDF", "# %PDF-1.4", "PDF-1.4"} {
		if IsPDF([]byte(s)) {
			t.Fatalf("%q recognised as a PDF", s)
		}
	}
}

func TestExtractPDFText(t *testing.T) {
	text, err := ExtractPDFText(buildPDF(testPDFPages, ""))
	if err != nil {
		t.Fatalf("ExtractPDFText: %v", err)
	}
	want := "Bridge rules\nShuffle the deck before every round.\n\nSetup\nPlace the bridge card in the middle."
	if string(text) != want {
		t.Fatalf("text = %q\nwant  %q", text, want)
	}
	// The extracted text goes through the ordinary text path: sections and search.
	rb, err := ParseRulebook("Rules.pdf", text)
	if err != nil {
		t.Fatalf("ParseRulebook: %v", err)
	}
	hits := rb.Search("bridge card", 1)
	if len(hits) != 1 || !strings.Contains(hits[0].Text, "Place the bridge card") {
		t.Fatalf("search hits %+v", hits)
	}
}

func TestExtractPDFTextSkipsEmptyPages(t *testing.T) {
	text, err := ExtractPDFText(buildPDF([][]string{{}, {"Only page with text"}, {}}, ""))
	if err != nil || string(text) != "Only page with text" {
		t.Fatalf("text %q err %v", text, err)
	}
}

func TestExtractPDFTextErrors(t *testing.T) {
	good := buildPDF(testPDFPages, "")
	manyPages := make([][]string, MaxPDFPages+1)
	for i := range manyPages {
		manyPages[i] = []string{"p"}
	}
	// A long line repeated on a few pages pushes the text over MaxRulebookBytes.
	long := strings.Repeat("abcdefghij", 1000) // 10 000 bytes per line
	bigLines := make([]string, 30)
	for i := range bigLines {
		bigLines[i] = long
	}
	bigText := make([][]string, 8) // 8 * 30 * 10 000 = 2.4 MB > 2 MiB
	for i := range bigText {
		bigText[i] = bigLines
	}
	// Encrypted with a user password (RC4 40-bit, R2): the empty password does not open it.
	pw := strings.Repeat("A", 32)
	encrypted := buildPDF(testPDFPages,
		fmt.Sprintf("/Encrypt %d 0 R /ID [(0123456789abcdef) (0123456789abcdef)] ", 4+2*len(testPDFPages)),
		fmt.Sprintf("<< /Filter /Standard /V 1 /R 2 /Length 40 /P -4 /O (%s) /U (%s) >>", pw, pw))
	// Encrypted with an EMPTY user password (only an owner password): the parser opens it
	// without asking, so only the Connector's own /Encrypt check refuses it.
	openEncrypted := buildPDF(testPDFPages,
		fmt.Sprintf("/Encrypt %d 0 R /ID [(0123456789abcdef) (0123456789abcdef)] ", 4+2*len(testPDFPages)),
		emptyPasswordEncryptDict(pw, "0123456789abcdef"))
	// An encryption handler the parser does not know.
	customEnc := buildPDF(testPDFPages,
		fmt.Sprintf("/Encrypt %d 0 R /ID [(0123456789abcdef) (0123456789abcdef)] ", 4+2*len(testPDFPages)),
		"<< /Filter /SomeVendor /V 2 /R 3 /Length 128 >>")
	// A page tree that claims a page but points it at a non-dictionary.
	brokenTree := bytes.Replace(good, []byte("/Kids [4 0 R 6 0 R]"), []byte("/Kids [5 0 R 5 0 R]"), 1)
	// A content stream with a bad Tj operand count (the parser panics internally).
	badOp := bytes.Replace(good, []byte("(Bridge rules) Tj"), []byte("(Bridge) (r) Tj"), 1)

	cases := []struct {
		name string
		data []byte
		want error
	}{
		{"empty", nil, ErrPDFMalformed},
		{"header only", []byte("%PDF-1.4\n"), ErrPDFMalformed},
		{"truncated", good[:len(good)/2], ErrPDFMalformed},
		{"garbage after header", append([]byte("%PDF-1.4\n"), bytes.Repeat([]byte{0xff, 0x00, '('}, 300)...), ErrPDFMalformed},
		{"no startxref", bytes.Replace(good, []byte("startxref"), []byte("startxrex"), 1), ErrPDFMalformed},
		{"bad xref offset", bytes.Replace(good, []byte("startxref\n"), []byte("startxref\n9"), 1), ErrPDFMalformed},
		{"zero pages", buildPDF(nil, ""), ErrPDFMalformed},
		{"oversized", append(good, make([]byte, MaxPDFBytes)...), ErrPDFTooLarge},
		{"too many pages", buildPDF(manyPages, ""), ErrPDFTooManyPages},
		{"text too large", buildPDF(bigText, ""), ErrPDFTextTooLarge},
		{"no text (scanned)", buildPDF([][]string{{}, {}}, ""), ErrPDFNoText},
		{"encrypted", encrypted, ErrPDFEncrypted},
		{"unknown encryption", customEnc, ErrPDFEncrypted},
		{"encrypted, empty user password", openEncrypted, ErrPDFEncrypted},
		{"broken page tree", brokenTree, ErrPDFNoText},
		{"bad operator", badOp, ErrPDFMalformed},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			text, err := ExtractPDFText(c.data)
			if !errors.Is(err, c.want) {
				t.Fatalf("err = %v, want %v", err, c.want)
			}
			if text != nil {
				t.Fatalf("text returned with an error: %q", text)
			}
		})
	}
}

// A parser panic must come back as ErrPDFMalformed (never crash the Connector) and free
// the slot for the next extraction.
func TestExtractPDFTextRecoversPanics(t *testing.T) {
	old := pdfExtract
	defer func() { pdfExtract = old }()
	for _, v := range []any{"index out of range", errors.New("boom"), 42} {
		pdfExtract = func([]byte) ([]byte, error) { panic(v) }
		text, err := ExtractPDFText([]byte("%PDF-1.4\n"))
		if !errors.Is(err, ErrPDFMalformed) || text != nil {
			t.Fatalf("panic %v: text %q err %v", v, text, err)
		}
	}
	pdfExtract = old
	if _, err := ExtractPDFText(buildPDF(testPDFPages, "")); err != nil {
		t.Fatalf("the next extraction failed: %v", err)
	}
	// A real malformed page (resources and contents of the wrong kinds) is refused too.
	evil := bytes.Replace(buildPDF(testPDFPages, ""), []byte("/Type /Page /Parent 2 0 R"),
		[]byte("/Type /Page /Parent 2 0 R /Resources 99 0 R /Contents [(x)]"), 1)
	if _, err := ExtractPDFText(evil); err == nil {
		t.Fatal("malformed PDF accepted")
	}
}

func TestExtractPDFTextTimeoutAndBusy(t *testing.T) {
	old := PDFExtractTimeout
	PDFExtractTimeout = time.Nanosecond
	defer func() { PDFExtractTimeout = old }()

	pages := make([][]string, MaxPDFPages)
	for i := range pages {
		pages[i] = []string{strings.Repeat("slow ", 200)}
	}
	slow := buildPDF(pages, "")
	_, err := ExtractPDFText(slow)
	if !errors.Is(err, ErrPDFTimeout) {
		t.Fatalf("err = %v, want ErrPDFTimeout", err)
	}
	// The timed-out worker still holds the slot: a second extraction is refused.
	if _, err := ExtractPDFText(slow); !errors.Is(err, ErrPDFBusy) {
		t.Fatalf("err = %v, want ErrPDFBusy", err)
	}
	// Once the worker finishes, the slot is free again.
	PDFExtractTimeout = old
	deadline := time.Now().Add(10 * time.Second)
	for {
		_, err := ExtractPDFText(buildPDF(testPDFPages, ""))
		if err == nil {
			break
		}
		if !errors.Is(err, ErrPDFBusy) || time.Now().After(deadline) {
			t.Fatalf("slot never freed: %v", err)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestCleanPDFText(t *testing.T) {
	in := "\n\n  \nLine one  \r\nLine\x00 two\x07\xff\n\n\n\nNext\tpara\ufeff\n \n"
	want := "Line one\n\nLine two\n\nNext\tpara"
	if got := cleanPDFText(in); got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}

// emptyPasswordEncryptDict returns a Standard security handler dictionary (RC4 40-bit,
// revision 2, PDF 32000-1:2008 section 7.6.3) whose user password is empty, so a reader
// opens the file without a password. owner is any 32-byte /O value; id is the first /ID.
func emptyPasswordEncryptDict(owner, id string) string {
	pad := []byte{
		0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
		0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
	}
	p := uint32(0xFFFFFFFC) // /P -4
	h := md5.New()
	h.Write(pad) // the empty password, padded
	h.Write([]byte(owner))
	h.Write([]byte{byte(p), byte(p >> 8), byte(p >> 16), byte(p >> 24)})
	h.Write([]byte(id))
	key := h.Sum(nil)[:5]
	c, _ := rc4.NewCipher(key)
	u := make([]byte, len(pad))
	c.XORKeyStream(u, pad)
	return fmt.Sprintf("<< /Filter /Standard /V 1 /R 2 /Length 40 /P -4 /O (%s) /U <%s> >>", owner, hex.EncodeToString(u))
}
