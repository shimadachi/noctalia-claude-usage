# CPU Boost

A control center tile for [Noctalia](https://docs.noctalia.dev) v5 that switches CPU frequency boost on and off
through `/sys/devices/system/cpu/cpufreq/boost`.

## Plugin

| Field | Value |
| --- | --- |
| ID | `adacchi/cpu-boost` |
| Entries | Shortcut: `toggle` |

## Requirements

- A cpufreq driver that provides `/sys/devices/system/cpu/cpufreq/boost`, such as `acpi-cpufreq` or `amd-pstate`.
  `intel_pstate` uses a different file and is not supported; the tile is greyed out there.
- `pkexec` (part of polkit).
- The helper, installed once as root from this directory:

  ```sh
  sudo sh system/install.sh
  ```

  Run it again after changing anything in `system/`. `sudo sh system/install.sh --uninstall` removes it.

## Usage

Add this repository as a plugin source and enable the plugin:

```sh
noctalia msg plugins source add adacchi git https://github.com/shimadachi/noctalia-claude-usage
noctalia msg plugins enable adacchi/cpu-boost
```

To run it from a local checkout instead, add the repository root as a `path` source:

```sh
noctalia msg plugins source add adacchi path ~/Projects/noctalia_plugins
```

Then add the `toggle` shortcut in **Settings → Control Center**. The Home tab shows at most six shortcuts, so remove
one if all six are taken. Click the tile to switch boost.

The helper also works on its own, for example from a keybind:

```sh
cpu-boost status   # prints "on" or "off"
cpu-boost on
cpu-boost off
```

## Privileges

Reading the state needs no privileges. Only the write runs as root, and it is limited as follows:

| Piece | Limit |
| --- | --- |
| `/usr/local/bin/cpu-boost` | Root-owned. Writes only `0` or `1`, only to the fixed boost path. Any argument other than `status`, `on` or `off` is rejected. |
| polkit action `local.cpu-boost.set` | Applies to that one program. No password in the active local session; SSH and inactive sessions need an administrator password. |
| Plugin directory | User-writable, so the tile never runs anything from it as root. |

To require a password in the local session too, change `allow_active` to `auth_admin_keep` in
`system/local.cpu-boost.policy` and run the installer again.

## Notes

- The kernel resets boost at reboot; the plugin does not restore your last choice.
- Other tools, such as TLP, may change the same setting. While the control center is open, the tile rereads the
  value every second.
