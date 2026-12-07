package connector

// PDF rulebooks (issue #67). The host may pick a PDF instead of a text file; the Connector
// extracts its text here and then hands that text to ParseRulebook, so sectioning, search,
// storage and every limit after this point are the text path's. Only the extracted text is
// saved (rulebook.txt); the PDF bytes are never written to disk by the Connector.
//
// A PDF is untrusted input from the internet and the parser is third-party code
// (github.com/ledongthuc/pdf, BSD-3-Clause, a maintained fork of rsc.io/pdf, standard
// library only). Its attack surface is bounded here:
//   - input size (MaxPDFBytes, enforced by the upload handler and again here),
//   - page count (MaxPDFPages, checked before any page is read),
//   - extracted text size (MaxRulebookBytes, checked after every page),
//   - wall-clock time (PDFExtractTimeout),
//   - panics (the parser panics on malformed input; they are recovered in the worker),
//   - concurrency (one extraction at a time, so a parser stuck in a loop cannot pile up).
// Errors are fixed sentinels: neither PDF text nor parser messages (which may quote file
// bytes) are ever logged or shown.

import (
	"bytes"
	"errors"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/ledongthuc/pdf"
)

// PDF extraction limits.
const (
	MaxPDFBytes = 16 << 20 // 16 MiB PDF upload
	MaxPDFPages = 300
)

// PDFExtractTimeout bounds one extraction (wall clock); a variable only so tests can
// shorten it.
var PDFExtractTimeout = 20 * time.Second

// Errors ExtractPDFText returns. Each maps to one fixed notice on the settings page.
var (
	ErrPDFTooLarge     = errors.New("PDF is larger than 16 MiB")
	ErrPDFTooManyPages = errors.New("PDF has too many pages")
	ErrPDFTextTooLarge = errors.New("PDF text is larger than 2 MiB")
	ErrPDFEncrypted    = errors.New("PDF is encrypted or password-protected")
	ErrPDFMalformed    = errors.New("PDF could not be read")
	ErrPDFNoText       = errors.New("PDF has no extractable text")
	ErrPDFTimeout      = errors.New("PDF took too long to read")
	ErrPDFBusy         = errors.New("another PDF is still being read")
)

// pdfSlot allows one extraction at a time. A worker that times out keeps the slot until
// it really finishes, so a parser stuck in a loop blocks later PDF uploads (ErrPDFBusy,
// fixed by restarting the Connector) instead of leaking one goroutine per upload.
var pdfSlot = make(chan struct{}, 1)

// IsPDF reports whether data starts like a PDF file (sniffed from the bytes, not the name).
func IsPDF(data []byte) bool {
	return bytes.HasPrefix(data, []byte("%PDF-"))
}

// ExtractPDFText returns the text of a PDF as UTF-8, one blank line between pages.
func ExtractPDFText(data []byte) ([]byte, error) {
	if len(data) > MaxPDFBytes {
		return nil, ErrPDFTooLarge
	}
	select {
	case pdfSlot <- struct{}{}:
	default:
		return nil, ErrPDFBusy
	}
	type result struct {
		text []byte
		err  error
	}
	done := make(chan result, 1) // buffered: a late worker never blocks
	go func() {
		defer func() { <-pdfSlot }()
		defer func() {
			if recover() != nil { // the parser panics on malformed input
				done <- result{err: ErrPDFMalformed}
			}
		}()
		text, err := pdfExtract(data)
		done <- result{text: text, err: err}
	}()
	timer := time.NewTimer(PDFExtractTimeout)
	defer timer.Stop()
	select {
	case r := <-done:
		return r.text, r.err
	case <-timer.C:
		return nil, ErrPDFTimeout
	}
}

// pdfExtract is the worker ExtractPDFText runs; a variable only so tests can make it panic.
var pdfExtract = extractPDF

// extractPDF does the parsing; it may panic (ExtractPDFText recovers).
func extractPDF(data []byte) ([]byte, error) {
	r, err := pdf.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		if errors.Is(err, pdf.ErrInvalidPassword) || strings.Contains(err.Error(), "encrypt") {
			return nil, ErrPDFEncrypted
		}
		return nil, ErrPDFMalformed
	}
	// A PDF with an empty user password opens without one; it is still refused, so
	// MeepleMesh never reads a document whose author restricted it.
	if !r.Trailer().Key("Encrypt").IsNull() {
		return nil, ErrPDFEncrypted
	}
	pages := r.NumPage()
	if pages > MaxPDFPages {
		return nil, ErrPDFTooManyPages
	}
	if pages <= 0 {
		return nil, ErrPDFMalformed
	}
	var out bytes.Buffer
	fonts := map[string]*pdf.Font{}
	for i := 1; i <= pages; i++ {
		p := r.Page(i)
		if p.V.IsNull() {
			continue
		}
		for _, name := range p.Fonts() { // share decoded fonts across pages
			if _, ok := fonts[name]; !ok {
				f := p.Font(name)
				fonts[name] = &f
			}
		}
		text, err := p.GetPlainText(fonts)
		if err != nil {
			return nil, ErrPDFMalformed
		}
		text = cleanPDFText(text)
		if text == "" {
			continue
		}
		if out.Len() > 0 {
			out.WriteString("\n\n")
		}
		out.WriteString(text)
		if out.Len() > MaxRulebookBytes {
			return nil, ErrPDFTextTooLarge
		}
	}
	if strings.TrimSpace(out.String()) == "" {
		return nil, ErrPDFNoText // e.g. a scanned PDF: images only, no OCR here
	}
	return out.Bytes(), nil
}

// cleanPDFText makes extracted text valid, printable UTF-8: invalid bytes and control
// characters (other than newline and tab) are dropped, line ends are trimmed and runs of
// blank lines collapse to one, so the paragraph chunking in ParseRulebook sees sane text.
func cleanPDFText(s string) string {
	s = strings.ToValidUTF8(s, "")
	var b strings.Builder
	for _, r := range s {
		switch {
		case r == '\r':
			b.WriteByte('\n')
		case r == '\n' || r == '\t':
			b.WriteRune(r)
		case r == utf8.RuneError || r == '\ufeff' || unicode.IsControl(r):
			// drop
		default:
			b.WriteRune(r)
		}
	}
	lines := strings.Split(b.String(), "\n")
	var kept []string
	blank := true // drop leading blank lines
	for _, line := range lines {
		line = strings.TrimRight(line, " \t")
		if strings.TrimSpace(line) == "" {
			if !blank {
				kept = append(kept, "")
			}
			blank = true
			continue
		}
		kept = append(kept, line)
		blank = false
	}
	return strings.TrimSpace(strings.Join(kept, "\n"))
}
