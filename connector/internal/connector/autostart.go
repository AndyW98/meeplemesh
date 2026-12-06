package connector

import (
	"errors"
	"fmt"
	"html"
	"os"
	"path/filepath"
	"strings"
)

// Autostart turns "start the Connector when I log in" on or off. It is off by default and
// only changed from the settings page.
type Autostart interface {
	Set(enabled bool) error
}

type noAutostart struct{}

func (noAutostart) Set(bool) error { return errors.New("not supported") }

// AutostartLabel names the login item on every platform.
const AutostartLabel = "MeepleMesh Connector"

// BackgroundFlag is passed by the login item: no browser window unless setup is needed.
const BackgroundFlag = "--background"

// FileAutostart writes a login item file: an XDG autostart .desktop entry (Linux and other
// Unix desktops) or a launchd agent plist (macOS). Windows uses the registry instead
// (autostart_windows.go).
type FileAutostart struct {
	Path    string // file to create or remove
	Content string
}

// Set writes or removes the file.
func (a FileAutostart) Set(enabled bool) error {
	if !enabled {
		err := os.Remove(a.Path)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(a.Path), 0o700); err != nil {
		return err
	}
	return os.WriteFile(a.Path, []byte(a.Content), 0o600)
}

// desktopQuote quotes an Exec argument for a .desktop file (freedesktop Desktop Entry spec).
func desktopQuote(arg string) string {
	r := strings.NewReplacer(`\`, `\\\\`, `"`, `\"`, "`", "\\`", "$", `\$`, "%", "%%")
	return `"` + r.Replace(arg) + `"`
}

// XDGAutostart returns the Linux login item for exe in configDir (usually ~/.config).
func XDGAutostart(configDir, exe string) FileAutostart {
	content := fmt.Sprintf("[Desktop Entry]\nType=Application\nName=%s\nComment=Keeps AI provider keys outside Tabletop Simulator\nExec=%s %s\nTerminal=false\nX-GNOME-Autostart-enabled=true\n",
		AutostartLabel, desktopQuote(exe), BackgroundFlag)
	return FileAutostart{Path: filepath.Join(configDir, "autostart", "meeplemesh-connector.desktop"), Content: content}
}

// LaunchAgent returns the macOS login item for exe in home.
func LaunchAgent(home, exe string) FileAutostart {
	content := `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.meeplemesh.connector</string>
  <key>ProgramArguments</key>
  <array><string>` + html.EscapeString(exe) + `</string><string>` + BackgroundFlag + `</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
`
	return FileAutostart{Path: filepath.Join(home, "Library", "LaunchAgents", "com.meeplemesh.connector.plist"), Content: content}
}
