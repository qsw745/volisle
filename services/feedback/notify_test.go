package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/json"
	"errors"
	"math/big"
	"net"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestLoadSMTPConfig(t *testing.T) {
	empty := func(string) string { return "" }
	cfg, err := loadSMTPConfig(empty)
	if err != nil || cfg != nil {
		t.Fatalf("empty env should disable notifier: cfg=%v err=%v", cfg, err)
	}

	envMap := func(m map[string]string) func(string) string {
		return func(k string) string { return m[k] }
	}

	// Partial configuration must fail fast.
	if _, err := loadSMTPConfig(envMap(map[string]string{
		"SMTP_HOST": "smtp.qq.com",
	})); err == nil {
		t.Fatal("partial config should fail")
	}

	// Header injection must be rejected.
	if _, err := loadSMTPConfig(envMap(map[string]string{
		"SMTP_HOST": "smtp.qq.com",
		"SMTP_USER": "sender@example.com",
		"SMTP_PASS": "secret",
		"NOTIFY_TO": "a@example.com\r\nBcc: evil@example.com",
	})); err == nil {
		t.Fatal("CRLF injection should fail")
	}

	// Non-HTTPS admin URL must be rejected.
	if _, err := loadSMTPConfig(envMap(map[string]string{
		"SMTP_HOST": "smtp.qq.com",
		"SMTP_USER": "sender@example.com",
		"SMTP_PASS": "secret",
		"NOTIFY_TO": "owner@example.com",
		"ADMIN_URL": "http://example.com/admin/",
	})); err == nil {
		t.Fatal("non-https ADMIN_URL should fail")
	}

	// Valid minimal configuration uses default port 465, NOTIFY_FROM=SMTP_USER, and default AdminURL.
	cfg, err = loadSMTPConfig(envMap(map[string]string{
		"SMTP_HOST": "smtp.qq.com",
		"SMTP_USER": "sender@qq.com",
		"SMTP_PASS": "auth-code",
		"NOTIFY_TO": "owner@qq.com, Owner@QQ.com , backup@example.com",
	}))
	if err != nil || cfg == nil {
		t.Fatalf("valid config failed: %v", err)
	}
	if cfg.Port != 465 || cfg.From != "sender@qq.com" || cfg.AdminURL != defaultAdminURL {
		t.Fatalf("unexpected defaults: %+v", cfg)
	}
	if len(cfg.To) != 2 || cfg.To[0] != "owner@qq.com" || cfg.To[1] != "backup@example.com" {
		t.Fatalf("unexpected recipients: %v", cfg.To)
	}
}

func TestFormatNoticeMessageExcludesUserContent(t *testing.T) {
	cfg := smtpConfig{
		Host:     "smtp.qq.com",
		Port:     465,
		From:     "sender@qq.com",
		To:       []string{"owner@qq.com"},
		AdminURL: defaultAdminURL,
	}
	raw := string(formatNoticeMessage(cfg, notice{
		ID:             id,
		Created:        time.Date(2026, 12, 17, 1, 20, 30, 0, time.UTC),
		HasDiagnostics: true,
		HasScreenshot:  false,
	}))
	for _, want := range []string{
		"From: =?utf-8?q?",
		"<sender@qq.com>\r\n",
		"To: owner@qq.com\r\n",
		"Message-ID: <volisle-feedback-" + id + "@smtp.qq.com>\r\n",
		"反馈编号：" + id,
		"提交时间：2026-12-17 09:20:30 +0800",
		"诊断报告：已附带",
		"问题截图：未附带",
		defaultAdminURL,
	} {
		if !strings.Contains(raw, want) {
			t.Fatalf("missing %q in message:\n%s", want, raw)
		}
	}
}

func TestSubmitNotifiesOnceAndIgnoresDuplicateRetries(t *testing.T) {
	s, _ := fixture(t)
	var (
		mu       sync.Mutex
		received []notice
		attempts int
	)
	n := newNotifier(smtpConfig{Host: "smtp.example.com", Port: 465, From: "a@example.com", To: []string{"b@example.com"}, AdminURL: defaultAdminURL}, func(item notice) error {
		mu.Lock()
		defer mu.Unlock()
		attempts++
		if attempts == 1 {
			return errors.New("transient error")
		}
		received = append(received, item)
		return nil
	})
	n.retryDelay = 5 * time.Millisecond
	s.notifier = n

	r := report{ID: id, Message: "绝密正文不应出现在提醒中", Diagnostics: "诊断日志内容"}
	body, _ := json.Marshal(r)
	// First submit creates row -> enqueues 1 notification.
	call(t, s, "POST", "v1/reports", "", string(body), 201)
	// Idempotent retry -> returns 201 but must NOT enqueue a second notification.
	call(t, s, "POST", "v1/reports", "", string(body), 201)
	// Conflicting content -> returns 409 and must NOT notify.
	call(t, s, "POST", "v1/reports", "", strings.Replace(string(body), "绝密", "改写", 1), 409)

	n.close(2 * time.Second)
	mu.Lock()
	defer mu.Unlock()
	if attempts != 2 || len(received) != 1 {
		t.Fatalf("expected 2 attempts (1 retry) and 1 delivered notice; got attempts=%d received=%d", attempts, len(received))
	}
	if received[0].ID != id || !received[0].HasDiagnostics || received[0].HasScreenshot {
		t.Fatalf("unexpected notice metadata: %+v", received[0])
	}
}

