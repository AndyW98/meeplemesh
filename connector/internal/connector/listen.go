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
	"strings"
	"syscall"
	"time"
)

// DefaultPort is the Connector's documented default. When it is busy the Connector uses
// the next candidate. TTS probes the same list (sdk/connector/client.lua).
const DefaultPort = 47326

// CandidatePorts are tried in order. Keep in sync with sdk/connector/client.lua.
var CandidatePorts = []int{47326, 47327, 47328, 47329}

// ListenLoopback listens on 127.0.0.1 only, trying each port in turn. The bind address is
// not configurable: the Connector is never reachable from other computers. When no port
// can be used, the error names each port and why (#105), so the window says what to fix.
func ListenLoopback(ports []int) (net.Listener, int, error) {
	var reasons []string
	for _, p := range ports {
		if p <= 0 || p > 65535 {
			continue
		}
		l, err := net.Listen("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(p)))
		if err == nil {
			return l, p, nil
		}
		reasons = append(reasons, fmt.Sprintf("%d: %s", p, BindReason(err)))
	}
	if len(reasons) == 0 {
		return nil, 0, errors.New("no port to try")
	}
	return nil, 0, fmt.Errorf("no port could be used (%s)", strings.Join(reasons, "; "))
}

// BindReason says in plain words why a port could not be used. On Windows, "access
// denied" for a free port often means it is in a range the system reserved (for example
// for Hyper-V); `netsh interface ipv4 show excludedportrange protocol=tcp` lists them.
func BindReason(err error) string {
	text := strings.ToLower(err.Error())
	switch {
	case errors.Is(err, syscall.EADDRINUSE) || strings.Contains(text, "address already in use") ||
		strings.Contains(text, "only one usage of each socket address"):
		return "in use by another program"
	case errors.Is(err, syscall.EACCES) || strings.Contains(text, "forbidden by its access permissions") ||
		strings.Contains(text, "permission denied"):
		return "access denied (on Windows, possibly a reserved port range)"
	default:
		return err.Error()
	}
}

// BindHelp is printed after a failed start: what the host can do next.
func BindHelp(ports []int) string {
	return "Tabletop Simulator looks for the Connector on ports " + portList(ports) + ".\n" +
		"Close the program using one of them, or on Windows check reserved ranges with:\n" +
		"  netsh interface ipv4 show excludedportrange protocol=tcp\n" +
		"(--port <number> starts on another port, but Tabletop Simulator only searches the ports above.)"
}

func portList(ports []int) string {
	parts := make([]string, 0, len(ports))
	for _, p := range ports {
		parts = append(parts, strconv.Itoa(p))
	}
	return strings.Join(parts, ", ")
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
