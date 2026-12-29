package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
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
	store.mu.Lock()
	err = store.appendWALLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, ID: "legacy", Operation: "replaceAll", Flush: true,
		Files: map[string]json.RawMessage{"users.json": json.RawMessage("true")},
	}, true)
	store.mu.Unlock()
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
	store.mu.Lock()
	err = store.appendWALLocked(transaction, true)
	store.mu.Unlock()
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
	store.mu.Lock()
	err = store.appendWALLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, ID: "corrupt-1", Operation: "write",
		Name: "users.json", Value: json.RawMessage(`{"active":"default"}`), Flush: true,
	}, true)
	store.mu.Unlock()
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

	store.mu.Lock()
	err = store.appendWALLocked(nativeStoreTransaction{
		Version: nativeStoreWALVersion, ID: "corrupt-dedup", Operation: "write",
		Name: "users.json", Value: json.RawMessage(`{"active":"default"}`), Flush: true,
	}, true)
	store.mu.Unlock()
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

const (
	testHistory   = "users/one/history.json"
	testFavorites = "users/one/favorites.json"
)

func deltaStore(t *testing.T, root string) *nativeWALStore {
	t.Helper()
	store, err := newNativeWALStore(root)
	if err != nil {
		t.Fatal(err)
	}
	return store
}

func requireStoreOK(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func deltaFileBytes(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	requireStoreOK(t, err)
	return data
}

func checkStoreValue(t *testing.T, store *nativeWALStore, name, expected string, fallback bool) {
	t.Helper()
	got, recovered, err := store.readWithStatus(name)
	requireStoreOK(t, err)
	data, err := json.Marshal(got)
	requireStoreOK(t, err)
	if string(data) != expected || recovered != fallback {
		t.Fatalf("%s: got %s fallback=%v, want %s fallback=%v", name, data, recovered, expected, fallback)
	}
}

func TestNativeWALStoreDeltaAppendLegacyReloadAndDump(t *testing.T) {
	root := t.TempDir()
	store := deltaStore(t, root)
	const history = `[{"drama":{"id":"a"},"updatedAt":"2026-01-02T03:04:05.000"}]`
	const favorites = `[{"id":"a"},{"id":"b"}]`
	requireStoreOK(t, store.write(testHistory, json.RawMessage(history), true))
	requireStoreOK(t, store.write(testFavorites, json.RawMessage(favorites), true))
	requireStoreOK(t, store.write("users/one/followStates.json", json.RawMessage(`{"a":{"read":1},"b":{"read":2}}`), true))
	checkStoreValue(t, store, testHistory, history, false)
	checkStoreValue(t, store, testFavorites, favorites, false)
	wal := filepath.Join(root, "users/one/history.delta.wal")
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{ "upsert": [{"drama":{"id":"b"},"updatedAt":"2026-01-02T03:04:05.000"}] }`), false))
	first := deltaFileBytes(t, wal)
	if len(store.pending) != 1 || bytes.Count(first, []byte{'\n'}) != 1 {
		t.Fatal("expected one pending history record")
	}
	requireStoreOK(t, store.patch(testFavorites, json.RawMessage(`{"upsertDramas":[{"id":"c"},{"id":"a","title":"A & B"}],"upsertStates":{"c":{"read":3}}}`), false))
	if len(store.pending) != 2 {
		t.Fatal("expected both shards pending")
	}
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"drama":{"id":"a"},"updatedAt":"2026-01-01T03:04:05.123456Z"}]}`), true))
	if len(store.pending) != 0 {
		t.Fatal("flush=true did not sync the pending shards")
	}
	second := deltaFileBytes(t, wal)
	if !bytes.HasPrefix(second, first) || bytes.Count(second, []byte{'\n'}) != 2 || len(deltaFileBytes(t, store.walPath)) != 0 {
		t.Fatal("expected append-only WAL")
	}
	for name, want := range map[string]string{testHistory: history, testFavorites: favorites} {
		if got := string(deltaFileBytes(t, filepath.Join(root, name))); got != want {
			t.Fatalf("snapshot rewritten: %s", got)
		}
	}
	const mergedHistory = `[{"drama":{"id":"b"},"updatedAt":"2026-01-02T03:04:05.000"},{"drama":{"id":"a"},"updatedAt":"2026-01-01T03:04:05.123456Z"}]`
	const mergedFavorites = `{"favorites":[{"id":"a","title":"A \u0026 B"},{"id":"b"},{"id":"c"}],"followStates":{"a":{"read":1},"b":{"read":2},"c":{"read":3}}}`
	requireStoreOK(t, store.close())
	store = deltaStore(t, root)
	checkStoreValue(t, store, testHistory, mergedHistory, false)
	checkStoreValue(t, store, testFavorites, mergedFavorites, false)
	requireStoreOK(t, store.patch("users/two/history.json", json.RawMessage(`{"upsert":[{"id":"only"}]}`), false))
	dump, err := store.dump()
	requireStoreOK(t, err)
	if dump[testHistory] != mergedHistory || dump[testFavorites] != mergedFavorites || dump["users/two/history.json"] != `[{"id":"only"}]` {
		t.Fatalf("incomplete dump: %#v", dump)
	}
	for name := range dump {
		if strings.Contains(name, ".delta.wal") {
			t.Fatal(name)
		}
	}
	requireStoreOK(t, store.flush())
	if len(store.pending) != 0 {
		t.Fatal("flush left pending records")
	}
	requireStoreOK(t, store.compact(""))
	checkStoreValue(t, store, testFavorites, mergedFavorites, false)
	checkStoreValue(t, store, testHistory, mergedHistory, false)
	if len(deltaFileBytes(t, wal)) != 0 {
		t.Fatal("compact left records")
	}
}

