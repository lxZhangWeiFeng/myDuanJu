package core

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestNativeWALStoreRoundTripAndReplaceAll(t *testing.T) {
	root := filepath.Join(t.TempDir(), "store")
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	if exists, err := store.exists(); err != nil || exists {
		t.Fatalf("empty store exists=%v err=%v", exists, err)
	}
	if err := store.replaceAll(map[string]json.RawMessage{
		"users.json":                json.RawMessage(`{"active":"default"}`),
		"users/default/settings.json": json.RawMessage(`{"volume":0.8}`),
	}); err != nil {
		t.Fatal(err)
	}
	if exists, err := store.exists(); err != nil || !exists {
		t.Fatalf("store exists=%v err=%v", exists, err)
	}
	value, err := store.read("users/default/settings.json")
	if err != nil {
		t.Fatal(err)
	}
	settings, ok := value.(map[string]any)
	if !ok || settings["volume"] != 0.8 {
		t.Fatalf("unexpected settings: %#v", value)
	}
	if err := store.write("users/default/settings.json", json.RawMessage(`{"volume":0.5}`), true); err != nil {
		t.Fatal(err)
	}
	files, err := store.dump()
	if err != nil || files["users/default/settings.json"] != `{"volume":0.5}` {
		t.Fatalf("unexpected dump: files=%v err=%v", files, err)
	}
	if err := store.remove("users/default"); err != nil {
		t.Fatal(err)
	}
	value, err = store.read("users/default/settings.json")
	if err != nil || value != nil {
		t.Fatalf("removed value=%#v err=%v", value, err)
	}
}

func TestNativeWALStoreReplaysUnfinishedTransaction(t *testing.T) {
	root := filepath.Join(t.TempDir(), "store")
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	transaction := nativeStoreTransaction{
		Version: nativeStoreWALVersion, ID: "interrupted-1", Operation: "write",
		Name: "users.json", Value: json.RawMessage(`{"active":"default"}`), Flush: true,
	}
	nativeStoreGlobalMu.Lock()
	err = store.appendWALLocked(transaction, true)
	nativeStoreGlobalMu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	reopened, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	value, err := reopened.read("users.json")
	if err != nil {
		t.Fatal(err)
	}
	users, ok := value.(map[string]any)
	if !ok || users["active"] != "default" {
		t.Fatalf("WAL transaction was not replayed: %#v", value)
	}
	info, err := os.Stat(filepath.Join(root, "store.wal"))
	if err != nil || info.Size() != 0 {
		t.Fatalf("WAL was not cleared after replay: info=%v err=%v", info, err)
	}
}

func TestNativeWALStoreRejectsTraversalAndAbsolutePaths(t *testing.T) {
	store, err := newNativeWALStore(filepath.Join(t.TempDir(), "store"))
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"../outside", "users/../outside", "/tmp/outside", `C:\outside`, `users\\..\\outside`} {
		if err := store.write(name, json.RawMessage(`true`), true); err == nil {
			t.Fatalf("accepted unsafe path %q", name)
		}
		if _, err := store.read(name); err == nil {
			t.Fatalf("read accepted unsafe path %q", name)
		}
	}
}

func TestNativeWALStoreQuarantinesCorruptFilesWithUniqueNames(t *testing.T) {
	root := filepath.Join(t.TempDir(), "store")
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(root, "users.json")
	for index := 0; index < 2; index++ {
		if err := os.WriteFile(file, []byte("{"), 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := store.read("users.json"); !errors.Is(err, errNativeStoreCorrupt) {
			t.Fatalf("corrupt read error=%v", err)
		}
		if err := store.quarantine("users.json"); err != nil {
			t.Fatal(err)
		}
	}
	entries, err := os.ReadDir(root)
	if err != nil {
		t.Fatal(err)
	}
	var corrupt int
	for _, entry := range entries {
		if strings.HasSuffix(entry.Name(), ".corrupt") {
			corrupt++
		}
	}
	if corrupt != 2 {
		t.Fatalf("got %d quarantined files, want 2", corrupt)
	}
}

func TestNativeWALStorePreservesCorruptWAL(t *testing.T) {
	root := filepath.Join(t.TempDir(), "store")
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	nativeStoreGlobalMu.Lock()
	err = store.appendWALLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, ID: "corrupt-1", Operation: "write",
		Name: "users.json", Value: json.RawMessage(`{"active":"default"}`), Flush: true,
	}, true)
	nativeStoreGlobalMu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	wal := filepath.Join(root, "store.wal")
	data, err := os.ReadFile(wal)
	if err != nil {
		t.Fatal(err)
	}
	data = []byte(strings.Replace(string(data), `"sha256":"`, `"sha256":"00`, 1))
	if err := os.WriteFile(wal, data, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := newNativeWALStore(root); err == nil {
		t.Fatal("corrupt WAL was accepted")
	}
	if _, err := os.Stat(wal); err != nil {
		t.Fatalf("corrupt WAL was discarded: %v", err)
	}
}
