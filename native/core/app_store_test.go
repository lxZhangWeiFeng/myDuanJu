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
		"users.json":                  json.RawMessage(`{"active":"default"}`),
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

func TestNativeWALStoreQuarantinedIndexSurvivesReloadAndRestart(t *testing.T) {
	root := filepath.Join(t.TempDir(), "store")
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	files := map[string]json.RawMessage{
		"users.json":                   json.RawMessage(`{"active":"default"}`),
		"settings.json":                json.RawMessage("{}"),
		"users/default/history.json":   json.RawMessage(`[{"id":1}]`),
		"users/default/favorites.json": json.RawMessage(`[{"id":2}]`),
	}
	if err := store.replaceAll(files); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"users.json", "users.json.bak"} {
		if err := os.WriteFile(filepath.Join(root, name), []byte("{"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := store.read("users.json"); !errors.Is(err, errNativeStoreCorrupt) {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		if i == 1 {
			store, err = newNativeWALStore(root)
			if err != nil {
				t.Fatal(err)
			}
		}
		if exists, err := store.exists(); !exists || err != nil {
			t.Fatalf("existing store lost: %v", err)
		}
		if v, err := store.read("users.json"); v != nil || err != nil {
			t.Fatalf("unexpected index %v %v", v, err)
		}
		for name, value := range files {
			if name == "users.json" {
				continue
			}
			if got, err := os.ReadFile(filepath.Join(root, name)); err != nil || string(got) != string(value) {
				t.Fatalf("lost %s: %v", name, err)
			}
		}
	}
}

func TestNativeWALStoreReplacementCopiesQuarantineAndClearsStaleStage(t *testing.T) {
	root := filepath.Join(t.TempDir(), "store")
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(root, "users.json.1.corrupt")
	const content = "{broken\x00\xff"
	if err := os.WriteFile(file, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	before, err := os.Stat(file)
	if err != nil {
		t.Fatal(err)
	}
	stage := root + ".wal-stage"
	if err := os.Mkdir(stage, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(stage, "stale"), []byte("old"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := store.replaceAll(map[string]json.RawMessage{"users.json": json.RawMessage(`"restored"`)}); err != nil {
		t.Fatal(err)
	}
	if value, err := store.read("users.json"); err != nil || value != "restored" {
		t.Fatalf("restored index: %v %v", value, err)
	}
	for _, path := range []string{stage, filepath.Join(root, "stale")} {
		if _, err := os.Lstat(path); !os.IsNotExist(err) {
			t.Fatalf("unexpected leftover %s: %v", path, err)
		}
	}
	after, err := os.Lstat(file)
	if err != nil {
		t.Fatal(err)
	}
	if !after.Mode().IsRegular() || os.SameFile(before, after) {
		t.Fatal("quarantine is not an independent regular file")
	}
	if data, err := os.ReadFile(file); err != nil || string(data) != content {
		t.Fatalf("quarantine content: %q %v", data, err)
	}
}

func TestNativeWALStoreFailedReplacementNeverReplays(t *testing.T) {
	root := filepath.Join(t.TempDir(), "store")
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.write("users.json", json.RawMessage(`"original"`), true); err != nil {
		t.Fatal(err)
	}
	if err := store.write("users/default/history.json", json.RawMessage("[42]"), true); err != nil {
		t.Fatal(err)
	}
	err = store.replaceAll(map[string]json.RawMessage{
		"users.json": json.RawMessage(`"replacement"`),
		"z":          json.RawMessage("true"), "z/child.json": json.RawMessage("false"),
	})
	if err == nil {
		t.Fatal("conflicting paths accepted")
	}
	if info, err := os.Stat(store.walPath); err != nil || info.Size() != 0 {
		t.Fatalf("pending WAL: %v %v", info, err)
	}
	if _, err := os.Stat(root + ".wal-stage"); !os.IsNotExist(err) {
		t.Fatal("staging not cleaned")
	}
	if err := store.write("settings.json", json.RawMessage("{}"), true); err != nil {
		t.Fatal(err)
	}
	if v, err := store.read("users.json"); v != "original" || err != nil {
		t.Fatalf("unexpected index %v %v", v, err)
	}
	if err := os.Rename(root, root+".wal-previous"); err != nil {
		t.Fatal(err)
	}
	reopened, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	if files, err := reopened.dump(); err != nil || files["users/default/history.json"] != "[42]" || files["users.json"] != `"original"` {
		t.Fatalf("lost data %v %v", files, err)
	}
	if err := reopened.replaceAll(map[string]json.RawMessage{"users.json": json.RawMessage(`"new"`)}); err != nil {
		t.Fatal(err)
	}
	if v, err := reopened.read("users.json"); v != "new" || err != nil {
		t.Fatalf("unexpected replacement %v %v", v, err)
	}
}

func TestNativeWALStoreReadReportsFallbackUntilRestored(t *testing.T) {
	store, err := newNativeWALStore(filepath.Join(t.TempDir(), "store"))
	if err != nil {
		t.Fatal(err)
	}
	name := "users/default/history.json"
	if err := store.write(name, json.RawMessage("[1]"), true); err != nil {
		t.Fatal(err)
	}
	if err := store.write(name, json.RawMessage("[2]"), true); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(store.root, name), []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	if value, fallback, err := store.readWithStatus(name); err != nil || !fallback || value == nil {
		t.Fatalf("backup read: %v %v %v", value, fallback, err)
	}
	if err := store.quarantine(name); err != nil {
		t.Fatal(err)
	}
	if value, fallback, err := store.readWithStatus(name); err != nil || !fallback || value != nil {
		t.Fatalf("isolated read: %v %v %v", value, fallback, err)
	}
	if err := store.write(name, json.RawMessage("[]"), true); err != nil {
		t.Fatal(err)
	}
	if _, fallback, err := store.readWithStatus(name); err != nil || fallback {
		t.Fatalf("restored read: %v %v", fallback, err)
	}
}

func TestNativeWALStoreReplaysLegacyReplacement(t *testing.T) {
	store, err := newNativeWALStore(filepath.Join(t.TempDir(), "store"))
	if err != nil {
		t.Fatal(err)
	}
	nativeStoreGlobalMu.Lock()
	err = store.appendWALLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, ID: "legacy", Operation: "replaceAll", Flush: true,
		Files: map[string]json.RawMessage{"users.json": json.RawMessage("true")},
	}, true)
	nativeStoreGlobalMu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	reopened, err := newNativeWALStore(store.root)
	if err != nil {
		t.Fatal(err)
	}
	if value, err := reopened.read("users.json"); err != nil || value != true {
		t.Fatalf("legacy replacement: %v %v", value, err)
	}
	if info, err := os.Stat(reopened.walPath); err != nil || info.Size() != 0 {
		t.Fatalf("pending replacement: %v %v", info, err)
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

func TestNativeWALStoreDeduplicatesCorruptWALReplicasAndRejectsOversizedWrite(t *testing.T) {
	root := filepath.Join(t.TempDir(), "store")
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	oversized := make([]byte, nativeStoreMaxFileSize+2)
	oversized[0] = '"'
	for index := 1; index < len(oversized)-1; index++ {
		oversized[index] = 'a'
	}
	oversized[len(oversized)-1] = '"'
	if err := store.write("oversized.json", json.RawMessage(oversized), true); err == nil {
		t.Fatal("oversized write was accepted")
	}

	nativeStoreGlobalMu.Lock()
	err = store.appendWALLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, ID: "corrupt-dedup", Operation: "write",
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
	data = []byte(strings.Replace(string(data), `"sha256":"`, `"sha256":"ff`, 1))
	if err := os.WriteFile(wal, data, 0600); err != nil {
		t.Fatal(err)
	}

	for range 3 {
		if _, err := store.read("users.json"); err == nil {
			t.Fatal("read succeeded with corrupt WAL")
		}
	}
	for range 3 {
		if _, err := newNativeWALStore(root); err == nil {
			t.Fatal("reopen succeeded with corrupt WAL")
		}
	}
	entries, err := os.ReadDir(root)
	if err != nil {
		t.Fatal(err)
	}
	var walCorrupt int
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), "store.wal.") && strings.HasSuffix(entry.Name(), ".corrupt") {
			walCorrupt++
		}
	}
	if walCorrupt != 1 {
		t.Fatalf("got %d corrupt WAL replicas, want 1", walCorrupt)
	}
}
