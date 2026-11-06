package replica

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"strconv"
)

// identity maps upstream rows to app-owned IDs. GUIDs are retained for stable
// matching; source row IDs and their checkpoint never appear in v2 records.
// Chat listing may omit GUIDs: upgrade a provisional mapping when chats.get
// supplies one, without changing the client-visible ID.
func identity(tx *sql.Tx, kind, source, guid string) (int64, error) {
	var local int64
	var old string
	err := tx.QueryRow("SELECT local,guid FROM source_map WHERE kind=? AND source=?", kind, source).Scan(&local, &old)
	if err == nil {
		if old != "" && guid != "" && old != guid {
			return 0, ErrConflict
		}
		if old == "" && guid != "" {
			if _, err = tx.Exec("UPDATE identities SET guid=? WHERE local=?", "guid:"+guid, local); err != nil {
				return 0, ErrConflict
			}
			if _, err = tx.Exec("UPDATE source_map SET guid=? WHERE kind=? AND source=?", guid, kind, source); err != nil {
				return 0, err
			}
		}
		return local, nil
	}
	if err != sql.ErrNoRows {
		return 0, err
	}
	stable := "guid:" + guid
	if guid == "" {
		stable = "source:" + source
	}
	if _, err = tx.Exec("INSERT OR IGNORE INTO identities(kind,guid) VALUES(?,?)", kind, stable); err != nil {
		return 0, err
	}
	if err = tx.QueryRow("SELECT local FROM identities WHERE kind=? AND guid=?", kind, stable).Scan(&local); err != nil {
		return 0, err
	}
	_, err = tx.Exec("INSERT INTO source_map VALUES(?,?,?,?)", kind, source, guid, local)
	return local, err
}
func translate(tx *sql.Tx, r Record) (Record, error) {
	var m map[string]any
	if json.Unmarshal(r.Data, &m) != nil {
		return r, ErrInvalid
	}
	source, ok := m["id"].(float64)
	if !ok {
		return r, ErrInvalid
	}
	guid, _ := m["guid"].(string)
	id, err := identity(tx, r.Kind, strconv.FormatInt(int64(source), 10), guid)
	if err != nil {
		return r, err
	}
	m["id"] = id
	if r.Kind == "chat" {
		r.Key = fmt.Sprint(id)
	} else if r.Kind == "message" {
		sourceChat, ok := m["chat_id"].(float64)
		if !ok {
			return r, ErrInvalid
		}
		var chat int64
		if err = tx.QueryRow("SELECT local FROM source_map WHERE kind='chat' AND source=?", strconv.FormatInt(int64(sourceChat), 10)).Scan(&chat); err != nil {
			return r, err
		}
		m["chat_id"] = chat
		r.Key = fmt.Sprintf("%d:%d", chat, id)
	} else {
		return r, ErrInvalid
	}
	m, err = richRecord(tx, r.Kind, r.Key, m)
	if err != nil {
		return r, err
	}
	r.Data, err = json.Marshal(m)
	return r, err
}
