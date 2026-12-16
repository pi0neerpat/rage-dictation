local home = os.getenv("HOME")
local dir = os.getenv("DICTATE_DIR")
if not dir or dir == "" then dir = home .. "/.local/share/best-dictation" end
local script = dir .. "/live/dictate.sh"
local rightCommand = hs.eventtap.event.rawFlagMasks.deviceRightCommand
local state = "idle"
local task, recordingTask
local streaming, transcript, releasedAt, lastSegment
local overlay
local timer
local watchdog
local heights = {}
local partialLine, lastLevelTime, lastStreamTime, timings
local noiseFloor, smoothedLevel
local scrollInterval = 1 / 14
local floorRisePerSecond = 1
local releaseTime = 0.09
local width, height, barCount = 168, 44, 24
local pill = {
  type = "rectangle", action = "fill", fillColor = {white = 0.10, alpha = 0.88},
  roundedRectRadii = {xRadius = height / 2, yRadius = height / 2},
}

local function barFrame(index, barHeight)
  return {x = 13 + (index - 1) * 6, y = (height - barHeight) / 2, w = 3, h = barHeight}
end

local function scrollBars()
  for i = 1, barCount - 1 do
    local nextHeight = heights[i + 1]
    if heights[i] ~= nextHeight then
      heights[i] = nextHeight
      overlay:elementAttribute(i + 1, "frame", barFrame(i, nextHeight))
    end
  end
end

local function updateLevel(level, now, measure)
  local elapsed = lastLevelTime and (now - lastLevelTime) / 1e9 or 0
  lastLevelTime = now
  -- The recorder emits -120 dB for digital silence, which has no room noise to measure.
  if level > -120 then
    noiseFloor = math.min(level, noiseFloor + floorRisePerSecond * elapsed, -22)
  end
  local gate = noiseFloor + 6
  local target = math.max(0, math.min(1, (level - gate) / (-15 - gate))) ^ 2
  smoothedLevel = math.max(target, target + (smoothedLevel - target) * math.exp(-elapsed / releaseTime))
  local barHeight = 2 + math.floor(24 * smoothedLevel + 0.5)
  heights[barCount] = barHeight
  local frame = barFrame(barCount, barHeight)
  local before = measure and hs.timer.absoluteTime()
  overlay:elementAttribute(barCount + 1, "frame", frame)
  if before then return (hs.timer.absoluteTime() - before) / 1e6 end
end

local function showRecording()
  local screen = hs.screen.primaryScreen():fullFrame()
  overlay = hs.canvas.new({
    x = screen.x + (screen.w - width) / 2,
    y = screen.y + screen.h - 80 - height,
    w = width, h = height,
  }):behavior({"canJoinAllSpaces", "fullScreenAuxiliary"}):level("overlay")
    :clickActivating(false):canvasMouseEvents(false, false, false, false)
  local elements = {pill}
  for i = 1, barCount do
    heights[i] = 2
    elements[i + 1] = {
      type = "rectangle", action = "fill", fillColor = {white = 1},
      roundedRectRadii = {xRadius = 1.5, yRadius = 1.5},
      frame = barFrame(i, 2),
    }
  end
  partialLine, lastLevelTime, lastStreamTime, timings = "", nil, nil, nil
  noiseFloor, smoothedLevel = -45, 0
  overlay:replaceElements(elements)
  overlay:show()
end

local function stopScrolling()
  if timer then timer:stop(); timer = nil end
  if timings then
    for _, name in ipairs({"(c) write-to-stream", "(c) stream gap", "(d) canvas submission"}) do
      local stage = timings[name]
      if stage then
        print(("dictate waveform %s mean %.3f ms, max %.3f ms (n=%d)")
          :format(name, stage.total / stage.count, stage.max, stage.count))
      end
    end
    timings = nil
  end
end

local function showTranscribing()
  stopScrolling()
  overlay:replaceElements(pill, {
    type = "text", text = "Transcribing…", textSize = 15, textAlignment = "center",
    frame = {x = 0, y = 12, w = width, h = height - 12},
  })
end

local function streamingEnabled()
  local file = io.open(dir .. "/streaming", "r")
  if not file then return true end
  local enabled = file:read("*l") ~= "off"
  file:close()
  return enabled
end

local function finish()
  stopScrolling()
  if watchdog then watchdog:stop(); watchdog = nil end
  if overlay then overlay:delete() end
  overlay = nil
  state = "idle"
end

local function finishTranscript()
  if #transcript > 0 then
    hs.pasteboard.setContents(table.concat(transcript, " "))
    if releasedAt then
      local last = io.open(dir .. "/last", "w")
      if last then
        last:write(("%.1f\n"):format((hs.timer.absoluteTime() - releasedAt) / 1e9))
        last:close()
      end
    end
  end
  finish()
end