func TestNativeWALStoreDeltaHistorySortLimitAndDelete(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	var rows []map[string]string
	for i := range 302 {
		rows = append(rows, map[string]string{"id": fmt.Sprint(i), "updatedAt": "2026-08-01T10:00:00.000Z"})
	}
	data, err := json.Marshal(map[string]any{"upsert": rows})
	requireStoreOK(t, err)
	requireStoreOK(t, store.patch(testHistory, data, false))
	value, err := store.read(testHistory)
	requireStoreOK(t, err)
	entries := value.([]any)
	if len(entries) != 300 || entries[0].(map[string]any)["id"] != "301" || entries[299].(map[string]any)["id"] != "2" {
		t.Fatal("tie order or default limit")
	}
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"deleteIds":["301"],"upsert":[{"id":"3","updatedAt":"2026-08-01T10:00:00Z"},{"id":"4","updatedAt":"2026-08-01T11:00:00.000001+01:00"}],"maxEntries":3}`), false))
	checkStoreValue(t, store, testHistory, `[{"id":"4","updatedAt":"2026-08-01T11:00:00.000001+01:00"},{"id":"3","updatedAt":"2026-08-01T10:00:00Z"},{"id":"300","updatedAt":"2026-08-01T10:00:00.000Z"}]`, false)
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"clear":true,"upsert":[{"id":"x"},{"id":"x","episode":2}]}`), true))
	checkStoreValue(t, store, testHistory, `[{"episode":2,"id":"x"}]`, false)
}

func TestNativeWALStoreDeltaFavoritesOrderStateAndClear(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	requireStoreOK(t, store.write(testFavorites, json.RawMessage(`{"favorites":[{"id":"a"},{"id":"b"}],"followStates":{"a":{},"b":{}}}`), true))
	requireStoreOK(t, store.patch(testFavorites, json.RawMessage(`{"deleteIds":["a"],"upsertDramas":[{"id":"c"},{"id":"b","title":"B"}],"upsertStates":{"b":{"n":2}}}`), true))
	checkStoreValue(t, store, testFavorites, `{"favorites":[{"id":"b","title":"B"},{"id":"c"}],"followStates":{"b":{"n":2}}}`, false)
	requireStoreOK(t, store.patch(testFavorites, json.RawMessage(`{"clear":true,"deleteIds":["x"],"upsertDramas":[{"id":"x"}],"upsertStates":{"x":{}}}`), true))
	checkStoreValue(t, store, testFavorites, `{"favorites":[{"id":"x"}],"followStates":{"x":{}}}`, false)
}

