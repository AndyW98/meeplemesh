//go:build !windows

package connector

import (
	"os"
	"path/filepath"
	"runtime"
)

// PlatformAutostart returns the login item for this operating system.
func PlatformAutostart(exe string) Autostart {
	home, err := os.UserHomeDir()
	if err != nil {
		return noAutostart{}
	}
	if runtime.GOOS == "darwin" {
		return LaunchAgent(home, exe)
	}
	config := os.Getenv("XDG_CONFIG_HOME")
	if config == "" || !filepath.IsAbs(config) {
		config = filepath.Join(home, ".config")
	}
	return XDGAutostart(config, exe)
}
