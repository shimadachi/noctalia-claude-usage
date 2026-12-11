--!nonstrict
-- Shared by every entry: state keys, time helpers and the presentation rules
-- (severity, colors, labels) so the bar and the panel always agree.

local M = {}

-- noctalia.state keys.
M.REPORT = "report" -- the service's normalized usage report
M.REFRESH = "refresh_request" -- any entry sets this (to nowMs) to ask for a fetch

M.PANEL_ID = "adacchi/claude-usage:panel"
-- The Claude mark ships as a one-glyph font rather than an image, so the shell
-- colors it like any other text: palette roles, alpha, the bar's foreground.
local LOGO_CHAR = utf8.char(0xE000)
local LOGO_FONT = "fonts/claude-icons.otf"

-- Where to load the font from: a copy in the plugin's data directory. The shell
-- keeps a font registered by path until it exits, so loading it from the plugin
-- folder breaks once that folder moves (a local copy replaced by a git install):
-- the dead path can win over the new one and the logo draws as an empty box. The
-- data directory is the same for every install and outlives an uninstall.
local function logoFontPath(): string
  local dir = noctalia.pluginDataDir()
  local font = noctalia.readFile(LOGO_FONT)
  if not dir or not font then
    return LOGO_FONT
  end
  local path = `{dir}/claude-icons.otf`
  if noctalia.readFile(path) == font then
    return path
  end
  -- The bar, panel and service load this file at the same time: write aside under
  -- a name unique to this script, then rename, so none of them reads half a font.
  local id = string.gsub(tostring({}), "%W", "")
  local temp = `{path}.{id}`
  if noctalia.writeFile(temp, font) and noctalia.renameFile(temp, path) then
    return path
  end
  noctalia.removeFile(temp)
  return LOGO_FONT
end

local logoFont = noctalia.loadFont(logoFontPath())

-- The Claude mark at `size` px. `props` takes the usual label props (key,
-- color, opacity); an unset color follows the host, like any label.
function M.logo(size: number, props)
  if not logoFont then
    local fallback = { name = "sparkles", size = size }
    for k, v in props or {} do
      fallback[k] = v
    end
    return ui.glyph(fallback)
  end
  local label = { text = LOGO_CHAR, fontFamily = logoFont, fontSize = size, fontWeight = "normal", baseline = "inkCentered" }
  for k, v in props or {} do
    label[k] = v
  end
  return ui.label(label)
end

M.SESSION_SECONDS = 5 * 3600
M.WEEK_SECONDS = 7 * 86400

-- Unix seconds.
function M.now(): number
  return math.floor(noctalia.nowMs() / 1000)
end

-- Days since the Unix epoch for a proleptic Gregorian date.
local function daysFromCivil(y: number, m: number, d: number): number
  if m <= 2 then
    y -= 1
  end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local mp = (m + 9) % 12
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

-- "2026-10-03T20:19:59.911287+00:00" -> Unix seconds, or nil.
function M.parseIso8601(value): number?
  if type(value) == "number" then
    -- Already a timestamp; accept seconds or milliseconds.
    return if value > 1e11 then math.floor(value / 1000) else math.floor(value)
  end
  if type(value) ~= "string" then
    return nil
  end
  local y, mo, d, h, mi, s, rest = value:match("^(%d+)-(%d+)-(%d+)[T ](%d+):(%d+):(%d+)(.*)$")
  if y == nil then
    return nil
  end
  local unix = daysFromCivil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
    + tonumber(h) * 3600
    + tonumber(mi) * 60
    + tonumber(s)
  local sign, oh, om = rest:match("([+-])(%d%d):?(%d%d)$")
  if sign ~= nil then
    local offset = tonumber(oh) * 3600 + tonumber(om) * 60
    unix -= if sign == "+" then offset else -offset
  end
  return unix
end

-- 8040 -> "2h 14m"; 277200 -> "3d 5h"; 30 -> "<1m"
function M.duration(seconds: number): string
  if seconds < 60 then
    return "<1m"
  end
  local minutes = math.floor(seconds / 60)
  local hours = math.floor(minutes / 60)
  local days = math.floor(hours / 24)
  if days > 0 then
    local h = hours % 24
    return if h > 0 then `{days}d {h}h` else `{days}d`
  elseif hours > 0 then
    local m = minutes % 60
    return if m > 0 then `{hours}h {m}m` else `{hours}h`
  end
  return `{minutes}m`
end

-- Has this window rolled over since it was fetched? Then nothing is used yet.
function M.isPastReset(window, now: number): boolean
  return window.resetsAt ~= nil and window.resetsAt <= now
end

-- The percentage to show right now (0 once the window has reset).
function M.usedPercent(window, now: number): number
  if M.isPastReset(window, now) then
    return 0
  end
  return math.max(0, window.percent)
end

function M.percentText(percent: number): string
  return `{math.floor(percent + 0.5)}%`
end

-- "ok" | "warn" | "critical"
function M.severity(percent: number, warn: number, critical: number): string
  if percent >= critical then
    return "critical"
  elseif percent >= warn then
    return "warn"
  end
  return "ok"
end

-- Palette roles only, so every meter follows the active Noctalia theme.
function M.meterColor(severity: string): string
  if severity == "critical" then
    return "error"
  elseif severity == "warn" then
    return "tertiary"
  end
  return "primary"
end

-- Text color for a value: accent only when it needs attention.
function M.textColor(severity: string): string
  return if severity == "ok" then "on_surface" else M.meterColor(severity)
end

function M.windowLabel(window): string
  if window.kind == "session" then
    return noctalia.tr("window.session")
  elseif window.kind == "weekly" then
    return noctalia.tr("window.weekly")
  elseif window.kind == "model" then
    return noctalia.tr(if window.group == "session" then "window.session_model" else "window.weekly_model", {
      model = window.name or "?",
    })
  end
  return window.name or noctalia.tr("window.other")
end

-- Glyph name for a window's row icon; nil for per-model windows, which show
-- the Claude mark instead.
function M.windowGlyph(window): string?
  if window.kind == "session" then
    return "clock"
  elseif window.kind == "weekly" then
    return "calendar-week"
  end
  return nil
end

-- Share of the window's time that has already passed (0-1), or nil when the
-- window's length or reset time is unknown.
function M.elapsedFraction(window, now: number): number?
  if window.period == nil or window.resetsAt == nil or window.resetsAt <= now then
    return nil
  end
  return math.clamp(1 - (window.resetsAt - now) / window.period, 0, 1)
end

function M.findWindow(report, kind: string)
  if type(report) ~= "table" or type(report.windows) ~= "table" then
    return nil
  end
  for _, window in report.windows do
    if window.kind == kind then
      return window
    end
  end
  return nil
end

function M.requestRefresh()
  noctalia.state.set(M.REFRESH, noctalia.nowMs())
end

return M
