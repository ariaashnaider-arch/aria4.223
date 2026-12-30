package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestAWGConfigAndPrivateAPI(t *testing.T) {
	a := &App{cfg: Config{Mode: "vps", Persistent: true, DataDir: t.TempDir()}}
	serverPriv, serverPub, err := awgKey()
	if err != nil {
		t.Fatal(err)
	}
	clientPriv, clientPub, err := awgKey()
	if err != nil {
		t.Fatal(err)
	}
	hp, _, err := awgKey()
	if err != nil {
		t.Fatal(err)
	}
	p := awgPeer{ID: "test", Name: "test user", Address: "10.77.0.2", PrivateKey: clientPriv, PublicKey: clientPub}
	s := awgState{PrivateKey: serverPriv, PublicKey: serverPub, HPKey: hp, Peers: []awgPeer{p}}
	if err := a.saveAWG(s); err != nil {
		t.Fatal(err)
	}
	loaded, err := a.loadAWG()
	if err != nil || len(loaded.Peers) != 1 {
		t.Fatalf("load: %v, %#v", err, loaded)
	}
	conf, err := os.ReadFile(filepath.Join(a.awgDir(), "server.conf"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(conf), "PublicKey = "+clientPub) || strings.Contains(string(conf), clientPriv) {
		t.Fatal("server config exposed client private key or omitted peer")
	}
	client := awgClientConfig(s, p, "vpn.example")
	if !strings.Contains(client, "Endpoint = vpn.example:585") || !strings.Contains(client, "HeaderProtectionKey = "+hp) {
		t.Fatal("client missing endpoint or header key")
	}
	w := httptest.NewRecorder()
	a.awgAPI(w, httptest.NewRequest(http.MethodGet, "/api/awg", nil))
	var response map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(w.Body.String(), clientPriv) || strings.Contains(w.Body.String(), serverPriv) || strings.Contains(w.Body.String(), hp) {
		t.Fatal("list API leaked credentials")
	}
	if w.Code != http.StatusOK {
		t.Fatalf("list: %d", w.Code)
	}
}
