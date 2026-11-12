--!nonstrict
-- Claude Usage panel: one card per usage window (5-hour session, weekly,
-- per-model), extra-usage credits, and what to do when something is wrong.
--
-- Presentation only; refreshes are requested from the service through shared
-- state. Colors are palette roles throughout, so the panel follows the theme.

local common = require("./lib/common.luau")

-- Opening the panel fetches anything older than this, in the background.
local OPEN_FRESHNESS = 120

local CARD_FILL = "surface_container"
local TRACK = "on_surface/0.10"

local report = noctalia.state.get(common.REPORT)
local isOpen = false

local function config(key: string, fallback: number): number
  return tonumber(noctalia.getConfig(key)) or fallback
end

-- Text follows the shell's own scale: 16 bold for the title, the default size
-- (14) for card text with bold headers, and 13 for secondary lines. No family
-- is set anywhere, so labels use the shell font.
local function caption(text: string, extra)
  local props = { text = text, fontSize = 13, color = "on_surface_variant" }
  for k, v in extra or {} do
    props[k] = v
  end
  return ui.label(props)
end

local function ghostButton(glyph: string, tooltip: string, onClick)
  return ui.button({ glyph = glyph, variant = "ghost", controlSize = "sm", tooltip = tooltip, onClick = onClick })
end

-- "2m ago" style age for the header.
local function ago(seconds: number): string
  if seconds < 60 then
    return noctalia.tr("panel.just_now")
  end
  return noctalia.tr("panel.ago", { duration = common.duration(seconds) })
end

local function subtitle(now: number): string
  if type(report) ~= "table" then
    return noctalia.tr("status.loading")
  end
  local parts = {}
  if report.plan then
    table.insert(parts, report.plan)
  end
  if report.busy then
    table.insert(parts, noctalia.tr("status.refreshing"))
  elseif report.fetchedAt then
    table.insert(parts, noctalia.tr("panel.updated", { ago = ago(now - report.fetchedAt) }))
  elseif report.status == "loading" then
    table.insert(parts, noctalia.tr("status.loading"))
  end
  return table.concat(parts, " · ")
end

local function header(now: number)
  local busy = type(report) == "table" and report.busy == true
  return ui.row({ gap = 10, align = "center" }, {
    ui.row({ width = 36, height = 36, radius = 10, fill = "primary/0.15", align = "center", justify = "center" }, {
      common.logo(20, { color = "primary" }),
    }),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = noctalia.tr("title"), fontSize = 16, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
      caption(subtitle(now), { maxLines = 1 }),
    }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      enabled = not busy,
      tooltip = noctalia.tr("panel.refresh"),
      onClick = common.requestRefresh,
    }),
    ghostButton("x", noctalia.tr("panel.close"), function()
      panel.close()
    end),
  })
end

-- What failed and how to fix it. With older numbers still below, it reads as
-- a note on their freshness rather than an empty state.
local function errorBanner()
  local code = report.error
  local tint = if code == "rate_limited" or code == "offline" then "tertiary" else "error"
  return ui.row({ key = "error", gap = 10, align = "center", padding = 10, radius = 12, fill = `{tint}/0.12` }, {
    ui.glyph({ name = "alert-triangle", size = 18, color = tint }),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({
        text = noctalia.tr(`error.{code}.title`),
        fontWeight = "bold",
        color = "on_surface",
      }),
      caption(noctalia.tr(`error.{code}.body`), { maxLines = 3 }),
    }),
  })
end

