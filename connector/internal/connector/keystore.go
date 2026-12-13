package connector

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/zalando/go-keyring"
)

// ErrNoKey means no key is stored for that provider.
var ErrNoKey = errors.New("no key stored")

// KeyStore holds provider API keys. Implementations never log or return keys in errors.
type KeyStore interface {
	Get(provider string) (string, error)
	Set(provider, key string) error
	Delete(provider string) error
	// Kind is "os" (the operating system's credential store), "file" (the user-only
	// fallback file) or "memory" (tests).
	Kind() string
}

// KeyringService is the service name under which keys are stored in the OS credential
// store (Windows Credential Manager, macOS Keychain, Linux Secret Service).
const KeyringService = "MeepleMesh Connector"

// osStore uses github.com/zalando/go-keyring.
type osStore struct{}

func (osStore) Kind() string { return "os" }

func (osStore) Get(provider string) (string, error) {
	v, err := keyring.Get(KeyringService, provider)
	if errors.Is(err, keyring.ErrNotFound) {
		return "", ErrNoKey
	}
	if err != nil {
		return "", errors.New("could not read from the system credential store")
	}
	return v, nil
}

func (osStore) Set(provider, key string) error {
	if err := keyring.Set(KeyringService, provider, key); err != nil {
		return errors.New("could not write to the system credential store")
	}
	return nil
}

func (osStore) Delete(provider string) error {
	err := keyring.Delete(KeyringService, provider)
	if err != nil && !errors.Is(err, keyring.ErrNotFound) {
		return errors.New("could not delete from the system credential store")
	}
	return nil
}

// fileStore is the fallback: a JSON file readable only by the current user (0600 in a
// 0700 directory on macOS/Linux; on Windows the user profile's default permissions apply).
type fileStore struct {
	mu   sync.Mutex
	path string
}

// FileKeyStoreName is the fallback file's name inside the data directory.
const FileKeyStoreName = "keys.json"

func newFileStore(dir string) *fileStore {
	return &fileStore{path: filepath.Join(dir, FileKeyStoreName)}
}

func (f *fileStore) Kind() string { return "file" }

func (f *fileStore) load() (map[string]string, error) {
	data, err := os.ReadFile(f.path)
	if errors.Is(err, os.ErrNotExist) {
		return map[string]string{}, nil
	}
	if err != nil {
		return nil, errors.New("could not read the key file")
	}
	m := map[string]string{}
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, errors.New("the key file is damaged")
	}
	return m, nil
}

func (f *fileStore) save(m map[string]string) error {
	if err := os.MkdirAll(filepath.Dir(f.path), 0o700); err != nil {
		return errors.New("could not create the data folder")
	}
	data, _ := json.Marshal(m)
	return writeFilePrivate(f.path, data)
}

func (f *fileStore) Get(provider string) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	m, err := f.load()
	if err != nil {
		return "", err
	}
	v, ok := m[provider]
	if !ok || v == "" {
		return "", ErrNoKey
	}
	return v, nil
}

func (f *fileStore) Set(provider, key string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	m, err := f.load()
	if err != nil {
		return err
	}
	m[provider] = key
	return f.save(m)
}

func (f *fileStore) Delete(provider string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	m, err := f.load()
	if err != nil {
		return err
	}
	delete(m, provider)
	return f.save(m)
}

// MemoryKeyStore keeps keys in memory (tests only).
type MemoryKeyStore struct {
	mu   sync.Mutex
	keys map[string]string
}

// NewMemoryKeyStore returns an empty in-memory store.
func NewMemoryKeyStore() *MemoryKeyStore { return &MemoryKeyStore{keys: map[string]string{}} }

func (m *MemoryKeyStore) Kind() string { return "memory" }

func (m *MemoryKeyStore) Get(provider string) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	v, ok := m.keys[provider]
	if !ok {
		return "", ErrNoKey
	}
	return v, nil
}

func (m *MemoryKeyStore) Set(provider, key string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.keys[provider] = key
	return nil
}

