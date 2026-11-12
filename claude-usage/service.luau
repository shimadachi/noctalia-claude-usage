--!nonstrict
-- Claude Usage poller: the only entry that reads credentials or talks to the
-- network. It publishes one plain report through noctalia.state:
--
--   {
--     status    = "loading" | "ok" | "error",
--     error     = nil | "no_credentials" | "expired" | "unauthorized"
--                     | "rate_limited" | "offline" | "bad_response",
--     busy      = bool,              -- a fetch is in flight
--     plan      = "Max 20x" | nil,
--     fetchedAt = unix seconds | nil -- when `windows` was last fetched
--     windows   = { { id, kind, group, name?, percent, resetsAt?, period? } },
--     extra     = { used, limit?, percent? } | nil   -- formatted strings
--   }
--
-- Credentials: the OAuth session Claude Code keeps in
-- <config dir>/.credentials.json, read-only. The plugin never refreshes or
-- rewrites the token itself (refresh tokens rotate; spending one here could
-- sign Claude Code out). When the access token has expired or is rejected,
-- Claude Code renews it: we run
--   claude -p /status --no-session-persistence
-- which starts the CLI's sign-in check (renewing and saving the session),
-- makes no model call and keeps no transcript, then read the file again.
-- With "auto_renew" off or no `claude` to run, the last known numbers stay on
-- screen until Claude Code is next used.
--
-- Network: GET https://api.anthropic.com/api/oauth/usage, the endpoint behind
-- Claude Code's /usage. It is undocumented, so every field is optional.
-- The last good report is cached in the plugin data dir (no token in it).

local common = require("./lib/common.luau")

local USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
local TICK_MS = 30000
local RETRY_SECONDS = 60 -- after a local or network failure
local BACKOFF_MIN = 5 * 60 -- after HTTP 429, doubling up to BACKOFF_MAX
local BACKOFF_MAX = 30 * 60
local MANUAL_SPACING = 10 -- manual refreshes closer together than this are dropped
local RENEW_SPACING = 10 * 60 -- Claude Code is asked to renew at most this often
local RENEW_ARGS = { "-p", "/status", "--no-session-persistence" }
-- The shell's PATH often lacks the per-user dirs Claude Code installs into.
local CLAUDE_FALLBACKS = { "~/.local/bin/claude", "~/.claude/local/claude" }

local PLAN_NAMES = { pro = "Pro", max = "Max", team = "Team", enterprise = "Enterprise", free = "Free" }

local report = { status = "loading", busy = false, windows = {} }
local busy = false
local nextAt = 0 -- earliest time of the next automatic fetch
local lastAttemptAt = 0
local backoff = BACKOFF_MIN
local lastRenewAt = 0

local function publish()
  report.busy = busy
  noctalia.state.set(common.REPORT, report)
end

-- ── Cache ───────────────────────────────────────────────────────────────────

local function cachePath(): string?
  local dir = noctalia.pluginDataDir()
  return if dir then `{dir}/report.json` else nil
end

local function saveCache()
  local path = cachePath()
  if path == nil then
    return
  end
  local encoded = noctalia.json.encode({
    plan = report.plan,
    fetchedAt = report.fetchedAt,
    windows = report.windows,
    extra = report.extra,
  })
  if encoded then
    noctalia.writeFile(path, encoded)
  end
end

local function loadCache()
  local path = cachePath()
  if path == nil or not noctalia.fileExists(path) then
    return
  end
  local raw = noctalia.readFile(path)
  local cached = raw and noctalia.json.decode(raw) or nil
  if type(cached) == "table" and type(cached.windows) == "table" and type(cached.fetchedAt) == "number" then
    report.plan = if type(cached.plan) == "string" then cached.plan else nil
    report.fetchedAt = cached.fetchedAt
    report.windows = cached.windows
    report.extra = if type(cached.extra) == "table" then cached.extra else nil
  end
end

-- ── Credentials ─────────────────────────────────────────────────────────────

-- The folder set in the plugin's settings, or nil to follow Claude Code's own
-- choice ($CLAUDE_CONFIG_DIR, then ~/.claude).
local function configuredDir(): string?
  local configured = noctalia.getConfig("config_dir")
  if type(configured) == "string" and configured ~= "" then
    return noctalia.expandPath(configured)
  end
  return nil
end

local function configDir(): string
  local configured = configuredDir()
  if configured then
    return configured
  end
  local env = noctalia.getenv("CLAUDE_CONFIG_DIR")
  if env ~= nil and env ~= "" then
    return env
  end
  return noctalia.expandPath("~/.claude")
end

-- "max" + "default_claude_max_20x" -> "Max 20x"
local function planLabel(oauth): string?
  local kind = oauth.subscriptionType
  if type(kind) ~= "string" or kind == "" then
    return nil
  end
  local name = PLAN_NAMES[kind] or (kind:sub(1, 1):upper() .. kind:sub(2))
  local multiplier = type(oauth.rateLimitTier) == "string" and oauth.rateLimitTier:match("_(%d+)x$")
  return if multiplier then `{name} {multiplier}x` else name
end