func TestNativeWALStoreDeltaCheckpointThresholds(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	wal := filepath.Join(store.root, "users/one/history.delta.wal")
	for i := 1; i <= 128; i++ {
		if i == 80 {
			store = deltaStore(t, store.root)
		}
		requireStoreOK(t, store.patch(testHistory, json.RawMessage(fmt.Sprintf(`{"upsert":[{"id":"a","episode":%d}]}`, i)), false))
		if i == 127 && bytes.Count(deltaFileBytes(t, wal), []byte{'\n'}) != 127 {
			t.Fatal("premature checkpoint")
		}
	}
	if len(deltaFileBytes(t, wal)) != 0 || len(store.pending) != 0 {
		t.Fatal("record checkpoint did not truncate WAL")
	}
	checkStoreValue(t, deltaStore(t, store.root), testHistory, `[{"episode":128,"id":"a"}]`, false)
	large := strings.Repeat("z", 256*1024)
	requireStoreOK(t, store.patch(testFavorites, json.RawMessage(`{"upsertDramas":[{"id":"f","title":"`+large+`"}]}`), true))
	if len(deltaFileBytes(t, filepath.Join(store.root, "users/one/favorites.delta.wal"))) != 0 || !bytes.Contains(deltaFileBytes(t, filepath.Join(store.root, testFavorites)), []byte(large)) {
		t.Fatal("byte checkpoint failed")
	}
}

func TestNativeWALStoreInterruptedCheckpointDoesNotReplayTrim(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	requireStoreOK(t, store.write(testHistory, json.RawMessage(`[{"id":"a"},{"id":"old"}]`), true))
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"deleteIds":["old"],"maxEntries":1}`), true))
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"b"}],"maxEntries":2}`), true))
	name := filepath.FromSlash(testHistory)
	data, _, err := store.mergedLocked(filepath.Join(store.root, name))
	requireStoreOK(t, err)
	requireStoreOK(t, store.appendWALLocked(nativeStoreTransaction{Version: 1, ID: "checkpoint", Operation: "checkpoint", Name: name, Value: data, Flush: true}, true))
	requireStoreOK(t, store.writeAtomicLocked(name, data, true))
	store = deltaStore(t, store.root)
	checkStoreValue(t, store, name, `[{"id":"b"},{"id":"a"}]`, false)
	if len(deltaFileBytes(t, filepath.Join(store.root, "users/one/history.delta.wal"))) != 0 {
		t.Fatal("stale checkpoint WAL")
	}
}

func TestNativeWALStoreDeltaRepairsCorruptSuffixAtomically(t *testing.T) {
	for _, mode := range []string{"partial", "checksum", "append-after-restart"} {
		t.Run(mode, func(t *testing.T) {
			store := deltaStore(t, t.TempDir())
			wal := filepath.Join(store.root, "users/one/history.delta.wal")
			requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"a"}]}`), true))
			prefix := deltaFileBytes(t, wal)
			bad := []byte(`{"payload":`)
			if mode == "checksum" {
				bad = append(bytes.Replace(prefix, []byte(`"id":"a"`), []byte(`"id":"b"`), 1), prefix...)
			}
			requireStoreOK(t, os.WriteFile(wal, append(prefix, bad...), 0600))
			before, err := os.Stat(wal)
			requireStoreOK(t, err)
			store = deltaStore(t, store.root)
			if mode == "append-after-restart" {
				requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"c"}]}`), true))
				checkStoreValue(t, store, testHistory, `[{"id":"c"},{"id":"a"}]`, true)
			} else {
				checkStoreValue(t, store, testHistory, `[{"id":"a"}]`, true)
				if !bytes.Equal(deltaFileBytes(t, wal), prefix) {
					t.Fatal("valid prefix lost")
				}
			}
			after, err := os.Stat(wal)
			requireStoreOK(t, err)
			isolated, err := filepath.Glob(wal + ".*.corrupt")
			requireStoreOK(t, err)
			if os.SameFile(before, after) || len(isolated) != 1 || !bytes.Equal(deltaFileBytes(t, isolated[0]), bad) {
				t.Fatal("suffix not isolated atomically")
			}
			dump, err := store.dump()
			requireStoreOK(t, err)
			if len(dump) != 1 || dump[testHistory] == "" {
				t.Fatal(dump)
			}
			requireStoreOK(t, store.write(testHistory, json.RawMessage("[]"), true))
			checkStoreValue(t, store, testHistory, "[]", false)
		})
	}
}

