package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"path/filepath"
	"sort"
	"time"
	"unicode/utf8"
)

type nativeDeltaPatch struct {
	Upsert       []json.RawMessage          `json:"upsert"`
	UpsertDramas []json.RawMessage          `json:"upsertDramas"`
	UpsertStates map[string]json.RawMessage `json:"upsertStates"`
	DeleteIDs    []string                   `json:"deleteIds"`
	Clear        bool                       `json:"clear"`
	MaxEntries   int                        `json:"maxEntries"`
	rows         []nativeDeltaRow
}

type nativeDeltaRow struct {
	id      string
	updated time.Time
	data    json.RawMessage
}

func nativeHistoryTime(value string) time.Time {
	if stamp, err := time.Parse(time.RFC3339Nano, value); err == nil {
		return stamp
	}
	for _, layout := range []string{"2006-01-02T15:04:05", time.DateOnly} {
		if stamp, err := time.ParseInLocation(layout, value, time.Local); err == nil {
			return stamp
		}
	}
	return time.Date(2000, 1, 1, 0, 0, 0, 0, time.Local)
}

func parseNativeDeltaRow(raw json.RawMessage, history bool) (nativeDeltaRow, bool) {
	var fields struct {
		ID    string `json:"id"`
		Drama struct {
			ID string `json:"id"`
		} `json:"drama"`
		UpdatedAt string `json:"updatedAt"`
	}
	if json.Unmarshal(raw, &fields) != nil {
		return nativeDeltaRow{}, false
	}
	row := nativeDeltaRow{id: fields.ID, data: raw}
	if history {
		if fields.Drama.ID != "" {
			row.id = fields.Drama.ID
		}
		row.updated = nativeHistoryTime(fields.UpdatedAt)
	}
	return row, row.id != ""
}

func decodeNativeDeltaPatch(data json.RawMessage, history bool) (nativeDeltaPatch, error) {
	var patch nativeDeltaPatch
	invalid := errors.New("本地存储增量内容无效")
	if len(data) == 0 || len(data) > nativeStoreMaxFileSize || !utf8.Valid(data) || !json.Valid(data) || bytes.TrimSpace(data)[0] != '{' {
		return patch, invalid
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&patch) != nil || patch.MaxEntries < 0 {
		return patch, invalid
	}
	rows := patch.UpsertDramas
	if history {
		if patch.UpsertDramas != nil || patch.UpsertStates != nil {
			return patch, invalid
		}
		rows = patch.Upsert
		if patch.MaxEntries == 0 {
			patch.MaxEntries = 300
		}
	} else if patch.Upsert != nil || patch.MaxEntries != 0 {
		return patch, invalid
	}
	for _, id := range patch.DeleteIDs {
		if id == "" {
			return patch, invalid
		}
	}
	for id, state := range patch.UpsertStates {
		if id == "" || len(state) == 0 || state[0] != '{' {
			return patch, invalid
		}
	}
	for _, raw := range rows {
		row, ok := parseNativeDeltaRow(raw, history)
		if !ok {
			return patch, invalid
		}
		patch.rows = append(patch.rows, row)
	}
	return patch, nil
}

func mergeNativeHistory(base json.RawMessage, patches []nativeDeltaPatch) (json.RawMessage, bool, error) {
	var original []json.RawMessage
	fallback := len(base) != 0 && json.Unmarshal(base, &original) != nil
	rows := make([]nativeDeltaRow, 0, len(original))
	index := make(map[string]int, len(original))
	for _, raw := range original {
		row, ok := parseNativeDeltaRow(raw, true)
		if !ok {
			fallback = true
			continue
		}
		if i, exists := index[row.id]; exists {
			rows[i] = row
		} else {
			index[row.id] = len(rows)
			rows = append(rows, row)
		}
	}
	for _, patch := range patches {
		if patch.Clear {
			rows = nil
		}
		seen := make(map[string]bool, len(patch.rows)+len(patch.DeleteIDs))
		next := make([]nativeDeltaRow, 0, len(rows)+len(patch.rows))
		for i := len(patch.rows) - 1; i >= 0; i-- {
			row := patch.rows[i]
			if !seen[row.id] {
				seen[row.id] = true
				next = append(next, row)
			}
		}
		for _, id := range patch.DeleteIDs {
			seen[id] = true
		}
		for _, row := range rows {
			if !seen[row.id] {
				next = append(next, row)
			}
		}
		sort.SliceStable(next, func(i, j int) bool { return next[i].updated.After(next[j].updated) })
		rows = next[:min(len(next), patch.MaxEntries)]
	}
	result := make([]json.RawMessage, len(rows))
	for i, row := range rows {
		result[i] = row.data
	}
	data, err := json.Marshal(result)
	return data, fallback, err
}

func (store *nativeWALStore) mergeFavoritesLocked(file string, base json.RawMessage, patches []nativeDeltaPatch) (json.RawMessage, bool, error) {
	var favorites []json.RawMessage
	var states map[string]json.RawMessage
	var fallback bool
	var stateData json.RawMessage
	if raw := bytes.TrimSpace(base); len(raw) != 0 && raw[0] == '{' {
		var collection map[string]json.RawMessage
		if err := json.Unmarshal(raw, &collection); err != nil {
			return nil, false, err
		}
		fallback = json.Unmarshal(collection["favorites"], &favorites) != nil || favorites == nil
		stateData = collection["followStates"]
	} else {
		fallback = len(raw) != 0 && json.Unmarshal(raw, &favorites) != nil
		legacy, recovered, err := store.snapshotLocked(filepath.Join(filepath.Dir(file), "followStates.json"))
		if err != nil && !errors.Is(err, errNativeStoreCorrupt) {
			return nil, false, err
		}
		fallback = fallback || recovered || err != nil
		stateData = legacy
	}
	if len(stateData) != 0 && json.Unmarshal(stateData, &states) != nil {
		fallback = true
	}
	if states == nil {
		states = make(map[string]json.RawMessage)
	}
	index := make(map[string]int, len(favorites))
	rows := make([]json.RawMessage, 0, len(favorites))
	put := func(row nativeDeltaRow) {
		if i, ok := index[row.id]; ok {
			rows[i] = row.data
		} else {
			index[row.id] = len(rows)
			rows = append(rows, row.data)
		}
	}
	for _, raw := range favorites {
		if row, ok := parseNativeDeltaRow(raw, false); ok {
			put(row)
		} else {
			fallback = true
		}
	}
	for _, patch := range patches {
		if patch.Clear {
			clear(index)
			clear(states)
			rows = rows[:0]
		}
		for _, id := range patch.DeleteIDs {
			if i, ok := index[id]; ok {
				rows[i] = nil
				delete(index, id)
			}
			delete(states, id)
		}
		for _, row := range patch.rows {
			put(row)
		}
		for id, state := range patch.UpsertStates {
			states[id] = state
		}
	}
	kept := rows[:0]
	for _, raw := range rows {
		if raw != nil {
			kept = append(kept, raw)
		}
	}
	data, err := json.Marshal(map[string]any{"favorites": kept, "followStates": states})
	return data, fallback, err
}
