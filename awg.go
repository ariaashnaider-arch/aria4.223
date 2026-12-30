package main

import (
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// AmneziaWG has its own UDP service and key store; it is not an Xray inbound.
// Only the VPS installation can provision peers. Never expose this file or its
// private keys through the unauthenticated customer/subscription endpoints.
type awgPeer struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Address    string `json:"address"`
	PrivateKey string `json:"privateKey"`
	PublicKey  string `json:"publicKey"`
}
type awgState struct {
	PrivateKey string    `json:"privateKey"`
	PublicKey  string    `json:"publicKey"`
	HPKey      string    `json:"headerProtectionKey"`
	Peers      []awgPeer `json:"peers"`
}

const awgPort = 585

func awgKey() (string, string, error) {
	k, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return "", "", err
	}
	return base64.StdEncoding.EncodeToString(k.Bytes()), base64.StdEncoding.EncodeToString(k.PublicKey().Bytes()), nil
}

func (a *App) awgDir() string { return filepath.Join(a.cfg.DataDir, "awg") }

func (a *App) loadAWG() (awgState, error) {
	var s awgState
	b, err := os.ReadFile(filepath.Join(a.awgDir(), "state.json"))
	if os.IsNotExist(err) {
		return s, nil
	}
	if err != nil {
		return s, err
	}
	if err := json.Unmarshal(b, &s); err != nil {
		return s, err
	}
	return s, nil
}

func awgAtomicFile(path string, b []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".awg-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(b)
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}

func (a *App) saveAWG(s awgState) error {
	// This config is consumed by the isolated UDP sidecar through the shared
	// private volume. Keeping the panel without NET_ADMIN protects its API.
	var b strings.Builder
	fmt.Fprintf(&b, "[Interface]\nPrivateKey = %s\nListenPort = %d\nS1 = 16\nS2 = 16\nS3 = 16\nS4 = 16\nH1 = 1\nH2 = 2\nH3 = 3\nH4 = 4\nHeaderProtectionKey = %s\n\n", s.PrivateKey, awgPort, s.HPKey)
	for _, p := range s.Peers {
		fmt.Fprintf(&b, "[Peer]\nPublicKey = %s\nAllowedIPs = %s/32\n\n", p.PublicKey, p.Address)
	}
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	// Store state first: a crash never leaves an untracked peer enabled.
	if err = awgAtomicFile(filepath.Join(a.awgDir(), "state.json"), data); err != nil {
		return err
	}
	return awgAtomicFile(filepath.Join(a.awgDir(), "server.conf"), []byte(b.String()))
}

func awgAddress(s awgState) (string, error) {
	used := map[string]bool{}
	for _, p := range s.Peers {
		used[p.Address] = true
	}
	for n := 2; n < 255; n++ {
		ip := fmt.Sprintf("10.77.0.%d", n)
		if !used[ip] {
			return ip, nil
		}
	}
	return "", fmt.Errorf("ظرفیت ۲۵۳ کاربر AmneziaWG پر شده است")
}

func awgClientConfig(s awgState, p awgPeer, endpoint string) string {
	return fmt.Sprintf("[Interface]\nPrivateKey = %s\nAddress = %s/32\nDNS = 1.1.1.1\nMTU = 1280\nJc = 4\nJmin = 35\nJmax = 95\nS1 = 16\nS2 = 16\nS3 = 16\nS4 = 16\nH1 = 1\nH2 = 2\nH3 = 3\nH4 = 4\nHeaderProtectionKey = %s\n\n[Peer]\nPublicKey = %s\nEndpoint = %s:%d\nAllowedIPs = 0.0.0.0/0\nPersistentKeepalive = 25\n", p.PrivateKey, p.Address, s.HPKey, s.PublicKey, endpoint, awgPort)
}

