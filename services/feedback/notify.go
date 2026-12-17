package main

import (
	"crypto/tls"
	"errors"
	"fmt"
	"log"
	"mime"
	"net"
	"net/mail"
	"net/smtp"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	defaultAdminURL   = "https://qisw.top/volisle/feedback/admin/"
	notifyQueueSize   = 64
	notifyDialTimeout = 15 * time.Second
	notifyIOTimeout   = 20 * time.Second
	notifyRetryDelay  = 2 * time.Second
)

var cstZone = time.FixedZone("CST", 8*3600)

type notice struct {
	ID             string
	Created        time.Time
	HasDiagnostics bool
	HasScreenshot  bool
}

type smtpConfig struct {
	Host     string
	Port     int
	User     string
	Pass     string
	From     string
	To       []string
	AdminURL string
}

type notifier struct {
	cfg        smtpConfig
	sendFn     func(notice) error
	retryDelay time.Duration
	ch         chan notice
	wg         sync.WaitGroup
	mu         sync.Mutex
	closed     bool
}

func hasHeaderInjection(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return true
		}
	}
	return false
}

func parseBareAddress(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" || hasHeaderInjection(raw) {
		return "", errors.New("invalid email address")
	}
	addr, err := mail.ParseAddress(raw)
	if err != nil || addr.Address == "" || hasHeaderInjection(addr.Address) {
		return "", errors.New("invalid email address")
	}
	return addr.Address, nil
}

func loadSMTPConfig(getenv func(string) string) (*smtpConfig, error) {
	host := strings.TrimSpace(getenv("SMTP_HOST"))
	portRaw := strings.TrimSpace(getenv("SMTP_PORT"))
	user := strings.TrimSpace(getenv("SMTP_USER"))
	pass := getenv("SMTP_PASS")
	fromRaw := strings.TrimSpace(getenv("NOTIFY_FROM"))
	toRaw := strings.TrimSpace(getenv("NOTIFY_TO"))
	adminURL := strings.TrimSpace(getenv("ADMIN_URL"))

	if host == "" && portRaw == "" && user == "" && pass == "" && fromRaw == "" && toRaw == "" {
		return nil, nil
	}
	if host == "" || hasHeaderInjection(host) || strings.ContainsAny(host, " \t:/") {
		return nil, errors.New("invalid SMTP_HOST")
	}
	port := 465
	if portRaw != "" {
		p, err := strconv.Atoi(portRaw)
		if err != nil || p < 1 || p > 65535 {
			return nil, errors.New("invalid SMTP_PORT")
		}
		port = p
	}
	if user == "" || hasHeaderInjection(user) {
		return nil, errors.New("invalid SMTP_USER")
	}
	if pass == "" || hasHeaderInjection(pass) {
		return nil, errors.New("invalid SMTP_PASS")
	}
	if fromRaw == "" {
		fromRaw = user
	}
	from, err := parseBareAddress(fromRaw)
	if err != nil {
		return nil, errors.New("invalid NOTIFY_FROM")
	}
	if toRaw == "" {
		return nil, errors.New("missing NOTIFY_TO")
	}
	var to []string
	seen := map[string]bool{}
	for _, part := range strings.Split(toRaw, ",") {
		addr, err := parseBareAddress(part)
		if err != nil {
			return nil, errors.New("invalid NOTIFY_TO")
		}
		lower := strings.ToLower(addr)
		if !seen[lower] {
			seen[lower] = true
			to = append(to, addr)
		}
	}
	if len(to) == 0 {
		return nil, errors.New("missing NOTIFY_TO")
	}
	if adminURL == "" {
		adminURL = defaultAdminURL
	} else if !strings.HasPrefix(adminURL, "https://") || hasHeaderInjection(adminURL) {
		return nil, errors.New("invalid ADMIN_URL")
	}
	return &smtpConfig{
		Host:     host,
		Port:     port,
		User:     user,
		Pass:     pass,
		From:     from,
		To:       to,
		AdminURL: adminURL,
	}, nil
}