local function typeSegment(text)
  local prefix = #transcript > 0 and " " or ""
  transcript[#transcript + 1] = text
  local ok = pcall(hs.eventtap.keyStrokes, prefix .. text)
  if not ok then print("Dictate could not type a transcript segment") end
end

local function startWatchdog(stopping)
  watchdog = hs.timer.doAfter(180, function()
    task, recordingTask = nil, nil
    finishTranscript()
    stopping:terminate()
    hs.notify.new({title = "Dictation timed out"}):send()
  end)
end

local function stop()
  state = "stopping"
  if streaming then
    local marker = io.open(dir .. "/capture/stop", "w")
    if marker then marker:close() end
    startWatchdog(recordingTask)
    return
  end
  local stopping
  stopping = hs.task.new("/bin/bash", function(code, text)
    if task ~= stopping then return end
    task = nil
    if code == 0 and text ~= "" then typeSegment(text) end
    finishTranscript()
  end, {script, "stop"})
  task = stopping
  if not (task and task:start()) then
    task = nil
    finish()
  else
    startWatchdog(stopping)
  end
end

local function addTiming(name, ms)
  timings = timings or {}
  local stage = timings[name] or {total = 0, count = 0, max = ms}
  stage.total, stage.count, stage.max = stage.total + ms, stage.count + 1, math.max(stage.max, ms)
  timings[name] = stage
end

local function receiveLevels(source, bytes)
  if source ~= recordingTask or not source then return false end
  if bytes == "" then return true end
  local now = hs.timer.absoluteTime()
  local lines = partialLine .. bytes
  local consumed = 0
  for line, nextOffset in lines:gmatch("([^\n]*)\n()") do
    consumed = nextOffset - 1
    if line == "CAPTURE_OPEN" then
      if state == "released" then
        stop()
      elseif state == "starting" then
        state = "recording"
        timer = hs.timer.doEvery(scrollInterval, scrollBars)
      end
    elseif line == "CAPTURE_TIMEOUT" then
      if state == "recording" then finish() end
    elseif streaming and line:sub(1, 8) == "SEGMENT\t" then
      local number, text = line:match("^SEGMENT\t(%d+)\t[^\t]+\t[^\t]+\t[^\t]+\t(.*)$")
      number = tonumber(number)
      if number and number > lastSegment then
        lastSegment = number
        if text ~= "" then typeSegment(text) end
      end
    elseif state == "recording" then
      local value, stamp = line:match("^lavfi%.astats%.Overall%.RMS_level=(%S+)%s*(%d*)$")
      local level, written = tonumber(value), tonumber(stamp)
      if level and level == level and math.abs(level) < math.huge then
        local submit = updateLevel(level, now, written)
        if written then
          if lastStreamTime and now ~= lastStreamTime then
            addTiming("(c) stream gap", (now - lastStreamTime) / 1e6)
          end
          lastStreamTime = now
          addTiming("(c) write-to-stream", (now - written) / 1e6)
          addTiming("(d) canvas submission", submit)
        end
      end
    end
  end
  partialLine = lines:sub(consumed + 1)
  return true
end

dictateTap = hs.eventtap.new({hs.eventtap.event.types.flagsChanged}, function(event)
  if event:getKeyCode() ~= 54 then return false end
  local down = (event:rawFlags() & rightCommand) ~= 0
  if down and state == "idle" then
    state = "starting"
    streaming, transcript, releasedAt, lastSegment = streamingEnabled(), {}, nil, 0
    showRecording()
    local recording
    recording = hs.task.new("/bin/bash", function(code, output)
      if recordingTask ~= recording then return end
      if streaming and output and output ~= "" then receiveLevels(recording, output) end
      recordingTask = nil
      if streaming then
        if code ~= 0 then hs.notify.new({title = "Dictation capture or transcription failed"}):send() end
        finishTranscript()
      elseif state == "starting" or state == "recording" or state == "released" then
        finish()
      end
    end, receiveLevels, {script, "record", streaming and "--streaming" or "--stream"})
    recordingTask = recording
    if not (recording and recording:start()) then
      recordingTask = nil
      finish()
    end
  elseif not down and state == "starting" then
    releasedAt = hs.timer.absoluteTime()
    state = "released"
    showTranscribing()
  elseif not down and state == "recording" then
    releasedAt = hs.timer.absoluteTime()
    showTranscribing()
    stop()
  end
  -- shortcut: presses during transcription are ignored, queue them if overlapping dictation is needed.
  return false
end):start()

local modelTask
dictateMenu = hs.menubar.new()

local function modelAction(model)
  if modelTask then return end
  local function complete(code)
    modelTask = nil
    local status = code == 0 and "Model selected" or "Model selection failed"
    hs.notify.new({title = status, informativeText = model}):send()
  end
  modelTask = hs.task.new("/bin/bash", complete, {script, "model", model})
  if not (modelTask and modelTask:start()) then
    complete(1)
  end
end

if dictateMenu then
  if not dictateMenu:setIcon(dir .. "/live/menubar-template.tiff", true) then
    dictateMenu:setTitle("Best Dictation")
  end
  dictateMenu:setTooltip("Best Dictation"):setMenu(function()
    local command = "/bin/bash '" .. script:gsub("'", "'\\''") .. "' models --menu"
    local output, ok = hs.execute(command)
    local backend, selected, modelList
    if ok then backend, selected, modelList = output:match("^([^\n]+)\n([^\n]*)\n(.*)$") end
    local enabled = streamingEnabled()
    local items = {{title = "Streaming", checked = enabled, fn = function()
      local setting = io.open(dir .. "/streaming", "w")
      if setting then
        setting:write(enabled and "off\n" or "on\n")
        setting:close()
      end
    end}, {title = "-"}}
    if backend then
      items[#items + 1] = {title = backend == "local" and "Local Whisper" or "Remote Whisper", disabled = true}
    end
    if not modelList or modelList == "" then
      items[#items + 1] = {title = modelList and "No models installed" or "Models unavailable", disabled = true}
    end
    for model in (modelList or ""):gmatch("[^\n]+") do
      items[#items + 1] = {
        title = model,
        checked = model == selected,
        disabled = modelTask ~= nil,
        fn = function() modelAction(model) end,
      }
    end
    local last = io.open(dir .. "/last", "r")
    local seconds
    if last then
      seconds = tonumber(last:read("*l"))
      last:close()
    end
    items[#items + 1] = {title = seconds and ("Last: %.1f s"):format(seconds) or "Last: —", disabled = true}
    return items
  end)
end