-- The stored OAuth session, or nil and an error code.
local function readOauth(): (any, string?)
  local path = `{configDir()}/.credentials.json`
  if not noctalia.fileExists(path) then
    return nil, "no_credentials"
  end
  local raw = noctalia.readFile(path)
  local creds = raw and noctalia.json.decode(raw) or nil
  local oauth = type(creds) == "table" and creds.claudeAiOauth or nil
  if type(oauth) ~= "table" or type(oauth.accessToken) ~= "string" or oauth.accessToken == "" then
    return nil, "no_credentials"
  end
  -- expiresAt is Unix milliseconds.
  if type(oauth.expiresAt) == "number" and oauth.expiresAt > 0 and oauth.expiresAt <= noctalia.nowMs() then
    return oauth, "expired"
  end
  return oauth, nil
end

-- ── Parsing ─────────────────────────────────────────────────────────────────

-- "seven_day_oauth_apps" -> "Seven day oauth apps"
local function humanize(key: string): string
  local text = key:gsub("_", " ")
  return text:sub(1, 1):upper() .. text:sub(2)
end

-- The current response shape: a `limits` array.
local function fromLimits(limits): { any }
  local windows = {}
  for _, limit in limits do
    if type(limit) ~= "table" or type(limit.percent) ~= "number" then
      continue
    end
    local group = if limit.group == "session" then "session" else "weekly"
    local scope = type(limit.scope) == "table" and limit.scope or nil
    local modelName = scope and type(scope.model) == "table" and scope.model.display_name or nil
    if type(modelName) ~= "string" then
      modelName = nil
    end
    local surface = scope and type(scope.surface) == "string" and scope.surface or nil
    local window = {
      group = group,
      percent = limit.percent,
      resetsAt = common.parseIso8601(limit.resets_at),
      period = if group == "session" then common.SESSION_SECONDS else common.WEEK_SECONDS,
    }
    if limit.kind == "session" then
      window.id, window.kind = "session", "session"
    elseif limit.kind == "weekly_all" then
      window.id, window.kind = "weekly", "weekly"
    elseif modelName ~= nil then
      window.id, window.kind, window.name = `{limit.kind}:{modelName}`, "model", modelName
    else
      local key = surface or tostring(limit.kind)
      window.id, window.kind, window.name = `{limit.kind}@{key}`, "other", humanize(key)
    end
    table.insert(windows, window)
  end
  return windows
end

-- The older shape: one object per window at the top level.
local LEGACY = {
  { key = "five_hour", kind = "session", group = "session" },
  { key = "seven_day", kind = "weekly", group = "weekly" },
  { key = "seven_day_opus", kind = "model", group = "weekly", name = "Opus" },
  { key = "seven_day_sonnet", kind = "model", group = "weekly", name = "Sonnet" },
}

local function fromBuckets(data): { any }
  local windows = {}
  for _, spec in LEGACY do
    local bucket = data[spec.key]
    if type(bucket) == "table" and type(bucket.utilization) == "number" then
      table.insert(windows, {
        id = spec.key,
        kind = spec.kind,
        group = spec.group,
        name = spec.name,
        percent = bucket.utilization,
        resetsAt = common.parseIso8601(bucket.resets_at),
        period = if spec.group == "session" then common.SESSION_SECONDS else common.WEEK_SECONDS,
      })
    end
  end
  return windows
end

local CURRENCY_SYMBOLS = { USD = "$", EUR = "€", GBP = "£" }

local function money(minor: number, decimals: number, currency: string?): string
  local text = string.format(`%.{decimals}f`, minor / (10 ^ decimals))
  local symbol = currency and CURRENCY_SYMBOLS[currency]
  if symbol then
    return symbol .. text
  end
  return if currency then `{text} {currency}` else text
end

-- Pay-as-you-go credits on top of the plan, when the account has them on.
local function extraUsage(data)
  local extra = data.extra_usage
  if type(extra) ~= "table" or extra.is_enabled ~= true or type(extra.used_credits) ~= "number" then
    return nil
  end
  local decimals = if type(extra.decimal_places) == "number" then extra.decimal_places else 2
  local currency = if type(extra.currency) == "string" then extra.currency else "USD"
  local limit = if type(extra.monthly_limit) == "number" then extra.monthly_limit else nil
  local percent = if type(extra.utilization) == "number" then extra.utilization
    elseif limit and limit > 0 then extra.used_credits / limit * 100
    else nil
  return {
    used = money(extra.used_credits, decimals, currency),
    limit = if limit then money(limit, decimals, currency) else nil,
    percent = percent,
  }
end

-- ── Scheduling ──────────────────────────────────────────────────────────────

local function intervalSeconds(): number
  local minutes = tonumber(noctalia.getConfig("refresh_minutes")) or 5
  return math.max(2, minutes) * 60
end

-- Keeps the last good numbers on screen and says what went wrong.
local function fail(code: string, retryIn: number)
  report.status = "error"
  report.error = code
  nextAt = common.now() + retryIn
  publish()
end

-- ── Renewal ─────────────────────────────────────────────────────────────────

