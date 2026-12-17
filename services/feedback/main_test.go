package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

var id = strings.Repeat("c", 32)

func fixture(t *testing.T) (*server, string) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "test.db")
	db, err := openStore(path, []byte(strings.Repeat("k", 32)))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.db.Close() })
	hash := sha256.Sum256([]byte("test-only"))
	return &server{store: db, adminHash: hash[:], sessions: map[string]time.Time{}, limits: map[string]bucket{}}, path
}
func call(t *testing.T, s *server, method, path, token, body string, want int) string {
	t.Helper()
	r := httptest.NewRequest(method, prefix+path, strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json")
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	s.routes().ServeHTTP(w, r)
	if w.Code != want || w.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("%s %s: got %d want %d", method, path, w.Code, want)
	}
	return w.Body.String()
}
func login(t *testing.T, s *server) string {
	var m map[string]string
	if json.Unmarshal([]byte(call(t, s, "POST", "admin/login", "", `{"password":"test-only"}`, 200)), &m) != nil || len(m["token"]) != 64 {
		t.Fatal("login")
	}
	return m["token"]
}
func TestRoundTrip(t *testing.T) {
	s, path := fixture(t)
	r := report{ID: id, Message: "工单 <b>模拟</b>", Diagnostics: strings.Repeat("模拟诊断\n", 35000) + "END-QA"}
	body, _ := json.Marshal(r)
	for i := 0; i < 2; i++ {
		call(t, s, "POST", "v1/reports", "", string(body), 201)
	}
	call(t, s, "POST", "v1/reports", "", strings.Replace(string(body), "工单", "变更", 1), 409)
	raw, err := os.ReadFile(path)
	if err != nil || strings.Contains(string(raw), "模拟") || strings.Contains(string(raw), "END-QA") {
		t.Fatal("plaintext")
	}
	detail := "admin/reports/" + id
	for _, method := range []string{"GET", "PATCH", "DELETE"} {
		call(t, s, method, detail, "", "", 401)
	}
	call(t, s, "GET", "admin/reports", "", "", 401)
	call(t, s, "POST", "admin/login", "", `{"password":"wrong"}`, 401)
	token := login(t, s)
	query := "admin/reports?status=new&ref=CCC"
	list := call(t, s, "GET", query, token, "", 200)
	if strings.Count(list, id) != 1 || strings.Contains(list, "END-QA") {
		t.Fatal("summary")
	}
	var got entry
	if json.Unmarshal([]byte(call(t, s, "GET", detail, token, "", 200)), &got) != nil || got.report != r || !got.Attached {
		t.Fatal("truncated")
	}
	call(t, s, "PATCH", detail, token, `{"status":"resolved"}`, 204)
	if call(t, s, "GET", query, token, "", 200) != "[]\n" {
		t.Fatal("status")
	}
	call(t, s, "DELETE", detail, token, "", 204)
	call(t, s, "GET", detail, token, "", 404)
	call(t, s, "POST", "admin/logout", token, "", 204)
	call(t, s, "GET", "admin/reports", token, "", 401)
}
func TestBoundsAndSession(t *testing.T) {
	s, _ := fixture(t)
	call(t, s, "POST", "v1/reports", "", strings.Repeat("x", maxBody+1), 413)
	call(t, s, "POST", "v1/reports", "", `{"password":"1234"}`, 400)
	call(t, s, "POST", "v1/reports", "", `{} {}`, 400)
	call(t, s, "POST", "v1/reports", "", `{"id":"../","message":"x"}`, 422)
	call(t, s, "POST", "v1/reports", "", `{"id":"`+id+`","message":" "}`, 422)
	call(t, s, "POST", "v1/reports", "", `{"id":"`+id+`","message":"ok"}`, 201)
	token := login(t, s)
	call(t, s, "GET", "admin/reports?ref=%25", token, "", 400)
	if strings.Contains(call(t, s, "GET", "admin/reports/"+id, token, "", 200), `"diagnostics"`) {
		t.Fatal("opt out")
	}
	s.sessions[token] = time.Now().Add(-time.Minute)
	call(t, s, "GET", "admin/reports", token, "", 401)
	for i := 0; i < 4; i++ {
		call(t, s, "POST", "v1/reports", "", "{}", 422)
	}
	call(t, s, "POST", "v1/reports", "", "{}", 429)
}
func TestRetentionAndPagination(t *testing.T) {
	s, _ := fixture(t)
	now := time.Now()
	for i := 0; i < 27; i++ {
		created := now
		if i == 0 {
			created = now.Add(-retention)
		}
		if created, err := s.save(report{ID: fmt.Sprintf("%032x", i), Message: "test"}, created); err != nil || !created {
			t.Fatal(err)
		}
	}
	if err := s.purge(now); err != nil {
		t.Fatal(err)
	}
	var count int
	if err := s.db.QueryRow("SELECT count(*) FROM reports").Scan(&count); err != nil || count != 26 {
		t.Fatal("retention")
	}
	rows, err := s.read("", "", 25, false)
	if err != nil || len(rows) != 1 {
		t.Fatal("pagination")
	}
}
func TestOriginAndPublicRoutes(t *testing.T) {
	s, _ := fixture(t)
	call(t, s, "GET", "v1/reports", "", "", 405)
	call(t, s, "GET", "admin/", "", "", 200)
	r := httptest.NewRequest("POST", prefix+"admin/login", nil)
	r.Header.Set("Origin", "https://example.com")
	w := httptest.NewRecorder()
	s.routes().ServeHTTP(w, r)
	if w.Code != 403 {
		t.Fatal("origin")
	}
}
