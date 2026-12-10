--!nonstrict
-- Control-center tile for CPU frequency boost.
--
-- The state is a plain unprivileged sysfs read. Switching it goes through the
-- root-owned helper that system/install.sh puts in /usr/local/bin. Nothing in this
-- plugin directory is ever run as root by the tile, because it is user-writable.

local BOOST = "/sys/devices/system/cpu/cpufreq/boost"
local HELPER = "/usr/local/bin/cpu-boost"

-- The default of 5 s would kill a polkit password prompt. The shipped policy does not
-- prompt in an active local session, but the admin can tighten it.
local TIMEOUT_MS = 60000

local tr = noctalia.tr
local busy = false

-- true or false, or nil when the cpufreq driver has no boost switch.
local function readBoost(): boolean?
  local raw = noctalia.readFile(BOOST)
  if raw == nil then
    return nil
  end
  return noctalia.string.trim(raw) == "1"
end

local function render()
  local on = readBoost()
  shortcut.setLabel(tr(if on == nil then "tile.unavailable" else "tile.label"))
  shortcut.setIcon("rocket", "rocket-off")
  shortcut.setActive(on == true)
  shortcut.setEnabled(on ~= nil and not busy)
end

-- Ticks only while the control center is open, so the tile also follows changes made
-- by other tools (TLP, power-profiles-daemon, a terminal).
function update()
  render()
end

function onClick()
  local on = readBoost()
  if busy or on == nil then
    return
  end

  if not noctalia.fileExists(HELPER) then
    local installer = (noctalia.pluginDir() or ".") .. "/system/install.sh"
    noctalia.notifyError(tr("error.not_installed"), `sudo sh "{installer}"`)
    return
  end

  busy = noctalia.runAsync({ HELPER, if on then "off" else "on" }, function(result)
    busy = false
    if result.exitCode ~= 0 then
      noctalia.notifyError(tr("error.failed"), noctalia.string.trim(result.stderr))
    end
    render()
  end, TIMEOUT_MS)
  render()
end
