// Command meeplemesh-connector is the MeepleMesh Connector: a small program that keeps AI
// provider API keys outside Tabletop Simulator and adds them to requests from the game.
// See connector/README.md and docs/developer/connector.md.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"time"

	"github.com/andyw98/meeplemesh/connector/internal/connector"
)

// version is set by the release build (-ldflags "-X main.version=1.2.3").
var version = "0.0.0-dev"

func main() {
	os.Exit(run())
}

func dataDir() (string, error) {
	base, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(base, "MeepleMesh Connector"), nil
}

func run() int {
	port := flag.Int("port", 0, "listen on this port only (default: try 47326 to 47329)")
	noBrowser := flag.Bool("no-browser", false, "do not open the settings page in the browser")
	background := flag.Bool("background", false, "started at login: open the browser only if no key is set")
	dir := flag.String("data-dir", "", "folder for settings and usage (default: the user config folder)")
	keyStore := flag.String("key-store", "auto", "where keys are kept: auto, os or file")
	showVersion := flag.Bool("version", false, "print the version and exit")
	flag.Parse()
	if *showVersion {
		fmt.Println("meeplemesh-connector", version)
		fmt.Println("Third-party licence notices: THIRD_PARTY_NOTICES.txt, next to this program in its release download.")
		return 0
	}

	ports := connector.CandidatePorts
	if *port != 0 {
		ports = []int{*port}
	}

	// Already running? Show its settings page instead of starting twice.
	if p, st := connector.FindRunning(ports, 700*time.Millisecond); st != nil {
		fmt.Printf("The MeepleMesh Connector is already running (port %d).\n", p)
		if !*noBrowser && !*background {
			_ = connector.OpenBrowser(st.SettingsURL)
			fmt.Println("Opened its settings page:", st.SettingsURL)
			fmt.Println("To change settings, use the settings code shown in that Connector's window.")
		}
		return 0
	}

	if *dir == "" {
		d, err := dataDir()
		if err != nil {
			fmt.Fprintln(os.Stderr, "Cannot find your user settings folder:", err)
			return 1
		}
		*dir = d
	}
	if err := os.MkdirAll(*dir, 0o700); err != nil {
		fmt.Fprintln(os.Stderr, "Cannot create the settings folder:", err)
		return 1
	}

	red := connector.NewRedactor()
	logger := connector.NewLog(os.Stdout, red)
	settings, err := connector.OpenSettings(*dir)
	if err != nil {
		logger.Printf("%v", err)
	}
	keys, note, err := connector.OpenKeyStore(*dir, *keyStore)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	exe, _ := os.Executable()
	srv := connector.NewServer(connector.Options{
		Version: version, Settings: settings, Keys: keys, KeyStoreNote: note,
		Usage: connector.OpenUsage(*dir, nil), Log: logger, Redactor: red,
		Autostart: connector.PlatformAutostart(exe), DataDir: *dir,
		Presence: os.Stdout, // the settings code is shown only in this window (SA-3)
	})

	listener, p, err := connector.ListenLoopback(ports)
	if err != nil {
		fmt.Fprintln(os.Stderr, "The MeepleMesh Connector could not start:", err)
		fmt.Fprintln(os.Stderr, connector.BindHelp(connector.CandidatePorts))
		return 1
	}
	srv.SetPort(p)
	// The upstream timeout can change while running, so allow the largest one plus a margin.
	httpServer := &http.Server{
		Handler:           srv.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       60 * time.Second,
		WriteTimeout:      (connector.MaxTimeoutSeconds + 30) * time.Second,
		IdleTimeout:       90 * time.Second,
	}

	fmt.Println("==============================================================")
	fmt.Println(" MeepleMesh Connector", version, "is running.")
	fmt.Println(" Keep this window open while you play. Close it to stop.")
	fmt.Println(" Settings page:", srv.SettingsURL())
	fmt.Println(" Tabletop Simulator connects to http://127.0.0.1:" + fmt.Sprint(p) + "/v1")
	srv.PrintPresenceCode()
	fmt.Println("==============================================================")
	logger.Printf("listening on 127.0.0.1:%d, key store: %s", p, keys.Kind())

	st := srv.StatusSnapshot()
	anyKey := false
	for _, pr := range st.Providers {
		anyKey = anyKey || pr.KeyConfigured
	}
	if !*noBrowser && (!*background || !anyKey) {
		if err := connector.OpenBrowser(srv.SettingsURL()); err != nil {
			fmt.Println(" Open this address in your browser:", srv.SettingsURL())
		}
	}

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt)
	go func() {
		<-stop
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = httpServer.Shutdown(ctx)
	}()
	if err := httpServer.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
		logger.Printf("server stopped: %v", err)
		return 1
	}
	return 0
}
