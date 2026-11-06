package replica

import "encoding/json"

// Upgrade only our own stored projection, before service workers/listeners are
// exposed. Bounded transactions are replayable after interruption. Source rows
// and the upstream checkpoint are not touched. A failed upgrade fails closed.
func (s *Store) migrateRichRecords() error {
	var version string
	if e := s.db.QueryRow("SELECT COALESCE((SELECT value FROM meta WHERE key='rich_schema'),'0')").Scan(&version); e != nil {
		return e
	}
	if version == "1" {
		return nil
	}
	// Old materializations may contain the upstream-shaped metadata being removed.
	cleanup, e := s.db.Begin()
	if e != nil {
		return e
	}
	if _, e = cleanup.Exec("DELETE FROM snapshot_rows; DELETE FROM snapshots"); e != nil {
		cleanup.Rollback()
		return e
	}
	if e = cleanup.Commit(); e != nil {
		return e
	}
	for offset := 0; ; offset += PageSize {
		rows, e := s.db.Query("SELECT kind,key,data FROM records WHERE kind IN ('chat','message') ORDER BY kind,key LIMIT ? OFFSET ?", PageSize, offset)
		if e != nil {
			return e
		}
		records := []Record{}
		for rows.Next() {
			var r Record
			var data string
			if e = rows.Scan(&r.Kind, &r.Key, &data); e != nil {
				break
			}
			r.Data = json.RawMessage(data)
			records = append(records, r)
		}
		if e == nil {
			e = rows.Err()
		}
		rows.Close()
		if e != nil {
			return e
		}
		if len(records) == 0 {
			break
		}
		tx, e := s.db.Begin()
		if e != nil {
			return e
		}
		for _, r := range records {
			var m map[string]any
			if e = json.Unmarshal(r.Data, &m); e != nil {
				break
			}
			m, e = richRecord(tx, r.Kind, r.Key, m)
			if e != nil {
				break
			}
			r.Data, e = json.Marshal(m)
			if e != nil {
				break
			}
			// Avoid the ordinary partial-chat merge: this is a schema replacement.
			if _, e = tx.Exec("DELETE FROM records WHERE kind=? AND key=?", r.Kind, r.Key); e != nil {
				break
			}
			if e = put(tx, r); e != nil {
				break
			}
		}
		if e != nil {
			tx.Rollback()
			return e
		}
		if e = tx.Commit(); e != nil {
			return e
		}
	}
	_, e = s.db.Exec("INSERT OR REPLACE INTO meta VALUES('rich_schema','1')")
	return e
}
