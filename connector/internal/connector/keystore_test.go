package connector

// MOCK: SA-5 (#72) migration tests use an in-memory destination store and a temporary
// directory. The real OS credential stores (Windows Credential Manager, macOS Keychain)
// are not exercised here: UNVERIFIED on real machines. Dummy keys only.

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeKeyFile(t *testing.T, dir string, keys map[string]string) string {
	t.Helper()
	f := newFileStore(dir)
	for p, k := range keys {
		if err := f.Set(p, k); err != nil {
			t.Fatal(err)
		}
	}
	return f.path
}

func TestMigrateFileKeysMovesKeysAndDeletesFile(t *testing.T) {
	dir := t.TempDir()
	path := writeKeyFile(t, dir, map[string]string{"openai": "dummy-key-one-1234567890", "custom": "dummy-key-two-1234567890"})
	dst := NewMemoryKeyStore()
	moved, err := MigrateFileKeys(dir, dst)
	if err != nil || moved != 2 {
		t.Fatalf("moved=%d err=%v", moved, err)
	}
	if got, _ := dst.Get("openai"); got != "dummy-key-one-1234567890" {
		t.Fatal("openai key not moved")
	}
	if got, _ := dst.Get("custom"); got != "dummy-key-two-1234567890" {
		t.Fatal("custom key not moved")
	}
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("keys.json still exists")
	}
	// a second run has nothing to do
	if moved, err := MigrateFileKeys(dir, dst); err != nil || moved != 0 {
		t.Fatalf("second run moved=%d err=%v", moved, err)
	}
}

// failingStore refuses one provider, or returns a different value on read.
type failingStore struct {
	*MemoryKeyStore
	refuse  string
	corrupt string
}

func (s failingStore) Set(p, k string) error {
	if p == s.refuse {
		return errors.New("could not write to the system credential store")
	}
	if p == s.corrupt {
		k = "something-else"
	}
	return s.MemoryKeyStore.Set(p, k)
}

func TestMigrateFileKeysIsAllOrNothing(t *testing.T) {
	for _, tc := range []failingStore{
		{refuse: "custom"},  // a write is refused
		{corrupt: "custom"}, // a key reads back different
	} {
		dir := t.TempDir()
		keys := map[string]string{
			"openai": "dummy-key-one-1234567890", "custom": "dummy-key-two-1234567890", "groq": "dummy-key-three-123456789"}
		path := writeKeyFile(t, dir, keys)
		before, _ := os.ReadFile(path)
		tc.MemoryKeyStore = NewMemoryKeyStore()
		moved, err := MigrateFileKeys(dir, tc)
		if moved != 0 || err == nil {
			t.Fatalf("moved=%d err=%v", moved, err)
		}
		if strings.Contains(err.Error(), "dummy-key") {
			t.Fatal("error contains a key")
		}
		after, rerr := os.ReadFile(path)
		if rerr != nil || string(after) != string(before) {
			t.Fatal("the key file must be left as it was")
		}
		for p := range keys {
			if _, err := tc.MemoryKeyStore.Get(p); !errors.Is(err, ErrNoKey) {
				t.Fatalf("%s left behind in the destination after a failed migration", p)
			}
		}
	}
}

func TestMigrateFileKeysWithoutFileAndWithDamagedFile(t *testing.T) {
	dir := t.TempDir()
	if moved, err := MigrateFileKeys(dir, NewMemoryKeyStore()); moved != 0 || err != nil {
		t.Fatalf("no file: moved=%d err=%v", moved, err)
	}
	path := filepath.Join(dir, FileKeyStoreName)
	if err := os.WriteFile(path, []byte("{not json"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := MigrateFileKeys(dir, NewMemoryKeyStore()); err == nil {
		t.Fatal("a damaged file must be reported, not deleted")
	}
	if _, err := os.Stat(path); err != nil {
		t.Fatal("a damaged file must not be deleted")
	}
}

// SA-10 (#74): implausibly short keys and example keys are refused with a clear reason.
func TestValidateKeyRefusesShortAndPlaceholderKeys(t *testing.T) {
	for _, bad := range []string{
		"abc", "1234567890123456789", // shorter than MinKeyLength
		"your-api-key-goes-here-123456", "sk-" + "YOUR_API_KEY_0000000000", "<paste-your-key-here-please>",
		"sk-" + "xxxxxxxxxxxxxxxxxxxxxxxx", "aaaaaaaaaaaaaaaaaaaaaaaaaaaa", "sk-" + "...1234567890abcdefgh",
		"replace-with-your-own-key-1234",
	} {
		if _, err := ValidateKey(bad); err == nil {
			t.Errorf("accepted %q", bad)
		} else if strings.Contains(err.Error(), bad) {
			t.Errorf("error repeats the key: %v", err)
		}
	}
	for _, good := range []string{testKey, "mmtest-second-key-0123456789-NOT-REAL", "  " + testKey + " "} {
		if _, err := ValidateKey(good); err != nil {
			t.Errorf("refused a plausible key: %v", err)
		}
	}
}