func selfSignedCert(t *testing.T) (tls.Certificate, *x509.CertPool) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "127.0.0.1"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageKeyEncipherment | x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		DNSNames:     []string{"localhost"},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert := tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
	parsed, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(parsed)
	return cert, pool
}

func TestSendViaSMTPSTARTTLSAndLoginAuth(t *testing.T) {
	cert, pool := selfSignedCert(t)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()

	var (
		mu       sync.Mutex
		gotFrom  string
		gotRcpt  string
		gotBody  string
		gotUser  string
		gotPass  string
		serverOK bool
	)
	done := make(chan struct{})
	go func() {
		defer close(done)
		rawConn, err := ln.Accept()
		if err != nil {
			return
		}
		defer rawConn.Close()
		var conn net.Conn = rawConn
		rw := bufio.NewReadWriter(bufio.NewReader(conn), bufio.NewWriter(conn))
		write := func(line string) {
			_, _ = rw.WriteString(line + "\r\n")
			_ = rw.Flush()
		}
		write("220 localhost ESMTP")
		inTLS := false
		for {
			line, err := rw.ReadString('\n')
			if err != nil {
				return
			}
			cmd := strings.TrimRight(line, "\r\n")
			upper := strings.ToUpper(cmd)
			switch {
			case strings.HasPrefix(upper, "EHLO "):
				write("250-localhost")
				if !inTLS {
					write("250 STARTTLS")
				} else {
					write("250 AUTH LOGIN")
				}
			case upper == "STARTTLS":
				write("220 Ready to start TLS")
				tlsConn := tls.Server(conn, &tls.Config{Certificates: []tls.Certificate{cert}})
				if err := tlsConn.Handshake(); err != nil {
					return
				}
				conn = tlsConn
				rw = bufio.NewReadWriter(bufio.NewReader(conn), bufio.NewWriter(conn))
				inTLS = true
			case upper == "AUTH LOGIN":
				write("334 " + base64.StdEncoding.EncodeToString([]byte("Username:")))
				u, _ := rw.ReadString('\n')
				ub, _ := base64.StdEncoding.DecodeString(strings.TrimSpace(u))
				write("334 " + base64.StdEncoding.EncodeToString([]byte("Password:")))
				p, _ := rw.ReadString('\n')
				pb, _ := base64.StdEncoding.DecodeString(strings.TrimSpace(p))
				mu.Lock()
				gotUser, gotPass = string(ub), string(pb)
				mu.Unlock()
				write("235 Authentication successful")
			case strings.HasPrefix(upper, "MAIL FROM:"):
				mu.Lock()
				gotFrom = cmd
				mu.Unlock()
				write("250 OK")
			case strings.HasPrefix(upper, "RCPT TO:"):
				mu.Lock()
				gotRcpt = cmd
				mu.Unlock()
				write("250 OK")
			case upper == "DATA":
				write("354 End data with <CR><LF>.<CR><LF>")
				var sb strings.Builder
				for {
					dl, err := rw.ReadString('\n')
					if err != nil {
						return
					}
					if dl == ".\r\n" || dl == ".\n" {
						break
					}
					sb.WriteString(dl)
				}
				mu.Lock()
				gotBody = sb.String()
				serverOK = true
				mu.Unlock()
				write("250 OK")
			case upper == "QUIT":
				write("221 Bye")
				return
			default:
				write("250 OK")
			}
		}
	}()

	_, portStr, _ := net.SplitHostPort(ln.Addr().String())
	port, _ := strconv.Atoi(portStr)
	cfg := smtpConfig{
		Host:     "localhost",
		Port:     port,
		User:     "sender@qq.com",
		Pass:     "secret-auth-code",
		From:     "sender@qq.com",
		To:       []string{"owner@qq.com"},
		AdminURL: defaultAdminURL,
	}
	msg := formatNoticeMessage(cfg, notice{ID: id, Created: time.Now(), HasDiagnostics: true})
	err = sendViaSMTP(cfg, msg, &tls.Config{ServerName: "localhost", RootCAs: pool, MinVersion: tls.VersionTLS12})
	if err != nil {
		t.Fatalf("sendViaSMTP failed: %v", err)
	}
	<-done
	mu.Lock()
	defer mu.Unlock()
	if !serverOK || gotUser != "sender@qq.com" || gotPass != "secret-auth-code" {
		t.Fatalf("auth mismatch: ok=%v user=%q pass=%q", serverOK, gotUser, gotPass)
	}
	if !strings.Contains(gotFrom, "sender@qq.com") || !strings.Contains(gotRcpt, "owner@qq.com") || !strings.Contains(gotBody, id) {
		t.Fatalf("envelope/body mismatch: from=%q rcpt=%q body=%q", gotFrom, gotRcpt, gotBody)
	}
}