func (a *App) awgAPI(w http.ResponseWriter, r *http.Request) {
	if a.cfg.Mode != "vps" || !a.cfg.Persistent {
		apiError(w, 409, "AmneziaWG فقط روی VPS با Volume دائمی فعال می‌شود")
		return
	}
	a.mutation.Lock()
	defer a.mutation.Unlock()
	s, err := a.loadAWG()
	if err != nil {
		apiError(w, 500, "خواندن دادهٔ AmneziaWG ممکن نشد")
		return
	}
	if r.Method == http.MethodPost && r.URL.Path == "/api/awg/peers" {
		var in struct {
			Name string `json:"name"`
		}
		if readBody(w, r, &in, 1024) != nil || len([]rune(strings.TrimSpace(in.Name))) == 0 || len([]rune(in.Name)) > 64 || strings.ContainsAny(in.Name, "\r\n\x00") {
			apiError(w, 400, "نام کاربر معتبر نیست")
			return
		}
		if s.PrivateKey == "" {
			s.PrivateKey, s.PublicKey, err = awgKey()
			if err != nil {
				apiError(w, 500, "ساخت کلید سرور ممکن نشد")
				return
			}
			var hp string
			hp, _, err = awgKey()
			if err != nil {
				apiError(w, 500, "ساخت کلید ممکن نشد")
				return
			}
			s.HPKey = hp
		}
		address, err := awgAddress(s)
		if err != nil {
			apiError(w, 409, err.Error())
			return
		}
		priv, pub, err := awgKey()
		if err != nil {
			apiError(w, 500, "ساخت کلید ممکن نشد")
			return
		}
		p := awgPeer{ID: randomToken(12), Name: strings.TrimSpace(in.Name), Address: address, PrivateKey: priv, PublicKey: pub}
		s.Peers = append(s.Peers, p)
		if err := a.saveAWG(s); err != nil {
			apiError(w, 500, "ذخیرهٔ کانفیگ ممکن نشد")
			return
		}
		jsonReply(w, 201, map[string]any{"id": p.ID, "name": p.Name, "address": p.Address})
		return
	}
	if strings.HasPrefix(r.URL.Path, "/api/awg/peers/") {
		id := strings.TrimPrefix(r.URL.Path, "/api/awg/peers/")
		for i, p := range s.Peers {
			if p.ID != id {
				continue
			}
			if r.Method == http.MethodGet {
				endpoint, _, _ := publicEndpoint(a.snapshot().Settings.PublicURL)
				if net.ParseIP(endpoint) == nil && !validHostname(endpoint) {
					apiError(w, 409, "دامنهٔ عمومی سرور تنظیم نشده")
					return
				}
				w.Header().Set("Content-Type", "text/plain; charset=utf-8")
				w.Header().Set("Content-Disposition", `attachment; filename="amneziawg.conf"`)
				w.Header().Set("Cache-Control", "no-store")
				_, _ = w.Write([]byte(awgClientConfig(s, p, endpoint)))
				return
			}
			if r.Method == http.MethodDelete {
				s.Peers = append(s.Peers[:i], s.Peers[i+1:]...)
				if err := a.saveAWG(s); err != nil {
					apiError(w, 500, "لغو دسترسی انجام نشد")
					return
				}
				jsonReply(w, 200, map[string]bool{"ok": true})
				return
			}
		}
		apiError(w, 404, "کاربر AmneziaWG یافت نشد")
		return
	}
	if r.Method == http.MethodGet && r.URL.Path == "/api/awg" {
		ready := false
		if st, err := os.Stat(filepath.Join(a.awgDir(), "ready")); err == nil {
			ready = time.Since(st.ModTime()) < 30*time.Second
		}
		peers := make([]map[string]string, 0, len(s.Peers))
		for _, p := range s.Peers {
			peers = append(peers, map[string]string{"id": p.ID, "name": p.Name, "address": p.Address})
		}
		jsonReply(w, 200, map[string]any{"ready": ready, "peers": peers, "port": awgPort})
		return
	}
	apiError(w, 404, "مسیر AmneziaWG یافت نشد")
}