local function findClaude(): string?
  if noctalia.commandExists("claude") then
    return "claude"
  end
  for _, candidate in CLAUDE_FALLBACKS do
    local path = noctalia.expandPath(candidate)
    if noctalia.fileExists(path) then
      return path
    end
  end
  return nil
end

-- Asks Claude Code to renew its session, then calls done(). Returns false
-- (and never calls done) when renewal is off, unavailable or was just tried.
local function renew(done: () -> ()): boolean
  if noctalia.getConfig("auto_renew") == false or common.now() - lastRenewAt < RENEW_SPACING then
    return false
  end
  local claude = findClaude()
  if claude == nil then
    return false
  end
  local argv = { claude, table.unpack(RENEW_ARGS) }
  local dir = configuredDir()
  if dir then
    -- A folder picked in settings: point the CLI at the same one.
    argv = { "env", `CLAUDE_CONFIG_DIR={dir}`, table.unpack(argv) }
  end
  lastRenewAt = common.now()
  return noctalia.runAsync(argv, function(_result)
    done()
  end)
end

-- ── Fetching ────────────────────────────────────────────────────────────────

local request

local function onResponse(res, oauth, expired: boolean, mayRenew: boolean)
  local status = type(res) == "table" and res.status or 0
  if status == 401 or status == 403 then
    -- Rejected: let Claude Code renew the session once, then try again.
    local renewing = mayRenew and renew(function()
      local renewed, err = readOauth()
      if renewed and renewed.accessToken ~= oauth.accessToken then
        request(renewed, err == "expired", false)
      else
        busy = false
        fail(if expired then "expired" else "unauthorized", RETRY_SECONDS)
      end
    end)
    if not renewing then
      busy = false
      fail(if expired then "expired" else "unauthorized", RETRY_SECONDS)
    end
    return
  end

  busy = false
  if status == 429 then
    fail("rate_limited", backoff)
    backoff = math.min(backoff * 2, BACKOFF_MAX)
    return
  elseif type(res) ~= "table" or not res.ok or status < 200 or status >= 300 then
    fail(if status == 0 then "offline" else "bad_response", RETRY_SECONDS)
    return
  end

  local data = noctalia.json.decode(res.body or "")
  if type(data) ~= "table" then
    fail("bad_response", RETRY_SECONDS)
    return
  end
  local windows = if type(data.limits) == "table" then fromLimits(data.limits) else {}
  if #windows == 0 then
    windows = fromBuckets(data)
  end
  if #windows == 0 then
    fail("bad_response", RETRY_SECONDS)
    return
  end

  backoff = BACKOFF_MIN
  report.status = "ok"
  report.error = nil
  report.windows = windows
  report.extra = extraUsage(data)
  report.fetchedAt = common.now()
  nextAt = report.fetchedAt + intervalSeconds()
  publish()
  saveCache()
end

-- Sends the usage request. `expired` is what the credentials file says about
-- the token; the server has the last word, so the request goes out anyway.
request = function(oauth, expired: boolean, mayRenew: boolean)
  report.plan = planLabel(oauth)
  local accepted = noctalia.http({
    url = USAGE_URL,
    method = "GET",
    headers = {
      `Authorization: Bearer {oauth.accessToken}`,
      "anthropic-beta: oauth-2025-04-20",
      "Accept: application/json",
    },
  }, function(res)
    onResponse(res, oauth, expired, mayRenew)
  end)
  if not accepted then
    busy = false
    fail("offline", RETRY_SECONDS)
  end
end

local function fetch()
  if busy then
    return
  end
  lastAttemptAt = common.now()

  local oauth, err = readOauth()
  if oauth == nil then
    fail(err or "no_credentials", RETRY_SECONDS)
    return
  end

  busy = true
  publish()
  if err == "expired" then
    -- Known to be stale: renew first rather than spend a request on a 401.
    local renewing = renew(function()
      local renewed, stillErr = readOauth()
      if renewed then
        request(renewed, stillErr == "expired", false)
      else
        busy = false
        fail(stillErr or "no_credentials", RETRY_SECONDS)
      end
    end)
    if renewing then
      return
    end
  end
  request(oauth, err == "expired", err ~= "expired")
end

-- A refresh the user asked for: skips the schedule, but not the 429 backoff
-- (retrying early only extends it) and not a burst of clicks.
local function refreshNow()
  local now = common.now()
  if now - lastAttemptAt < MANUAL_SPACING then
    return
  end
  if report.error == "rate_limited" and now < nextAt then
    return
  end
  fetch()
end

-- ── Lifecycle ───────────────────────────────────────────────────────────────

noctalia.setUpdateInterval(TICK_MS)

function update()
  if not busy and common.now() >= nextAt then
    fetch()
  end
end

function onIpc(event, _payload)
  if event == "refresh" then
    refreshNow()
  end
end

-- Settings changed (interval, config folder): keep state, fetch again.
function onConfigChanged()
  nextAt = 0
  fetch()
end

-- Connections and timers don't survive a suspend; the network may still be
-- coming up, in which case the offline retry picks it up a minute later.
function onResume()
  nextAt = 0
  fetch()
end

noctalia.state.watch(common.REFRESH, function(_value)
  refreshNow()
end)

loadCache()
publish()
fetch()
