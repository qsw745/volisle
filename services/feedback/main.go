package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log"
	"mime"
	"net"
	"net/http"
	"os"
	"os/signal"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"
)

//go:embed admin/*
var assets embed.FS

const prefix = "/volisle/feedback/"
const maxBody = 4 << 20

var ref = regexp.MustCompile("^[0-9a-f]{32}$")
var search = regexp.MustCompile("^[0-9a-f]{0,32}$")

type bucket struct {
	until time.Time
	count int
}
type server struct {
	*store
	adminHash []byte
	notifier  *notifier
	mu        sync.Mutex
	sessions  map[string]time.Time
	limits    map[string]bucket
}

func (s *server) allow(key string, max int) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now()
	if len(s.limits) >= 4096 {
		for k, v := range s.limits {
			if now.After(v.until) {
				delete(s.limits, k)
			}
		}
		if _, ok := s.limits[key]; !ok && len(s.limits) >= 4096 {
			return false
		}
	}
	v := s.limits[key]
	if !now.Before(v.until) {
		v = bucket{now.Add(10 * time.Minute), 0}
	}
	if v.count >= max {
		return false
	}
	v.count++
	s.limits[key] = v
	return true
}

func respond(w http.ResponseWriter, status int, data any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(data)
}

func decode(w http.ResponseWriter, r *http.Request, limit int64, out any) bool {
	typ, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if typ != "application/json" {
		w.WriteHeader(415)
		return false
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
	if err != nil {
		w.WriteHeader(413)
		return false
	}
	d := json.NewDecoder(bytes.NewReader(data))
	d.DisallowUnknownFields()
	if !utf8.Valid(data) || d.Decode(out) != nil || d.Decode(new(any)) != io.EOF {
		w.WriteHeader(400)
		return false
	}
	return true
}

func (s *server) submit(w http.ResponseWriter, r *http.Request) {
	if !s.allow("submit:"+r.Header.Get("X-Real-IP"), 10) || !s.allow("global", 180) {
		w.WriteHeader(429)
		return
	}
	var v report
	if !decode(w, r, maxBody, &v) {
		return
	}
	if !ref.MatchString(v.ID) || strings.TrimSpace(v.Message) == "" || utf8.RuneCountInString(v.Message) > 4000 || len(v.Diagnostics) > 1600<<10 ||
		(v.Screenshot != "" && !v.Screenshot.valid()) {
		w.WriteHeader(422)
		return
	}
	now := time.Now()
	created, err := s.save(v, now)
	switch {
	case err == nil:
		if created {
			s.notifier.enqueue(notice{
				ID:             v.ID,
				Created:        now,
				HasDiagnostics: v.Diagnostics != "",
				HasScreenshot:  v.Screenshot != "",
			})
		}
		respond(w, 201, map[string]string{"id": v.ID})
	case errors.Is(err, errConflict):
		w.WriteHeader(409)
	case errors.Is(err, errCapacity):
		w.WriteHeader(507)
	default:
		w.WriteHeader(503)
	}
}

func (s *server) login(w http.ResponseWriter, r *http.Request) {
	if !s.allow("login:"+r.Header.Get("X-Real-IP"), 10) {
		w.WriteHeader(429)
		return
	}
	var v struct {
		Password string `json:"password"`
	}
	if !decode(w, r, 1024, &v) {
		return
	}
	hash := sha256.Sum256([]byte(v.Password))
	if subtle.ConstantTimeCompare(hash[:], s.adminHash) != 1 {
		w.WriteHeader(401)
		return
	}
	token := make([]byte, 32)
	rand.Read(token)
	key := hex.EncodeToString(token)
	s.mu.Lock()
	for id, expires := range s.sessions {
		if time.Now().After(expires) {
			delete(s.sessions, id)
		}
	}
	s.sessions[key] = time.Now().Add(time.Hour)
	s.mu.Unlock()
	respond(w, 200, map[string]string{"token": key})
}

func (s *server) admin(w http.ResponseWriter, r *http.Request) {
	key := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	s.mu.Lock()
	valid := time.Now().Before(s.sessions[key])
	if !valid || r.URL.Path == prefix+"admin/logout" {
		delete(s.sessions, key)
	}
	s.mu.Unlock()
	if !valid {
		w.WriteHeader(401)
		return
	}
	if r.URL.Path == prefix+"admin/logout" {
		w.WriteHeader(204)
		return
	}
	id := r.PathValue("id")
	if id != "" && !ref.MatchString(id) {
		w.WriteHeader(400)
		return
	}
	if r.Method == "GET" {
		var status string
		var offset int
		detail := id != ""
		if !detail {
			q := r.URL.Query()
			status = q.Get("status")
			id = strings.ToLower(q.Get("ref"))
			var err error
			if q.Has("offset") {
				offset, err = strconv.Atoi(q.Get("offset"))
			}
			if err != nil || offset < 0 || offset > 10000 || !search.MatchString(id) || (status != "" && status != "new" && status != "resolved") {
				w.WriteHeader(400)
				return
			}
		}
		list, err := s.read(id, status, offset, detail)
		if err != nil {
			w.WriteHeader(500)
			return
		}
		if detail {
			if len(list) != 1 {
				w.WriteHeader(404)
				return
			}
			respond(w, 200, list[0])
		} else {
			respond(w, 200, list)
		}
		return
	}
	if id == "" {
		w.WriteHeader(400)
		return
	}
	query, args := "DELETE FROM reports WHERE id=?", []any{id}
	if r.Method == "PATCH" {
		var v struct {
			Status string `json:"status"`
		}
		if !decode(w, r, 1024, &v) {
			return
		}
		if v.Status != "new" && v.Status != "resolved" {
			w.WriteHeader(400)
			return
		}
		query, args = "UPDATE reports SET status=? WHERE id=?", []any{v.Status, id}
	}
	res, err := s.db.Exec(query, args...)
	if err != nil {
		w.WriteHeader(500)
		return
	}
	if n, _ := res.RowsAffected(); n != 1 {
		w.WriteHeader(404)
		return
	}
	w.WriteHeader(204)
}

func (s *server) routes() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("POST "+prefix+"v1/reports", s.submit)
	m.HandleFunc("POST "+prefix+"admin/login", s.login)
	m.HandleFunc("POST "+prefix+"admin/logout", s.admin)
	m.HandleFunc("GET "+prefix+"admin/reports", s.admin)
	for _, method := range []string{"GET", "DELETE", "PATCH"} {
		m.HandleFunc(method+" "+prefix+"admin/reports/{id}", s.admin)
	}
	for path, typ := range map[string]string{"index.html": "text/html; charset=utf-8", "app.js": "text/javascript; charset=utf-8", "style.css": "text/css"} {
		data, err := assets.ReadFile("admin/" + path)
		if err != nil {
			panic(err)
		}
		if path == "index.html" {
			path = "{$}"
		}
		m.HandleFunc("GET "+prefix+"admin/"+path, func(w http.ResponseWriter, r *http.Request) { w.Header().Set("Content-Type", typ); w.Write(data) })
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; connect-src 'self'; style-src 'self'; img-src blob:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
		if origin := r.Header.Get("Origin"); origin != "" && origin != "https://qisw.top" {
			w.WriteHeader(403)
			return
		}
		m.ServeHTTP(w, r)
	})
}

