package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/subtle"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

const retention = 90 * 24 * time.Hour
const pageSize = 25

var errConflict = errors.New("id conflict")
var errCapacity = errors.New("storage limit")

type report struct {
	ID          string     `json:"id"`
	Message     string     `json:"message"`
	Diagnostics string     `json:"diagnostics,omitempty"`
	Screenshot  screenshot `json:"screenshot,omitempty"`
}

type entry struct {
	report
	Created  int64  `json:"created"`
	Status   string `json:"status"`
	Attached bool   `json:"attached"`
}

type store struct {
	db  *sql.DB
	box cipher.AEAD
}

func openStore(path string, key []byte) (*store, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	box, err := cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return nil, err
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	_, err = db.Exec(`PRAGMA secure_delete=ON;
 CREATE TABLE IF NOT EXISTS reports (
 id TEXT PRIMARY KEY, created INTEGER NOT NULL, status TEXT NOT NULL DEFAULT 'new',
 body BLOB NOT NULL);
 CREATE INDEX IF NOT EXISTS recent ON reports(created DESC,id);
 CREATE INDEX IF NOT EXISTS state ON reports(status,created DESC,id);`)
	if err != nil {
		db.Close()
		return nil, err
	}
	return &store{db, box}, nil
}

func (s *store) purge(now time.Time) error {
	_, err := s.db.Exec("DELETE FROM reports WHERE created<=?", now.Add(-retention).Unix())
	return err
}

// A lost HTTP response may be retried. Only the same ID and identical content
// may receive a second acknowledgment; the original report is never overwritten.
func (s *store) save(r report, now time.Time) (bool, error) {
	b, err := json.Marshal(r)
	if err != nil {
		return false, err
	}
	tx, err := s.db.Begin()
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	var previous []byte
	err = tx.QueryRow("SELECT body FROM reports WHERE id=?", r.ID).Scan(&previous)
	if err == nil {
		old, e := s.box.Open(nil, nil, previous, []byte(r.ID))
		if e != nil {
			return false, e
		}
		if subtle.ConstantTimeCompare(old, b) != 1 {
			return false, errConflict
		}
		return false, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}
	var count, used int64
	if err = tx.QueryRow("SELECT count(*),coalesce(sum(length(body)),0) FROM reports").Scan(&count, &used); err != nil {
		return false, err
	}
	body := s.box.Seal(nil, nil, b, []byte(r.ID))
	if count >= 10000 || used+int64(len(body)) > 256<<20 {
		return false, errCapacity
	}
	if _, err = tx.Exec("INSERT INTO reports(id,created,body) VALUES(?,?,?)", r.ID, now.Unix(), body); err != nil {
		return false, err
	}
	if err = tx.Commit(); err != nil {
		return false, err
	}
	return true, nil
}

func (s *store) read(id, status string, offset int, detail bool) ([]entry, error) {
	query := "SELECT id,created,status,body FROM reports WHERE created>? AND (?='' OR status=?) AND id LIKE ? ORDER BY created DESC,id LIMIT ? OFFSET ?"
	rows, err := s.db.Query(query, time.Now().Add(-retention).Unix(), status, status, id+"%", pageSize, offset)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []entry{}
	for rows.Next() {
		var item entry
		var body []byte
		if err = rows.Scan(&item.ID, &item.Created, &item.Status, &body); err != nil {
			return nil, err
		}
		clear, e := s.box.Open(nil, nil, body, []byte(item.ID))
		if e != nil {
			return nil, e
		}
		if err = json.Unmarshal(clear, &item.report); err != nil {
			return nil, err
		}
		item.Attached = item.Diagnostics != ""
		if !detail {
			item.Diagnostics = ""
			item.Screenshot = ""
			summary := []rune(strings.Join(strings.Fields(item.Message), " "))
			item.Message = string(summary[:min(100, len(summary))])
		}
		result = append(result, item)
	}
	return result, rows.Err()
}
