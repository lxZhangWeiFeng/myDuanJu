package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const testMeta = "users/one/syncMeta.json"

func failLibraryReplaceAfterRename(store *nativeWALStore, name string) *bool {
	failed := false
	store.replaceLibraryFile = func(path string, data []byte, flush, backup bool) error {
		if err := replaceNativeStoreFile(path, data, flush, backup); err != nil {
			return err
		}
		if path == filepath.Join(store.root, name) {
			failed = true
			return errors.New("injected directory sync failure")
		}
		return nil
	}
	return &failed
}

func TestNativeWALStoreAutoCheckpointFailureKeepsCommittedDelta(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	requireStoreOK(t, store.write(testHistory, json.RawMessage(`[{"id":"old"}]`), true))
	failed := failLibraryReplaceAfterRename(store, testHistory)
	patch := json.RawMessage(`{"upsert":[{"id":"new"}],"deleteIds":["` + strings.Repeat("x", nativeDeltaMaxBytes) + `"]}`)
	requireStoreOK(t, store.patch(testHistory, patch, true))
	wal := store.deltaPath(filepath.Join(store.root, testHistory))
	if !*failed || len(deltaFileBytes(t, wal)) == 0 || len(deltaFileBytes(t, store.walPath)) != 0 {
		t.Fatal("failed checkpoint lost the delta or left a blocking transaction")
	}
	if store.compact(testHistory) == nil {
		t.Fatal("explicit compaction should report the failure")
	}
	store = deltaStore(t, store.root)
	checkStoreValue(t, store, testHistory, `[{"id":"new"},{"id":"old"}]`, false)
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"deleteIds":["old"]}`), true))
	if len(deltaFileBytes(t, wal)) != 0 {
		t.Fatal("subsequent patch did not retry compaction")
	}
	checkStoreValue(t, deltaStore(t, store.root), testHistory, `[{"id":"new"}]`, false)
}

func TestNativeWALStoreRejectsOversizedMergeBeforeCommit(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	file, err := store.target(testHistory, true)
	requireStoreOK(t, err)
	base := []byte(`[{"id":"old","title":"` + strings.Repeat("&", nativeStoreMaxFileSize/6-10) + `"}]`)
	requireStoreOK(t, os.WriteFile(file, base, 0600))
	patch := json.RawMessage(`{"upsert":[{"id":"new","title":"abcdefghijklmnopqrstuvwxyz"}]}`)
	if err := store.patch(testHistory, patch, true); err == nil || !strings.Contains(err.Error(), "超过大小限制") {
		t.Fatalf("oversized merge: %v", err)
	}
	if _, err := os.Stat(store.deltaPath(file)); !os.IsNotExist(err) {
		t.Fatalf("refused patch touched the log: %v", err)
	}
	store = deltaStore(t, store.root)
	if !bytes.Equal(deltaFileBytes(t, file), base) {
		t.Fatal("rejected patch changed the snapshot")
	}
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"clear":true}`), true))
	checkStoreValue(t, deltaStore(t, store.root), testHistory, `[]`, false)
}

func TestNativeWALStoreCheckpointRollbackAtEveryReplacement(t *testing.T) {
	for _, name := range []string{"users/one/history.delta.wal", testHistory, "store.wal"} {
		t.Run(name, func(t *testing.T) {
			store := deltaStore(t, t.TempDir())
			requireStoreOK(t, store.write(testHistory, json.RawMessage(`[{"id":"old"}]`), true))
			failed := failLibraryReplaceAfterRename(store, name)
			patch := json.RawMessage(`{"upsert":[{"id":"new"}],"deleteIds":["` + strings.Repeat("x", nativeDeltaMaxBytes) + `"]}`)
			requireStoreOK(t, store.patch(testHistory, patch, true))
			if !*failed {
				t.Fatal("checkpoint replacement not reached")
			}
			for _, current := range []*nativeWALStore{store, deltaStore(t, store.root)} {
				checkStoreValue(t, current, testHistory, `[{"id":"new"},{"id":"old"}]`, false)
			}
			store = deltaStore(t, store.root)
			requireStoreOK(t, store.compact(testHistory))
			checkStoreValue(t, deltaStore(t, store.root), testHistory, `[{"id":"new"},{"id":"old"}]`, false)
		})
	}
}