func sendTestEmailFromEnv() error {
	cfg, err := loadSMTPConfig(os.Getenv)
	if err != nil {
		return err
	}
	if cfg == nil {
		return errors.New("SMTP not configured")
	}
	now := time.Now().In(cstZone)
	subject := mime.QEncoding.Encode("utf-8", "[盘屿反馈] 邮件提醒配置测试")
	fromName := mime.QEncoding.Encode("utf-8", "盘屿反馈")
	var b strings.Builder
	b.WriteString("From: " + fromName + " <" + cfg.From + ">\r\n")
	b.WriteString("To: " + strings.Join(cfg.To, ", ") + "\r\n")
	b.WriteString("Subject: " + subject + "\r\n")
	b.WriteString("Date: " + now.Format(time.RFC1123Z) + "\r\n")
	b.WriteString("Message-ID: <volisle-feedback-test-" + strconv.FormatInt(now.UnixNano(), 10) + "@" + cfg.Host + ">\r\n")
	b.WriteString("MIME-Version: 1.0\r\n")
	b.WriteString("Content-Type: text/plain; charset=UTF-8\r\n")
	b.WriteString("Content-Transfer-Encoding: 8bit\r\n\r\n")
	b.WriteString("这是一封盘屿反馈后台的测试邮件。\r\n\r\n")
	b.WriteString("收到此邮件表示线上反馈服务的 SMTP 提醒通道已配置成功。\r\n")
	b.WriteString("测试时间：" + now.Format("2006-01-02 15:04:05 -0700") + "\r\n")
	b.WriteString("管理后台：" + cfg.AdminURL + "\r\n")
	return sendViaSMTP(*cfg, []byte(b.String()), &tls.Config{
		ServerName: cfg.Host,
		MinVersion: tls.VersionTLS12,
	})
}

func newNotifierFromEnv() (*notifier, error) {
	cfg, err := loadSMTPConfig(os.Getenv)
	if err != nil || cfg == nil {
		return nil, err
	}
	return newNotifier(*cfg, nil), nil
}

func newNotifier(cfg smtpConfig, sendFn func(notice) error) *notifier {
	n := &notifier{
		cfg:        cfg,
		retryDelay: notifyRetryDelay,
		ch:         make(chan notice, notifyQueueSize),
	}
	if sendFn != nil {
		n.sendFn = sendFn
	} else {
		n.sendFn = n.sendSMTP
	}
	n.wg.Add(1)
	go n.worker()
	return n
}