func TestNativeWALStoreDeltaFullOperationsAndProtection(t *testing.T) {
	for _, operation := range []string{"write", "remove", "directory", "quarantine", "replaceAll"} {
		t.Run(operation, func(t *testing.T) {
			store := deltaStore(t, t.TempDir())
			wal := filepath.Join(store.root, "users/one/history.delta.wal")
			requireStoreOK(t, store.write(testHistory, json.RawMessage(`[{"id":"old"}]`), true))
			requireStoreOK(t, store.write(testHistory, json.RawMessage("[]"), true))
			requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"stale"}]}`), false))
			want := "null"
			switch operation {
			case "write":
				want = "[]"
				requireStoreOK(t, store.write(testHistory, json.RawMessage(want), true))
			case "remove":
				requireStoreOK(t, store.remove(testHistory))
			case "directory":
				requireStoreOK(t, store.remove("users/one"))
			case "quarantine":
				requireStoreOK(t, store.quarantine(testHistory))
			case "replaceAll":
				want = `[{"id":"restored"}]`
				requireStoreOK(t, store.replaceAll(map[string]json.RawMessage{testHistory: json.RawMessage(want)}))
			}
			requireStoreOK(t, store.flush())
			if _, err := os.Stat(wal); !os.IsNotExist(err) {
				t.Fatal("old delta survived")
			}
			checkStoreValue(t, deltaStore(t, store.root), testHistory, want, operation == "quarantine")
		})
	}
	store := deltaStore(t, t.TempDir())
	for _, name := range []string{"users/one/history.delta.wal", `users\one\favorites.delta.wal`, "X.DELTA.WAL", "user.delta.wal/child"} {
		if _, err := store.read(name); err == nil || store.write(name, json.RawMessage("{}"), true) == nil || store.remove(name) == nil {
			t.Fatal(name)
		}
	}
	for _, bad := range []string{`{"upsert":[{}]}`, `{"upsertDramas":[]}`, `{"maxEntries":-1}`, `null`, `{"unknown":true}`} {
		if store.patch(testHistory, json.RawMessage(bad), true) == nil {
			t.Fatal(bad)
		}
	}
	if store.patch("history.json", json.RawMessage(`{"clear":true}`), true) == nil {
		t.Fatal("patched a non-user shard")
	}
}

func TestNativeWALStoreDeltaConcurrentIsolationCloseAndReset(t *testing.T) {
	stores := []*nativeWALStore{deltaStore(t, t.TempDir()), deltaStore(t, t.TempDir())}
	var wg sync.WaitGroup
	for i, store := range stores {
		for n := range 16 {
			wg.Go(func() {
				data := json.RawMessage(fmt.Sprintf(`{"upsert":[{"id":"%d-%d"}]}`, i, n))
				if err := store.patch(testHistory, data, false); err != nil {
					t.Error(err)
				}
				if _, err := store.read(testHistory); err != nil {
					t.Error(err)
				}
			})
		}
	}
	wg.Wait()
	for i, store := range stores {
		v, err := store.read(testHistory)
		requireStoreOK(t, err)
		rows := v.([]any)
		if len(rows) != 16 {
			t.Fatal(rows)
		}
		for _, row := range rows {
			if !strings.HasPrefix(row.(map[string]any)["id"].(string), fmt.Sprint(i, "-")) {
				t.Fatal(row)
			}
		}
		requireStoreOK(t, store.close())
		requireStoreOK(t, store.close())
		requireStoreOK(t, os.RemoveAll(store.root))
		if _, err := store.read(testHistory); err == nil || store.patch(testHistory, json.RawMessage(`{"clear":true}`), true) == nil || store.write(testHistory, json.RawMessage("[]"), true) == nil || store.flush() == nil {
			t.Fatal("closed store still accessible")
		}
		if _, err := os.Stat(store.root); !os.IsNotExist(err) {
			t.Fatal("closed store recreated root")
		}
	}
	base := t.TempDir()
	engine := testDataEngine(t, filepath.Join(base, "data"), filepath.Join(base, "cache"), filepath.Join(base, "downloads"))
	engine.store = deltaStore(t, filepath.Join(engine.directory, "store"))
	requireStoreOK(t, engine.store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"old"}]}`), false))
	leftover, err := engine.deleteAllData()
	requireStoreOK(t, err)
	if v, err := engine.store.read(testHistory); err != nil || v != nil || len(leftover) != 0 {
		t.Fatalf("purge: %v %v %v", v, err, leftover)
	}
	requireStoreOK(t, engine.store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"new"}]}`), true))
}

func TestNativeWALStoreDeltaOnlyFallbackAfterRestart(t *testing.T) {
	for _, isolate := range []bool{false, true} {
		store := deltaStore(t, t.TempDir())
		requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"a"}]}`), true))
		want := `[{"id":"a"}]`
		if isolate {
			requireStoreOK(t, store.quarantine(testHistory))
			want = "null"
		} else {
			wal := filepath.Join(store.root, "users/one/history.delta.wal")
			requireStoreOK(t, os.WriteFile(wal, append(deltaFileBytes(t, wal), '{'), 0600))
			_, err := store.dump()
			requireStoreOK(t, err)
		}
		store = deltaStore(t, store.root)
		checkStoreValue(t, store, testHistory, want, true)
		requireStoreOK(t, store.write(testHistory, json.RawMessage("[]"), true))
		checkStoreValue(t, deltaStore(t, store.root), testHistory, "[]", false)
	}
}

