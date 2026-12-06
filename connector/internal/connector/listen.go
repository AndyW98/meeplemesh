package connector

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os/exec"
	"runtime"
	"strconv"
	"time"
)

// DefaultPort is the Connector's documented default. When it is busy the Connector uses
// the next candidate. TTS probes the same list (sdk/connector/client.lua).
const DefaultPort = 47326

// CandidatePorts are tried in order. Keep in sync with sdk/connector/client.lua.
var CandidatePorts = []int{47326, 47327, 47328, 47329}

// ListenLoopback listens on 127.0.0.1 only, trying each port in turn. The bind address is
// not configurable: the Connector is never reachable from other computers.
func ListenLoopback(ports []int) (net.Listener, int, error) {
	var lastErr error
	for _, p := range ports {
		if p <= 0 || p > 65535 {
			continue
		}
		l, err := net.Listen("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(p)))
		if err == nil {
			return l, p, nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = errors.New("no port to try")
	}
	return nil, 0, fmt.Errorf("all ports %v are busy: %w", ports, lastErr)
}

// FindRunning looks for a Connector already listening on one of the ports and returns its
// status (used to avoid starting twice).
func FindRunning(ports []int, timeout time.Duration) (int, *Status) {
	client := &http.Client{Timeout: timeout}
	for _, p := range ports {
		ctx, cancel := context.WithTimeout(context.Background(), timeout)
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, "http://127.0.0.1:"+strconv.Itoa(p)+"/meeplemesh/status", nil)
		resp, err := client.Do(req)
		if err == nil {
			data, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
			resp.Body.Close()
			var st Status
			if resp.StatusCode == 200 && json.Unmarshal(data, &st) == nil && st.App == AppName {
				cancel()
				return p, &st
			}
		}
		cancel()
	}
	return 0, nil
}

// OpenBrowser opens url in the default browser. Replaced in tests.
var OpenBrowser = func(url string) error {
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "windows":
		cmd = exec.Command("rundll32", "url.dll,FileProtocolHandler", url)
	case "darwin":
		cmd = exec.Command("open", url)
	default:
		cmd = exec.Command("xdg-open", url)
	}
	return cmd.Start()
}