func (n *notifier) enqueue(item notice) {
	if n == nil {
		return
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.closed {
		return
	}
	select {
	case n.ch <- item:
	default:
		log.Printf("feedback email queue full; skipped id=%s", shortID(item.ID))
	}
}

func (n *notifier) close(timeout time.Duration) {
	if n == nil {
		return
	}
	n.mu.Lock()
	if !n.closed {
		n.closed = true
		close(n.ch)
	}
	n.mu.Unlock()
	done := make(chan struct{})
	go func() {
		n.wg.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(timeout):
		log.Print("feedback email worker timed out on shutdown")
	}
}

func (n *notifier) worker() {
	defer n.wg.Done()
	for item := range n.ch {
		err := n.sendFn(item)
		if err != nil {
			if n.retryDelay > 0 {
				time.Sleep(n.retryDelay)
			}
			err = n.sendFn(item)
		}
		if err != nil {
			log.Printf("feedback email failed id=%s: %v", shortID(item.ID), err)
		}
	}
}

func shortID(id string) string {
	if len(id) > 8 {
		return id[:8]
	}
	return id
}

func formatNoticeMessage(cfg smtpConfig, item notice) []byte {
	created := item.Created.In(cstZone)
	subject := mime.QEncoding.Encode("utf-8", fmt.Sprintf("[盘屿反馈] 新提交 #%s", shortID(item.ID)))
	fromName := mime.QEncoding.Encode("utf-8", "盘屿反馈")
	diagText := "未附带"
	if item.HasDiagnostics {
		diagText = "已附带"
	}
	shotText := "未附带"
	if item.HasScreenshot {
		shotText = "已附带"
	}
	var b strings.Builder
	b.WriteString("From: " + fromName + " <" + cfg.From + ">\r\n")
	b.WriteString("To: " + strings.Join(cfg.To, ", ") + "\r\n")
	b.WriteString("Subject: " + subject + "\r\n")
	b.WriteString("Date: " + created.Format(time.RFC1123Z) + "\r\n")
	b.WriteString("Message-ID: <volisle-feedback-" + item.ID + "@" + cfg.Host + ">\r\n")
	b.WriteString("MIME-Version: 1.0\r\n")
	b.WriteString("Content-Type: text/plain; charset=UTF-8\r\n")
	b.WriteString("Content-Transfer-Encoding: 8bit\r\n")
	b.WriteString("\r\n")
	b.WriteString("收到一条新的盘屿用户反馈（仅包含脱敏元信息，不含正文和附件）。\r\n\r\n")
	b.WriteString("反馈编号：" + item.ID + "\r\n")
	b.WriteString("提交时间：" + created.Format("2006-01-02 15:04:05 -0700") + "\r\n")
	b.WriteString("诊断报告：" + diagText + "\r\n")
	b.WriteString("问题截图：" + shotText + "\r\n\r\n")
	b.WriteString("请前往管理后台查看详情（可输入编号前几位检索）：\r\n")
	b.WriteString(cfg.AdminURL + "\r\n")
	return []byte(b.String())
}

type loginAuth struct {
	user, pass string
}

func (a loginAuth) Start(server *smtp.ServerInfo) (string, []byte, error) {
	if !server.TLS {
		return "", nil, errors.New("unencrypted connection")
	}
	return "LOGIN", nil, nil
}

func (a loginAuth) Next(fromServer []byte, more bool) ([]byte, error) {
	if !more {
		return nil, nil
	}
	prompt := strings.ToLower(strings.TrimSpace(string(fromServer)))
	switch {
	case strings.Contains(prompt, "username"):
		return []byte(a.user), nil
	case strings.Contains(prompt, "password"):
		return []byte(a.pass), nil
	default:
		return nil, errors.New("unexpected LOGIN challenge")
	}
}

func (n *notifier) sendSMTP(item notice) error {
	return sendViaSMTP(n.cfg, formatNoticeMessage(n.cfg, item), &tls.Config{
		ServerName: n.cfg.Host,
		MinVersion: tls.VersionTLS12,
	})
}

func sendViaSMTP(cfg smtpConfig, msg []byte, tlsCfg *tls.Config) error {
	addr := net.JoinHostPort(cfg.Host, strconv.Itoa(cfg.Port))
	dialer := &net.Dialer{Timeout: notifyDialTimeout}
	var (
		conn net.Conn
		err  error
	)
	if cfg.Port == 465 {
		conn, err = tls.DialWithDialer(dialer, "tcp", addr, tlsCfg)
	} else {
		conn, err = dialer.Dial("tcp", addr)
	}
	if err != nil {
		return err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(notifyIOTimeout))

	client, err := smtp.NewClient(conn, cfg.Host)
	if err != nil {
		return err
	}
	defer client.Close()

	if cfg.Port != 465 {
		ok, _ := client.Extension("STARTTLS")
		if !ok {
			return errors.New("smtp server does not support STARTTLS")
		}
		if err = client.StartTLS(tlsCfg); err != nil {
			return err
		}
	}

	if ok, mech := client.Extension("AUTH"); ok {
		var auth smtp.Auth
		upper := strings.ToUpper(mech)
		if strings.Contains(upper, "PLAIN") {
			auth = smtp.PlainAuth("", cfg.User, cfg.Pass, cfg.Host)
		} else if strings.Contains(upper, "LOGIN") {
			auth = loginAuth{user: cfg.User, pass: cfg.Pass}
		} else {
			return errors.New("unsupported SMTP AUTH mechanism")
		}
		if err = client.Auth(auth); err != nil {
			return err
		}
	} else {
		return errors.New("smtp server does not advertise AUTH")
	}

	if err = client.Mail(cfg.From); err != nil {
		return err
	}
	for _, rcpt := range cfg.To {
		if err = client.Rcpt(rcpt); err != nil {
			return err
		}
	}
	wc, err := client.Data()
	if err != nil {
		return err
	}
	if _, err = wc.Write(msg); err != nil {
		_ = wc.Close()
		return err
	}
	if err = wc.Close(); err != nil {
		return err
	}
	// Message has already been accepted (DATA 250 OK). Some providers (e.g. QQ Mail)
	// may close the socket right after DATA or on QUIT without affecting delivery.
	_ = client.Quit()
	return nil
}
