# Where BlackHole.c comes from

`BlackHole.c` and `LICENSE` in this folder are BlackHole's own files, unmodified. The
Makefile's `driver` target compiles `BlackHole.c` with `-D` defines only (`DRIVER_DEFINES`),
which give Remote Display Microphone its names and layout (decisions 0013, 0027, 0031).

| | |
|---|---|
| Repository | https://github.com/ExistentialAudio/BlackHole |
| Version | v0.7.3, tag object `06f447c58a6b252fcea55b6d03e2304c1d82aaa9` |
| Commit | `fd80bb03a7e64de91f95698acff67168d28ab195` (2026-12-15, the merge of upstream PR #911) |
| File | `BlackHole/BlackHole.c` at that commit |
| SHA-256 of `BlackHole.c` | `331639aa14a0d6e9ba2e1c95328aa747a1fd14b606b615e653ee3c43e9a4743b` |
| `LICENSE` | GPL-3.0, the repository's `LICENSE`, the same at v0.7.2 and v0.7.3 |
| Imported | 2026-12-26 (decision 0047) |

From v0.7.2 (commit `561d934c77a1fa64987e01ccabe890fed30e181f`, decision 0027), v0.7.3 brings:

- host callbacks (`PropertiesChanged`, `WriteToStorage`) on a serial queue of the driver's
  own, the fix for a deadlock in coreaudiod (upstream issue #910, PR #911);
- a guard for a missing bundle and version in `kAudioObjectPropertyFirmwareVersion`,
  which crashed coreaudiod when unguarded;
- the size written for `kAudioBoxPropertyBoxUID`.

None is described upstream as a security fix. To check the file against upstream:

```sh
curl -sL https://raw.githubusercontent.com/ExistentialAudio/BlackHole/fd80bb03a7e64de91f95698acff67168d28ab195/BlackHole/BlackHole.c | shasum -a 256
```
