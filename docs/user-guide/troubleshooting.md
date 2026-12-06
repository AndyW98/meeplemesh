# Troubleshooting

!!! warning "Planned"
    Entries will be added as features ship and are tested in game.

| Symptom | Likely cause | Status |
|---|---|---|
| Seat never answers | Provider endpoint unreachable or key missing | planned |
| Script fails to load | Bundle too large or wrong version for the save | planned |
| Chat says "This save was made by a newer MeepleMesh version" | The save came from a newer MeepleMesh. Your settings are kept safe but not used. Update MeepleMesh to use them. | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "The saved MeepleMesh settings could not be read" | The saved settings were damaged. MeepleMesh started with default settings. Set them up again and save. | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "Some settings were not saved because they look like an API key" | A setting (for example a model name) contained something shaped like a key, or the key itself. Keys are never saved. Check that no key was pasted into another field, and re-enter the key after loading. | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "Settings could not be saved" | Saving failed. Your previous save is kept. | implemented, mocked tests only (not yet checked in TTS) |

Never paste API keys into issues or logs. For development problems see
[Building](../developer/building.md).