func (m *MemoryKeyStore) Delete(provider string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.keys, provider)
	return nil
}

// writeFilePrivate writes data atomically with mode 0600.
func writeFilePrivate(path string, data []byte) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return fmt.Errorf("could not write %s", filepath.Base(path))
	}
	// WriteFile keeps the mode of an existing file; force 0600.
	_ = os.Chmod(tmp, 0o600)
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("could not write %s", filepath.Base(path))
	}
	return nil
}

// OpenKeyStore picks the key store. mode is "auto" (OS store if it answers, else the
// file), "os" or "file". It returns the store and, when the file fallback is used in
// auto mode, a plain-language reason shown on the settings page.
func OpenKeyStore(dir, mode string) (KeyStore, string, error) {
	switch mode {
	case "file":
		return newFileStore(dir), "The file store was chosen with --key-store=file.", nil
	case "os":
		return osStore{}, "", nil
	case "", "auto":
	default:
		return nil, "", fmt.Errorf("unknown key store %q (use auto, os or file)", mode)
	}
	if osStoreAvailable() {
		// SA-5 (#72): keys left in the fallback file move into the OS store.
		note := ""
		if moved, err := MigrateFileKeys(dir, osStore{}); err != nil {
			return newFileStore(dir), "Keys are still kept in a file only your user account can read: " +
				"moving them into the system credential store failed (" + err.Error() + ").", nil
		} else if moved > 0 {
			note = fmt.Sprintf("Moved %d key(s) from the key file into the system credential store "+
				"and deleted the file.", moved)
		}
		return osStore{}, note, nil
	}
	return newFileStore(dir), "The system credential store is not available on this computer, " +
		"so keys are kept in a file only your user account can read.", nil
}

// osStoreAvailable reads a name that never exists: "not found" means the store answers.
// The check gives up after a few seconds (a missing Linux session bus can be slow to fail).
func osStoreAvailable() bool {
	result := make(chan bool, 1)
	go func() {
		_, err := keyring.Get(KeyringService, "meeplemesh-availability-check")
		result <- errors.Is(err, keyring.ErrNotFound)
	}()
	select {
	case ok := <-result:
		return ok
	case <-time.After(5 * time.Second):
		return false
	}
}

// MigrateFileKeys moves every key in dir's fallback key file (keys.json) into dst and
// then removes the file (SA-5, #72). It is all or nothing: every key must be written
// and read back unchanged; otherwise the keys written so far are deleted from dst
// again, the file is left as it was, and an error is returned (the caller keeps using
// the file). Returns how many keys were moved. Errors never contain a key.
func MigrateFileKeys(dir string, dst KeyStore) (int, error) {
	f := newFileStore(dir)
	f.mu.Lock()
	defer f.mu.Unlock()
	if _, err := os.Stat(f.path); errors.Is(err, os.ErrNotExist) {
		return 0, nil
	}
	m, err := f.load()
	if err != nil {
		return 0, err
	}
	var written []string
	rollback := func(err error) (int, error) {
		for _, p := range written {
			_ = dst.Delete(p)
		}
		return 0, err
	}
	for provider, key := range m {
		if key == "" {
			continue
		}
		if err := dst.Set(provider, key); err != nil {
			return rollback(err)
		}
		written = append(written, provider)
		if got, err := dst.Get(provider); err != nil || got != key {
			return rollback(errors.New("a key could not be read back from the system credential store"))
		}
	}
	return len(written), removeFileWiped(f.path)
}

// removeFileWiped overwrites a file with zeros before deleting it. This is best effort:
// on SSDs and copy-on-write file systems old blocks may survive an overwrite.
func removeFileWiped(path string) error {
	if fi, err := os.Stat(path); err == nil {
		if w, err := os.OpenFile(path, os.O_WRONLY, 0); err == nil {
			_, _ = w.Write(make([]byte, fi.Size()))
			_ = w.Sync()
			_ = w.Close()
		}
	}
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return errors.New("could not delete the key file")
	}
	return nil
}
