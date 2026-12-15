package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"image/jpeg"
	"io"
	"strings"
	"sync"
)

const maxScreenshotBytes = 1 << 20
const maxScreenshotEdge = 2560

type screenshot string

// Omission means no attachment. Reject null, empty and duplicate fields so a
// client cannot accidentally replace one image with another in a single post.
func (s *screenshot) UnmarshalJSON(data []byte) error {
	if *s != "" || json.Unmarshal(data, (*string)(s)) != nil || *s == "" {
		return errors.New("expected one nonempty screenshot string")
	}
	return nil
}

// Progressive JPEGs can take much more memory to decode than their file size.
// Serialize the full decode within the service's 384 MiB memory budget.
var jpegDecodeMu sync.Mutex

func (s screenshot) valid() bool {
	enc := base64.StdEncoding.Strict()
	if len(s) > enc.EncodedLen(maxScreenshotBytes) || strings.ContainsAny(string(s), "\r\n") {
		return false
	}
	raw, err := enc.DecodeString(string(s))
	if err != nil || len(raw) > maxScreenshotBytes {
		return false
	}
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(raw))
	if err != nil || min(cfg.Width, cfg.Height) <= 0 || max(cfg.Width, cfg.Height) > maxScreenshotEdge {
		return false
	}
	jpegDecodeMu.Lock()
	defer jpegDecodeMu.Unlock()
	r := jpegInput(raw)
	_, err = jpeg.Decode(&r)
	return err == nil && len(r) == 0
}

// Stop each read at a possible end-of-image marker (FF D9). The JPEG decoder
// can then finish without buffering any bytes of a second, appended image.
type jpegInput []byte

func (r *jpegInput) Read(dst []byte) (int, error) {
	if len(*r) == 0 {
		return 0, io.EOF
	}
	b := (*r)[:min(len(*r), len(dst))]
	if i := bytes.IndexByte(b, 0xd9); i >= 0 {
		b = b[:i+1]
	}
	*r = (*r)[len(b):]
	return copy(dst, b), nil
}
