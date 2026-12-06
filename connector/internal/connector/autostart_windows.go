//go:build windows

package connector

import (
	"errors"

	"golang.org/x/sys/windows/registry"
)

const runKey = `Software\Microsoft\Windows\CurrentVersion\Run`

type registryAutostart struct{ exe string }

// Set adds or removes the current user's Run entry. Compiled for Windows only; not yet
// run on a real Windows machine (see docs/developer/connector.md).
func (a registryAutostart) Set(enabled bool) error {
	k, _, err := registry.CreateKey(registry.CURRENT_USER, runKey, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	if !enabled {
		err := k.DeleteValue(AutostartLabel)
		if err != nil && !errors.Is(err, registry.ErrNotExist) {
			return err
		}
		return nil
	}
	return k.SetStringValue(AutostartLabel, `"`+a.exe+`" `+BackgroundFlag)
}

// PlatformAutostart returns the login item for this operating system.
func PlatformAutostart(exe string) Autostart {
	return registryAutostart{exe: exe}
}