func secret(name string) []byte {
	raw, err := hex.DecodeString(os.Getenv(name))
	if err != nil || len(raw) != 32 {
		log.Fatal("invalid configuration: ", name)
	}
	return raw
}

func main() {
	if len(os.Args) == 2 && os.Args[1] == "-test-email" {
		if err := sendTestEmailFromEnv(); err != nil {
			log.Fatal("test email failed: ", err)
		}
		log.Print("test email sent")
		return
	}
	db, err := openStore("reports.db", secret("DATA_KEY"))
	if err != nil {
		log.Fatal("database unavailable")
	}
	defer db.db.Close()
	if err = db.purge(time.Now()); err != nil {
		log.Fatal("retention check failed")
	}
	go func() {
		for now := range time.Tick(time.Hour) {
			if db.purge(now) != nil {
				log.Print("retention check failed")
			}
		}
	}()
	notify, err := newNotifierFromEnv()
	if err != nil {
		log.Fatal("invalid mail configuration: ", err)
	}
	s := &server{store: db, adminHash: secret("ADMIN_SHA256"), notifier: notify, sessions: map[string]time.Time{}, limits: map[string]bucket{}}
	// systemd owns the Unix socket. Local end-to-end tests use loopback only.
	var l net.Listener
	if port := os.Getenv("LOCAL_TEST_PORT"); port != "" {
		l, err = net.Listen("tcp", "127.0.0.1:"+port)
	} else {
		fd := os.NewFile(3, "feedback.socket")
		l, err = net.FileListener(fd)
		fd.Close()
	}
	if err != nil {
		log.Fatal("socket unavailable")
	}
	srv := http.Server{Handler: s.routes(), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 20 * time.Second, WriteTimeout: 30 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384}
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-sig
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctx)
	}()
	err = srv.Serve(l)
	notify.close(10 * time.Second)
	if err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}