func TestNativeWALStoreDeltaDispatch(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = &nativeEngine{store: store}
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	})
	request := func(body string) json.RawMessage {
		t.Helper()
		response := NativeRequest(body)
		var result struct {
			OK   bool            `json:"ok"`
			Data json.RawMessage `json:"data"`
		}
		if json.Unmarshal([]byte(response), &result) != nil || !result.OK {
			t.Fatalf("%s: %s", body, response)
		}
		return result.Data
	}
	request(`{"action":"store","command":"patch","file":"users/one/history.json","patch":{"upsert":[{"drama":{"id":"a"},"updatedAt":"2026-01-01T12:00:00.000"}],"maxEntries":300},"flush":false}`)
	if len(store.pending) != 1 {
		t.Fatal("flush flag not forwarded")
	}
	request(`{"action":"store","command":"flush"}`)
	if len(store.pending) != 0 {
		t.Fatal("flush command did not drain WAL")
	}
	want := `{"fallback":false,"value":[{"drama":{"id":"a"},"updatedAt":"2026-01-01T12:00:00.000"}]}`
	if got := request(`{"action":"store","command":"read","file":"users/one/history.json"}`); string(got) != want {
		t.Fatalf("read: %s", got)
	}
	request(`{"action":"store","command":"compact","file":"users/one/history.json"}`)
	if len(deltaFileBytes(t, filepath.Join(store.root, "users/one/history.delta.wal"))) != 0 {
		t.Fatal("compact command did not truncate WAL")
	}
	request(`{"action":"store","command":"patchLibrary","directory":"users/one","files":{"history.json":{"clear":true},"syncMeta.json":{"historyClearedAt":77}}}`)
	reopened := deltaStore(t, store.root)
	checkStoreValue(t, reopened, testHistory, "[]", false)
	checkStoreValue(t, reopened, testMeta, `{"historyClearedAt":77}`, false)
}

func TestNativeWALStoreCloseDuringAppends(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	var wg sync.WaitGroup
	started := make(chan struct{})
	wg.Go(func() {
		for n := range 64 {
			err := store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"a"}]}`), false)
			if n == 0 {
				close(started)
			}
			if err != nil {
				if n == 0 || !strings.Contains(err.Error(), "已关闭") {
					t.Error(err)
				}
				return
			}
		}
	})
	<-started
	requireStoreOK(t, store.close())
	requireStoreOK(t, os.RemoveAll(store.root))
	wg.Wait()
	if _, err := os.Stat(store.root); !os.IsNotExist(err) {
		t.Fatal("late append recreated a closed store")
	}
}

func TestNativeWALStoreRedoPartialTailAtomicRepair(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	requireStoreOK(t, store.appendWALLocked(nativeStoreTransaction{Version: 1, ID: "ok", Operation: "write", Name: "settings.json", Value: json.RawMessage("true"), Flush: true}, true))
	requireStoreOK(t, os.WriteFile(store.walPath, append(deltaFileBytes(t, store.walPath), '{'), 0600))
	before, err := os.Stat(store.walPath)
	requireStoreOK(t, err)
	store = deltaStore(t, store.root)
	after, err := os.Stat(store.walPath)
	requireStoreOK(t, err)
	if os.SameFile(before, after) || after.Size() != 0 {
		t.Fatal("redo repair did not replace file")
	}
	checkStoreValue(t, store, "settings.json", "true", false)
}