func TestNativeWALStoreLibraryCommitFailureRestoresAbsentMetadata(t *testing.T) {
	for _, name := range []string{testMeta, "store.wal"} {
		t.Run(name, func(t *testing.T) {
			store := deltaStore(t, t.TempDir())
			requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"old"}]}`), true))
			failed := failLibraryReplaceAfterRename(store, name)
			if err := store.patchLibrary("users/one", map[string]json.RawMessage{
				"history.json":  json.RawMessage(`{"clear":true}`),
				"syncMeta.json": json.RawMessage(`{"historyClearedAt":10}`),
			}); err == nil || !*failed {
				t.Fatalf("expected failure at %s: %v", name, err)
			}
			for _, current := range []*nativeWALStore{store, deltaStore(t, store.root)} {
				checkStoreValue(t, current, testHistory, `[{"id":"old"}]`, false)
				checkStoreValue(t, current, testMeta, "null", false)
			}
		})
	}
}

func TestNativeWALStoreLibraryRollbackAndReopen(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	const previous = `{"historyDeletedAt":{"other":1}}`
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"a"}]}`), true))
	requireStoreOK(t, store.write(testFavorites, json.RawMessage(`[{"id":"a"}]`), true))
	requireStoreOK(t, store.write(testMeta, json.RawMessage(previous), true))
	before, err := store.dump()
	requireStoreOK(t, err)
	const meta = `{"favoriteDeletedAt":{"a":2},"historyClearedAt":3}`
	files := map[string]json.RawMessage{
		"history.json":   json.RawMessage(`{"clear":true}`),
		"favorites.json": json.RawMessage(`{"deleteIds":["a"]}`),
		"syncMeta.json":  json.RawMessage(meta),
	}
	failed := failLibraryReplaceAfterRename(store, testMeta)
	if err := store.patchLibrary("users/one", files); err == nil || !*failed {
		t.Fatalf("expected failure after both appends and metadata replacement: %v", err)
	}
	for _, current := range []*nativeWALStore{store, deltaStore(t, store.root)} {
		for name, want := range before {
			checkStoreValue(t, current, name, want, false)
		}
		if _, err := os.Stat(current.deltaPath(filepath.Join(current.root, testFavorites))); !os.IsNotExist(err) {
			t.Fatal("new favorites log survived rollback")
		}
	}
	store = deltaStore(t, store.root)
	requireStoreOK(t, store.patchLibrary("users/one", files))
	store = deltaStore(t, store.root)
	checkStoreValue(t, store, testHistory, `[]`, false)
	checkStoreValue(t, store, testFavorites, `{"favorites":[],"followStates":{}}`, false)
	checkStoreValue(t, store, testMeta, meta, false)
}

func TestNativeWALStoreInterruptedLibraryUndoIsIdempotent(t *testing.T) {
	store := deltaStore(t, t.TempDir())
	const previous = `{"historyClearedAt":7}`
	requireStoreOK(t, store.write(testMeta, json.RawMessage(previous), true))
	requireStoreOK(t, store.patch(testHistory, json.RawMessage(`{"upsert":[{"id":"a"}]}`), true))
	delta, err := store.prepareDeltaLocked(testHistory, json.RawMessage(`{"clear":true}`))
	requireStoreOK(t, err)
	tx := nativeStoreTransaction{Version: nativeStoreWALVersion, ID: "interrupted", Operation: "libraryUndo", Name: "users/one",
		Undo: &nativeLibraryUndo{Offsets: map[string]int64{"history.json": delta.stats.size}, Snapshot: "syncMeta.json", HadSnapshot: true}}
	requireStoreOK(t, store.appendWALLocked(tx, true))
	requireStoreOK(t, store.appendDeltaLocked(delta, true))
	meta := filepath.Join(store.root, testMeta)
	requireStoreOK(t, os.Rename(meta, meta+".interrupted.tmp"))
	requireStoreOK(t, os.WriteFile(meta, []byte(`{"historyClearedAt":8}`), 0600))
	for attempt := range 2 {
		store = deltaStore(t, store.root)
		checkStoreValue(t, store, testHistory, `[{"id":"a"}]`, false)
		checkStoreValue(t, store, testMeta, previous, false)
		if len(deltaFileBytes(t, store.walPath)) != 0 {
			t.Fatal("undo not cleared")
		}
		if attempt == 0 {
			requireStoreOK(t, store.appendWALLocked(tx, true))
		}
	}
}
