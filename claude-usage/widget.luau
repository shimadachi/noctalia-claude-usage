--!nonstrict
-- Claude Usage bar capsule: a glyph and the session / weekly percentages.
--
-- Presentation only: it draws the report the service publishes and never
-- fetches. Left click opens the panel; right click asks the service for a
-- refresh (bound in plugin.toml, so users can rebind it).

local common = require("./lib/common.luau")

local ICON_SIZE = 16

local report = noctalia.state.get(common.REPORT)

local function config(key: string, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

local function thresholds(): (number, number)
  return tonumber(config("warn_percent", 75)) or 75, tonumber(config("critical_percent", 90)) or 90
end

-- The windows the capsule shows, per the widget's "display" setting.
local function shownWindows(now: number): { any }
  local display = config("display", "both")
  local session = common.findWindow(report, "session")
  local weekly = common.findWindow(report, "weekly")
  if display == "session" then
    return { session or weekly }
  elseif display == "weekly" then
    return { weekly or session }
  elseif display == "highest" then
    local best = nil
    for _, window in (type(report) == "table" and report.windows or {}) do
      if best == nil or common.usedPercent(window, now) > common.usedPercent(best, now) then
        best = window
      end
    end
    return { best }
  end
  local both = {}
  if session then
    table.insert(both, session)
  end
  if weekly then
    table.insert(both, weekly)
  end
  return both
end

local function tooltipRows(now: number): { any }
  local rows = {}
  if type(report) ~= "table" then
    return { { key = noctalia.tr("title"), value = noctalia.tr("status.loading") } }
  end
  for _, window in report.windows or {} do
    local value = common.percentText(common.usedPercent(window, now))
    if window.resetsAt and window.resetsAt > now then
      value ..= ` · {noctalia.tr("tooltip.resets_in", { duration = common.duration(window.resetsAt - now) })}`
    end
    table.insert(rows, { key = common.windowLabel(window), value = value })
  end
  if report.extra then
    local extra = report.extra
    table.insert(rows, {
      key = noctalia.tr("extra.title"),
      value = if extra.limit then noctalia.tr("extra.of", { used = extra.used, limit = extra.limit }) else extra.used,
    })
  end
  if report.error then
    table.insert(rows, { key = noctalia.tr("tooltip.status"), value = noctalia.tr(`error.{report.error}.title`) })
  elseif #rows == 0 then
    table.insert(rows, { key = noctalia.tr("title"), value = noctalia.tr("status.loading") })
  end
  return rows
end

local function render()
  local vertical = barWidget.isVertical()
  local now = common.now()
  local warn, critical = thresholds()
  local colorize = config("colorize", true) ~= false
  local failing = type(report) == "table" and report.error ~= nil
  local nodes = {}

  local windows = shownWindows(now)
  -- The glyph takes the color of the most pressing value shown.
  local worst = "ok"
  for _, window in windows do
    local severity = common.severity(common.usedPercent(window, now), warn, critical)
    if severity == "critical" or (severity == "warn" and worst == "ok") then
      worst = severity
    end
  end

  if config("show_icon", true) ~= false or #windows == 0 then
    -- Unset color = the widget's own foreground, like the icons beside it.
    table.insert(nodes, common.logo(ICON_SIZE, {
      key = "icon",
      color = if colorize and worst ~= "ok" then common.meterColor(worst) else nil,
      opacity = if failing then 0.6 else 1,
    }))
  end

  for index, window in windows do
    if index > 1 and not vertical then
      table.insert(nodes, ui.label({ key = `sep-{index}`, text = "·", color = "on_surface_variant" }))
    end
    local percent = common.usedPercent(window, now)
    local severity = common.severity(percent, warn, critical)
    table.insert(nodes, ui.label({
      key = `value-{window.id}`,
      -- A side bar is narrow: drop the percent sign there.
      text = if vertical then tostring(math.floor(percent + 0.5)) else common.percentText(percent),
      -- Unset color = the widget's own foreground, like built-in widgets.
      color = if colorize and severity ~= "ok" then common.meterColor(severity) else nil,
      -- Unset weight = the bar's configured font weight.
      fontWeight = if severity == "ok" then nil else "bold",
      opacity = if failing then 0.7 else 1,
    }))
  end

  if #windows == 0 and failing then
    table.insert(nodes, ui.glyph({ key = "alert", name = "alert-triangle", size = ICON_SIZE - 2, color = "error" }))
  elseif #windows == 0 then
    table.insert(nodes, ui.label({ key = "pending", text = "…", color = "on_surface_variant" }))
  end

  local container = if vertical then ui.column else ui.row
  barWidget.render(container({ gap = if vertical then 2 else 5, align = "center" }, nodes))
  barWidget.setTooltip(tooltipRows(now))
end

noctalia.state.watch(common.REPORT, function(value)
  report = value
  render()
end)

-- Windows reset on their own between fetches; a slow tick keeps that honest.
noctalia.setUpdateInterval(30000)

function update()
  render()
end

function onClick()
  noctalia.togglePanel(common.PANEL_ID)
end

render()
