package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/jpeg"
	"os"
	"strings"
	"testing"
	"time"
)

func testJPEG(t *testing.T, width, height int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewGray(image.Rect(0, 0, width, height)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestScreenshotRoundTrip(t *testing.T) {
	s, path := fixture(t)
	raw := testJPEG(t, 16, 24)
	encoded := base64.StdEncoding.EncodeToString(raw)
	v := report{ID: id, Message: "写入失败", Screenshot: screenshot(encoded)}
	body, _ := json.Marshal(v)
	for range 2 {
		if got := call(t, s, "POST", "v1/reports", "", string(body), 201); got != `{"id":"`+id+`"}`+"\n" {
			t.Fatal("unexpected receipt")
		}
	}
	other := base64.StdEncoding.EncodeToString(testJPEG(t, 40, 24))
	call(t, s, "POST", "v1/reports", "", strings.Replace(string(body), encoded, other, 1), 409)
	call(t, s, "POST", "v1/reports", "", `{"id":"`+id+`","message":"写入失败"}`, 409)
	db, err := os.ReadFile(path)
	if err != nil || bytes.Contains(db, raw) || bytes.Contains(db, []byte(encoded)) {
		t.Fatal("plaintext screenshot")
	}

	detail := "admin/reports/" + id
	call(t, s, "GET", detail, "", "", 401)
	call(t, s, "GET", "v1/reports/"+id, "", "", 404)
	token := login(t, s)
	list := call(t, s, "GET", "admin/reports", token, "", 200)
	if strings.Count(list, id) != 1 || strings.Contains(list, "screenshot") || strings.Contains(list, encoded) {
		t.Fatal("list must exclude screenshots")
	}
	var got entry
	if err := json.Unmarshal([]byte(call(t, s, "GET", detail, token, "", 200)), &got); err != nil || got.report != v || got.Attached {
		t.Fatal("screenshot must be independent of diagnostics", err)
	}
	call(t, s, "POST", "admin/logout", token, "", 204)
	call(t, s, "GET", detail, token, "", 401)
	token = login(t, s)
	call(t, s, "DELETE", detail, token, "", 204)
	call(t, s, "GET", detail, token, "", 404)
	var count int
	if err := s.db.QueryRow("SELECT count(*) FROM reports").Scan(&count); err != nil || count != 0 {
		t.Fatal("deleted screenshot remains in store")
	}
}

func TestScreenshotValidation(t *testing.T) {
	encode := base64.StdEncoding.EncodeToString
	raw := testJPEG(t, 32, 24)
	valid := encode(raw)
	for name, bad := range map[string]string{
		"invalid base64": "!!!!",
		"data URL":       "data:image/jpeg;base64," + valid,
		"line breaks":    valid + "\r\n",
		"other format":   encode([]byte("<svg></svg>")),
		"truncated JPEG": encode(raw[:len(raw)-2]),
		"multiple JPEGs": encode(bytes.Join([][]byte{raw, raw}, nil)),
		"too wide":       encode(testJPEG(t, 2561, 2)),
		"too tall":       encode(testJPEG(t, 2, 2561)),
	} {
		t.Run(name, func(t *testing.T) {
			s, _ := fixture(t)
			body, _ := json.Marshal(report{ID: id, Message: "test", Screenshot: screenshot(bad)})
			call(t, s, "POST", "v1/reports", "", string(body), 422)
		})
	}
	s, _ := fixture(t)
	for _, bad := range []string{`null`, `""`, `[]`, `{"url":"x"}`, `"` + valid + `","screenshot":"` + valid + `"`} {
		call(t, s, "POST", "v1/reports", "", `{"id":"`+id+`","message":"test","screenshot":`+bad+`}`, 400)
	}
	if list := call(t, s, "GET", "admin/reports", login(t, s), "", 200); list != "[]\n" {
		t.Fatal("invalid screenshot was saved")
	}
}

// Use JPEG comment segments to reach the exact byte limit without relying on
// the encoder's compression ratio.
func TestScreenshotLimitsAndRetention(t *testing.T) {
	s, _ := fixture(t)
	raw := testJPEG(t, 2560, 1)
	large := bytes.Clone(raw[:2])
	for rest := (1 << 20) - len(raw); rest > 0; {
		size := min(rest, 65535)
		large = append(large, 0xff, 0xfe, byte((size-2)>>8), byte(size-2))
		large = append(large, make([]byte, size-4)...)
		rest -= size
	}
	large = append(large, raw[2:]...)
	v := report{ID: id, Message: "test", Diagnostics: strings.Repeat("d", 1600<<10), Screenshot: screenshot(base64.StdEncoding.EncodeToString(large))}
	body, _ := json.Marshal(v)
	full := string(body) + strings.Repeat(" ", (4<<20)-len(body))
	call(t, s, "POST", "v1/reports", "", full, 201)
	call(t, s, "POST", "v1/reports", "", full+" ", 413)
	// One extra fill byte before EOI keeps both the JPEG valid and its
	// Base64 length unchanged. Only the decoded byte count exceeds the limit.
	oversize := append(large[:len(large)-1], 0xff, 0xd9)
	if _, err := jpeg.Decode(bytes.NewReader(oversize)); err != nil || len(oversize) != (1<<20)+1 {
		t.Fatal("invalid oversized test image", err)
	}
	bad, _ := json.Marshal(report{ID: id, Message: "test", Screenshot: screenshot(base64.StdEncoding.EncodeToString(oversize))})
	call(t, s, "POST", "v1/reports", "", string(bad), 422)
	token := login(t, s)
	detail := "admin/reports/" + id
	var got entry
	if err := json.Unmarshal([]byte(call(t, s, "GET", detail, token, "", 200)), &got); err != nil || got.report != v || !got.Attached {
		t.Fatal("limit-sized attachments were not preserved", err)
	}
	now := time.Now()
	if _, err := s.db.Exec("UPDATE reports SET created=?", now.Add(-retention).Unix()); err != nil {
		t.Fatal(err)
	}
	call(t, s, "GET", detail, token, "", 404)
	if err := s.purge(now); err != nil {
		t.Fatal(err)
	}
	var count int
	if err := s.db.QueryRow("SELECT count(*) FROM reports").Scan(&count); err != nil || count != 0 {
		t.Fatal("expired screenshot remains in store")
	}
}

func TestPreScreenshotReportRetry(t *testing.T) {
	s, _ := fixture(t)
	legacy := `{"id":"` + id + `","message":"old","diagnostics":"report"}`
	body := s.box.Seal(nil, nil, []byte(legacy), []byte(id))
	if _, err := s.db.Exec("INSERT INTO reports (id,created,body) VALUES(?,?,?)", id, time.Now().Unix(), body); err != nil {
		t.Fatal(err)
	}
	call(t, s, "POST", "v1/reports", "", legacy, 201)
	detail := call(t, s, "GET", "admin/reports/"+id, login(t, s), "", 200)
	if strings.Contains(detail, "screenshot") || !strings.Contains(detail, `"diagnostics":"report"`) {
		t.Fatal("legacy report changed")
	}
}