-- A meter with the share of the window's time that has passed marked on it:
-- a fill running ahead of the mark is burning faster than the window allows.
local function windowCard(window, now: number, warn: number, critical: number, dimmed: boolean)
  local percent = common.usedPercent(window, now)
  local severity = common.severity(percent, warn, critical)
  -- The pace marker is optional (the "show_pace_marker" setting).
  local elapsed = if noctalia.getConfig("show_pace_marker") ~= false then common.elapsedFraction(window, now) else nil

  local resets = nil
  local resetClock = nil
  if common.isPastReset(window, now) then
    resets = noctalia.tr("panel.has_reset")
  elseif window.resetsAt then
    local left = window.resetsAt - now
    resets = noctalia.tr("panel.resets_in", { duration = common.duration(left) })
    -- Within a day the time is enough; further out, name the weekday.
    resetClock = noctalia.formatTime(if left < 86400 then "%H:%M" else "%a %H:%M", window.resetsAt)
  end

  return ui.column({ key = window.id, gap = 8, padding = 12, radius = 12, fill = CARD_FILL, opacity = if dimmed then 0.7 else 1 }, {
    ui.row({ align = "center", gap = 8 }, {
      if common.windowGlyph(window)
        then ui.glyph({ name = common.windowGlyph(window), size = 16, color = "on_surface_variant" })
        else common.logo(16, { color = "on_surface_variant" }),
      ui.label({
        text = common.windowLabel(window),
        fontWeight = "bold",
        color = "on_surface",
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.label({
        text = common.percentText(percent),
        fontWeight = "bold",
        color = common.textColor(severity),
      }),
    }),
    ui.column({
      -- Room for the marker, which overhangs the track slightly.
      paddingV = 2,
      tooltip = if elapsed
        then noctalia.tr("panel.elapsed_tooltip", { percent = math.floor(elapsed * 100 + 0.5) })
        else nil,
    }, {
      ui.progress({
        progress = math.clamp(percent / 100, 0, 1),
        height = 8,
        radius = 4,
        fill = common.meterColor(severity),
        track = TRACK,
        marker = elapsed,
        markerColor = "on_surface/0.7",
      }),
    }),
    ui.row({ align = "center", gap = 8 }, {
      caption(resets or noctalia.tr("panel.no_reset"), { flexGrow = 1, maxLines = 1 }),
      if resetClock then caption(resetClock, { maxLines = 1 }) else nil,
    }),
  })
end

local function extraCard(extra, warn: number, critical: number)
  local value = if extra.limit then noctalia.tr("extra.of", { used = extra.used, limit = extra.limit }) else extra.used
  local children = {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "coin", size = 16, color = "on_surface_variant" }),
      ui.label({
        text = noctalia.tr("extra.title"),
        fontWeight = "bold",
        color = "on_surface",
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.label({ text = value, color = "on_surface" }),
    }),
  }
  if type(extra.percent) == "number" then
    table.insert(children, ui.progress({
      progress = math.clamp(extra.percent / 100, 0, 1),
      height = 8,
      radius = 4,
      fill = common.meterColor(common.severity(extra.percent, warn, critical)),
      track = TRACK,
    }))
  end
  return ui.column({ key = "extra", gap = 8, padding = 12, radius = 12, fill = CARD_FILL }, children)
end

-- Nothing to show yet: first fetch still running, or it failed outright.
local function emptyState()
  return ui.column({ key = "empty", gap = 8, padding = 20, radius = 12, fill = CARD_FILL, align = "center" }, {
    ui.glyph({ name = "hourglass", size = 24, color = "on_surface_variant" }),
    caption(noctalia.tr("status.loading"), { textAlign = "center" }),
  })
end

local function render()
  local now = common.now()
  local warn, critical = config("warn_percent", 75), config("critical_percent", 90)
  local children = { header(now) }

  local hasReport = type(report) == "table"
  local windows = hasReport and report.windows or {}
  local failing = hasReport and report.error ~= nil

  if failing then
    table.insert(children, errorBanner())
  end

  if #windows > 0 then
    for _, window in windows do
      table.insert(children, windowCard(window, now, warn, critical, failing))
    end
    if report.extra then
      table.insert(children, extraCard(report.extra, warn, critical))
    end
  elseif not failing then
    table.insert(children, emptyState())
  end

  panel.render(ui.column({ gap = 12 }, children))
end

noctalia.state.watch(common.REPORT, function(value)
  report = value
  -- Also while closed: the host keeps the last tree and opens the panel at its
  -- height, so a current tree means one clean open animation, not a resize.
  render()
end)

-- Countdowns move by the minute; ticks only run while the panel is open.
noctalia.setUpdateInterval(30000)

function update()
  if isOpen then
    render()
  end
end

function onOpen(_context)
  isOpen = true
  report = noctalia.state.get(common.REPORT)
  render()
  local fetchedAt = type(report) == "table" and report.fetchedAt or nil
  if fetchedAt == nil or common.now() - fetchedAt > OPEN_FRESHNESS then
    common.requestRefresh()
  end
end

function onClose()
  isOpen = false
end
