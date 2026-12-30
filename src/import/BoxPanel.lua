local Kit = require("src.ui.kit.Kit")
local Theme = require("src.ui.kit.Theme")
local Strings = require("src.core.Strings")
local GameVersion = require("src.core.GameVersion")
local Service = require("src.box.Service")
local Store = require("src.box.Store")
local Records = require("src.box.Records")
local Catalog = require("src.box.Catalog")
local Sprites = require("src.online.OnlineSprites")
local Icons = require("src.ui.kit.Icons")
local Animation = require("src.box.Animation")
local UI = require("src.import.BoxUI")

local PAL = Theme.PAL
local BoxPanel = {}
local pumpExternalSprites
local refreshExternalIndex
local WRITABLE_EXTERNAL = { switch_swsh = true, nds_dp = true, nds_pt = true, nds_hgss = true, nds_bw = true, nds_b2w2 = true, ['3ds_oras'] = true, switch_letsgo = true }
local function isWritableExternal(source)
  return source and source.external and WRITABLE_EXTERNAL[source.adapter] == true
end
local function LV() return require("src.import.LauncherView") end

local function externalRecordBytes(hex)
  if type(hex) ~= "string" or #hex % 2 ~= 0 or hex:find("[^0-9a-fA-F]") then return nil end
  return (hex:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function externalRecordLevel(mon)
  if type(mon) ~= "table" then return nil end
  local raw = externalRecordBytes(mon.recordData)
  local decoder
  if raw and mon.recordFormat == "pk136" then
    decoder = require("src.save_convert.Gen45Pokemon").decode
  elseif raw and mon.recordFormat == "pk6" then
    decoder = require("src.save_convert.Gen6Save").decodeRecord
  elseif raw and mon.recordFormat == "pk8" then
    decoder = require("src.save_convert.Gen8Save").decodeRecord
  elseif raw and mon.recordFormat == "pk7b" then
    decoder = require("src.save_convert.Gen7bSave").decodeRecord
  end
  if decoder then
    local ok, decoded = pcall(decoder, raw)
    if ok and decoded and type(decoded.level) == "number"
        and decoded.level >= 1 and decoded.level <= 100 then
      return decoded.level, decoded.experience
    end
  end
  local level = tonumber(mon.level)
  if level and level >= 1 and level <= 100 then return math.floor(level), mon.experience end
  return nil
end

local function externalLocationKey(location)
  if type(location) ~= "table" then return nil end
  return table.concat({ location.kind or "", location.box or 0, location.slot or 0 }, ":")
end

local function readLiveExternalRecords(source)
  local ok, records, warnings = pcall(function()
    require("src.save_convert.ExternalAdapters").install()
    local file, why = require("src.core.SaveData").openNative(source.path, "rb")
    if not file then error(why or "Could not open the save.") end
    local bytes = file:read("*a")
    file:close()
    local save, readWhy = require("src.save_convert.ExternalSave").read(
      bytes, source.adapter, { path = source.path })
    if not save then error(readWhy or "The save could not be read.") end
    return save.records, save.warnings
  end)
  if not ok then return nil, records end
  return records, nil, warnings
end

local function refreshHomeLevels(s)
  if not s.service then return end
  local nextState, changed = Store.copy(s.service.state), false
  for _, box in ipairs(nextState.boxes or {}) do
    for _, entry in pairs(box.mons or {}) do
      local mon = entry.external and entry.mon
      if mon and type(mon.recordData) == "string" then
        local raw = externalRecordBytes(mon.recordData)
        local decoded
        if raw and mon.recordFormat == "pk136" then
          local ok, value = pcall(require("src.save_convert.Gen45Pokemon").decode, raw)
          if ok then decoded = value end
        elseif raw and mon.recordFormat == "pk6" then
          local ok, value = pcall(require("src.save_convert.Gen6Save").decodeRecord, raw)
          if ok then decoded = value end
        elseif raw and mon.recordFormat == "pk8" then
          local ok, value = pcall(require("src.save_convert.Gen8Save").decodeRecord, raw)
          if ok then decoded = value end
        elseif raw and mon.recordFormat == "pk7b" then
          local ok, value = pcall(require("src.save_convert.Gen7bSave").decodeRecord, raw)
          if ok then decoded = value end
        end
        if decoded and mon.recordFormat == "pk7b" and type(decoded.isShiny) == "boolean"
            and mon.isShiny ~= decoded.isShiny then
          mon.isShiny = decoded.isShiny
          entry.display = entry.display or {}
          entry.display.shiny = decoded.isShiny
          changed = true
        end
        if decoded and type(decoded.level) == "number" and decoded.level >= 1 and decoded.level <= 100
            and mon.level ~= decoded.level then
          mon.level, mon.experience = decoded.level, decoded.experience
          entry.display = entry.display or {}
          entry.display.level = decoded.level
          changed = true
        end
      end
    end
  end
  if changed then
    nextState.revision = nextState.revision + 1
    local saved, why = s.service:commit(nextState, nil, nil, nil)
    if not saved then
      s.notice, s.noticeKind = "Could not save corrected Pokémon levels: " .. tostring(why), "error"
    end
  end
end

local function externalSpeciesName(species, s)
  local dexEntry = s and s.imp and s.imp._pokedexState
    and s.imp._pokedexState.byId and s.imp._pokedexState.byId[tonumber(species)]
  if dexEntry and type(dexEntry.name) == "string" then return dexEntry.name end
  local fallback = ("Species #%03d"):format(tonumber(species) or 0)
  local ok, data = pcall(Catalog.get, "sapphire")
  if not ok or type(data) ~= "table" or type(data.names) ~= "table"
      or type(data.national) ~= "table" or type(data.national.toNational) ~= "table" then
    return fallback
  end
  for internal, national in pairs(data.national.toNational) do
    if tonumber(national) == tonumber(species) and data.names[tonumber(internal)] then
      return tostring(data.names[tonumber(internal)])
    end
  end
  return fallback
end

local function restoreExternalSourceFromInventory(s, source, index)
  local ExternalDex = require("src.save_convert.ExternalDex")
  local inventoryPath = require("src.import.PokedexCollection").lastInventoryPath()
  if inventoryPath == "" then return index end
  local file = require("src.core.SaveData").openNative(inventoryPath, "rb")
  if not file then return index end
  local size = file:seek("end")
  if not size or size > 4 * 1024 * 1024 then file:close(); return index end
  file:seek("set", 0)
  local inventory = require("src.link.Json").decode(file:read("*a"), 4 * 1024 * 1024)
  file:close()
  if type(inventory) ~= "table" or type(inventory.saves) ~= "table" then return index end
  local function normalized(path)
    return type(path) == "string" and path:gsub("\\", "/"):gsub("/+", "/"):lower() or ""
  end
  local target = normalized(source.path)
  for _, scanned in ipairs(inventory.saves) do
    if normalized(scanned.source_save) == target and type(scanned.pokemon) == "table"
        and #scanned.pokemon > 0 then
      local restored, why = ExternalDex.syncInventory(index, { saves = { scanned } })
      if not restored then
        s.notice, s.noticeKind = "Could not restore " .. tostring(source.title) .. " from its scan: " .. tostring(why), "error"
        return index
      end
      local saved, saveWhy = ExternalDex.save(s.service.fs, restored)
      if not saved then
        s.notice, s.noticeKind = "Could not restore " .. tostring(source.title) .. " index: " .. tostring(saveWhy), "error"
        return index
      end
      source.externalId = scanned.source_save
      source.path = scanned.source_save
      s.notice, s.noticeKind = ("Restored %d scanned Pokémon for %s."):format(
        #scanned.pokemon, tostring(source.title)), "ok"
      return restored
    end
  end
  return index
end

local function readPC(s)
  s.pcRows, s.pcBody, s.pcSave = {}, nil, nil
  local source = s.sources[s.sourceIndex]
  if not source or not s.service then return end
  if source.external then
    local ExternalDex = require("src.save_convert.ExternalDex")
    local index, why = ExternalDex.load(s.service.fs)
    if not index then s.notice, s.noticeKind = why or "The external save index could not be loaded.", "error"; return end
    local indexed = index.sources[source.externalId]
    local indexedCount = 0
    for _ in pairs(indexed and indexed.records or {}) do indexedCount = indexedCount + 1 end
    if indexedCount == 0 then
      index = restoreExternalSourceFromInventory(s, source, index)
      indexed = index and index.sources[source.externalId]
      indexedCount = 0
      for _ in pairs(indexed and indexed.records or {}) do indexedCount = indexedCount + 1 end
    end
    if not indexed then
      s.notice, s.noticeKind = "That scanned save is no longer indexed.", "error"
      return
    elseif indexedCount == 0 then
      s.notice, s.noticeKind = "No Pokémon are indexed for " .. tostring(source.title) .. ".", "info"
    end
    local liveRecords, liveWhy = readLiveExternalRecords(source)
    local liveByLocation = {}
    for _, live in ipairs(liveRecords or {}) do
      local key = externalLocationKey(live.location)
      if key then liveByLocation[key] = live end
    end
    if not liveRecords and liveWhy then
      s.notice, s.noticeKind = "Could not read live " .. tostring(source.title)
        .. " levels: " .. tostring(liveWhy), "error"
    end
    for _, record in pairs(indexed.records or {}) do
      local location, mon = record.location, record.mon
      local live = liveByLocation[externalLocationKey(location)]
      local species = tonumber(mon.species) or tonumber(live and live.species) or 0
      local level, experience = live and tonumber(live.level), live and live.experience
      if not level then level, experience = externalRecordLevel(mon) end
      if live then
        if not mon.recordData and live.recordData then
          mon.recordData, mon.recordFormat = live.recordData, live.recordFormat
        end
        if not mon.nickname and live.nickname then mon.nickname = live.nickname end
      end
      if level then
        mon.level = level
        if experience then mon.experience = experience end
      end
      local name = externalSpeciesName(species, s)
      local row = {
        where = location.kind, box = location.box or 0,
        index = location.slot, key = record.id, source = source.title,
        externalRecord = record,
        entry = {
          external = true, version = "external", generation = source.generation,
          mon = mon, sourceTitle = source.title, origin = record.origin,
          display = { name = mon.nickname and mon.nickname ~= "" and mon.nickname or name, species = name, national = species, level = level or 0,
            types = "", item = "", shiny = mon.isShiny == true, egg = false },
        },
      }
      s.pcRows[#s.pcRows + 1] = row
    end
    if #s.pcRows > 0 then
      s.notice, s.noticeKind = ("%s: %d Pokémon listed in this save. Select Pokémon and choose Move to Box to transfer them."):format(
        tostring(source.title), #s.pcRows), "info"
    end
    return
  end
  local save, why, body = s.service:read(source)
  if not save then s.notice, s.noticeKind = why, "error"; return end
  s.pcSave, s.pcBody = save, body
  local generation = GameVersion.generation(source.version)
  for _, row in ipairs(Records.candidates(save, generation)) do
    row.entry = { version = source.version, generation = generation, mon = row.mon,
      display = Catalog.describe(source.version, row.mon) }
    row.key = Records.key(row)
    s.pcRows[#s.pcRows + 1] = row
  end
end

local function removeExternalIndexRecords(s, source, refs)
  local ExternalDex = require("src.save_convert.ExternalDex")
  local index, why = ExternalDex.load(s.service.fs)
  if not index then return nil, why end
  local indexed = index.sources[source.externalId]
  if not indexed then return nil, "That external save is no longer indexed." end
  for _, ref in ipairs(refs) do
    if not indexed.records[ref.key] then
      return nil, "A moved Pokémon was already missing from the save index."
    end
    indexed.records[ref.key] = nil
  end
  index.revision = index.revision + 1
  return ExternalDex.save(s.service.fs, index)
end

refreshExternalIndex = function(s, source)
  local SaveData = require("src.core.SaveData")
  require("src.save_convert.ExternalAdapters").install()
  local ExternalSave = require("src.save_convert.ExternalSave")
  local ExternalDex = require("src.save_convert.ExternalDex")
  local file, why = SaveData.openNative(source.path, "rb")
  if not file then return nil, "Could not reopen external save: " .. tostring(why) end
  local bytes = file:read("*a")
  file:close()
  local save
  save, why = ExternalSave.read(bytes, source.adapter, { path = source.path })
  if not save then return nil, why end
  for _, record in ipairs(save.records) do
    if record.isShiny == nil then record.isShiny = record.shiny == true end
  end
  local index
  index, why = ExternalDex.load(s.service.fs)
  if not index then return nil, why end
  local indexed = index.sources[source.externalId]
  local indexedCount, liveCount = 0, #save.records
  for _ in pairs(indexed and indexed.records or {}) do indexedCount = indexedCount + 1 end
  if liveCount < indexedCount then
    return nil, ("The live save reader found %d Pokémon, fewer than the %d already indexed. "
      .. "Keeping the existing list; rescan the save before replacing it."):format(liveCount, indexedCount)
  end
  local updated
  updated, why = ExternalDex.sync(index, {
    source = { savePath = source.path, title = save.title or source.title,
      generation = source.generation, adapter = source.adapter },
    records = save.records,
  })
  if not updated then return nil, why end
  return ExternalDex.save(s.service.fs, updated)
end

function BoxPanel.refresh(imp)
  UI.close(imp)
  require("src.ui.kit.Transition").clear("box")
  Catalog.reset()
  local previous = imp._boxState or {}
  local service, why = Service.open()
  local s = { imp = imp, service = service, notice = why or (service and service.recoveryNotice), noticeKind = why and "error" or "info",
    sources = Service.sources(),
    sourceIndex = 1, box = previous.box or 1,
    pcBox = previous.pcBox or 1, query = previous.query or "", sort = previous.sort or "slot",
    selectedBox = {}, selectedPC = {}, pageBox = 1, pagePC = 1, sourcePage = 1, filterQuery = previous.filterQuery,
    filters = previous.filters, view = previous.view or "box", multi = previous.multi ~= false,
    sourceUserSelected = previous.sourceUserSelected == true,
    toolsPage = previous.toolsPage ~= "Themes" and previous.toolsPage or nil, toolsOpen = previous.toolsOpen,
    organizers = previous.organizers, stageDraft = previous.stageDraft, stageDrafts = previous.stageDrafts,
    stageUndo = previous.stageUndo, stageIndex = previous.stageIndex, stagePiece = previous.stagePiece,
    stageSection = previous.stageSection }
  local dex, dexWhy
  if service then
    local ExternalDex = require("src.save_convert.ExternalDex")
    dex, dexWhy = ExternalDex.load(service.fs)
    local homeHasExternal = false
    for _, box in ipairs(service.state.boxes or {}) do
      for _, entry in pairs(box.mons or {}) do
        if entry.external then homeHasExternal = true; break end
      end
      if homeHasExternal then break end
    end
    if dex and ExternalDex.count(dex) == 0 and not homeHasExternal then
      local inventoryPath = require("src.import.PokedexCollection").lastInventoryPath()
      if inventoryPath ~= "" then
        local file = require("src.core.SaveData").openNative(inventoryPath, "rb")
        if file then
          local size = file:seek("end")
          if size and size <= 4 * 1024 * 1024 then
            file:seek("set", 0)
            local body = file:read("*a")
            local inventory = require("src.link.Json").decode(body, 4 * 1024 * 1024)
            if type(inventory) == "table" then
              local restored, restoreWhy = ExternalDex.syncInventory(dex, inventory)
              if restored and ExternalDex.count(restored) > 0 then
                local saved, saveWhy = ExternalDex.save(service.fs, restored)
                if saved then
                  dex = restored
                  s.notice, s.noticeKind = "Restored scanned Pokémon from the saved inventory.", "ok"
                else
                  s.notice, s.noticeKind = "Could not restore the scanned Pokémon index: " .. tostring(saveWhy), "error"
                end
              elseif restoreWhy then
                s.notice, s.noticeKind = "Could not restore the scanned Pokémon index: " .. tostring(restoreWhy), "error"
              end
            end
          end
          file:close()
        end
      end
    end
  end
  local externalIds = {}
  for id in pairs(dex and dex.sources or {}) do externalIds[#externalIds + 1] = id end
  table.sort(externalIds)
  for _, id in ipairs(externalIds) do
    local scanned = dex.sources[id]
    s.sources[#s.sources + 1] = {
      external = true, externalId = id, path = scanned.path or id,
      title = scanned.title, generation = scanned.generation, adapter = scanned.adapter,
      label = scanned.title .. " · save",
    }
  end
  local was = previous.sourceUserSelected and previous.sources and previous.sources[previous.sourceIndex]
  local restored = false
  if was then
    for i, source in ipairs(s.sources) do
      if source.external == was.external and source.path == was.path
          and source.slotId == was.slotId then s.sourceIndex, restored = i, true; break end
    end
  end
  if not restored then
    for i, source in ipairs(s.sources) do
      if source.external then s.sourceIndex, s.view = i, "pc"; break end
    end
  end
  local current = s.sources[s.sourceIndex]
  local total = current and current.external
    and (current.generation == 4 and 18 or current.generation == 5 and 24 or current.generation == 8 and 32 or current.adapter == "switch_letsgo" and 40 or 31)
    or current and GameVersion.generation(current.version) == 1 and 12 or 14
  if type(s.pcBox) ~= "number" or s.pcBox < 0 or s.pcBox > total then s.pcBox = 1 end
  imp._boxState = s
  refreshHomeLevels(s)
  readPC(s)
  if current and current.external and #s.pcRows > 0 then
    local hasVisible = false
    for _, row in ipairs(s.pcRows) do
      if (s.pcBox == 0 and row.where == "party")
          or (row.where == "box" and row.box == s.pcBox) then
        hasVisible = true
        break
      end
    end
    if not hasVisible then
      local first = s.pcRows[1]
      s.pcBox = first.where == "party" and 0 or first.box
      s.pagePC = 1
    end
  end
  if service and previous.service and previous.service.body == service.body and previous.selectedBox then
    s.selectedBox = previous.selectedBox
  end
  if s.pcBody and previous.pcBody == s.pcBody and previous.selectedPC and was and current
      and was.path == current.path and was.slotId == current.slotId then
    s.selectedPC = previous.selectedPC
  end
  return s
end

local function state(imp)
  return imp._boxState or BoxPanel.refresh(imp)
end

local function animateInspection(s)
  Animation.release(s.animation)
  s.animationEntry, s.animation = s.inspect, Animation.new(s.inspect)
end

local function checkDisk(s, dt)
  s._diskCheck = (s._diskCheck or 1) + math.max(0, dt or 0)
  local fs = s.service and s.service.fs
  if s._diskCheck < 1 or not fs or not fs.getInfo or not fs.read then return end
  s._diskCheck = 0
  local ok, info = pcall(fs.getInfo, Store.PATH)
  local sig = ok and type(info) == "table" and (tostring(info.size) .. ":" .. tostring(info.modtime)) or "none"
  if sig == s._diskSig and s._diskBody == s.service.body then return end
  s._diskSig, s._diskBody = sig, s.service.body
  local stale = fs.read(Store.PATH) ~= s.service.body
  if stale and not s.diskStale then
    s.notice, s.noticeKind, s.noticeSticky, s._latestBackup = "Box changed outside this screen. Reload before making changes.", "error", true, nil
  end
  s.diskStale = stale or nil
end

function BoxPanel.update(imp, dt)
  local s = imp._boxState
  if not s then return end
  checkDisk(s, dt)
  s.artTime = (s.artTime or 0) + math.max(0, dt or 0)
  if s.migrationFetch then require("src.import.BoxTools").update(s) end
  if s.animationEntry ~= s.inspect or s.animation and s.animation.released then animateInspection(s) end
  Animation.update(s.animation, dt)
  if pumpExternalSprites then pumpExternalSprites(s) end
  local Showcase = require("src.box.Showcase")
  if not s.toolsPage or s.toolsPage == "Pokémon" then
    local warehouse = s.service and s.service.state
    Showcase.ensureMusic(warehouse and Showcase.boxMusic(warehouse, warehouse.boxes[s.box]) or "Silent", "box")
  else
    local _, owner = Showcase.currentMusic()
    if owner == "box" then Showcase.stopMusic() end
  end
end

local function selected(t)
  local out = {}
  for _, ref in pairs(t) do out[#out + 1] = ref end
  table.sort(out, function(a, b)
    if a.where ~= b.where then return (a.where or "box") < (b.where or "box") end
    if (a.box or 0) ~= (b.box or 0) then return (a.box or 0) < (b.box or 0) end
    return (a.index or a.slot or 0) < (b.index or b.slot or 0)
  end)
  return out
end

local function perform(imp, operation, text)
  local s = state(imp)
  local called, ok, why = pcall(operation)
  if not called then why, ok = ok, nil end
  s._latestBackup = nil
  if not ok then
    local failureNotice = tostring(why or "Box operation failed.")
    s.notice, s.noticeKind = failureNotice, "error"
    local beforeBox, beforePC = s.service and s.service.body, s.pcBody
    if s.service then
      local recovered, err = Service.open(s.service.fs)
      s.service = recovered
      if not recovered then s.notice = s.notice .. " " .. tostring(err) end
    end
    readPC(s)
    s.notice, s.noticeKind = failureNotice, "error"
    if not s.service or s.service.body ~= beforeBox or s.pcBody ~= beforePC then
      Animation.release(s.animation)
      s.animation, s.animationEntry = nil, nil
      s.selectedBox, s.selectedPC, s.moving, s.movingPC = {}, {}, nil, nil
      s.inspect, s.inspectKind, s.inspectRef, s.summary = nil, nil, nil, nil
    end
    return false
  end
  require("src.box.Cry").stop()
  Animation.release(s.animation)
  s.animation, s.animationEntry = nil, nil
  s.selectedBox, s.selectedPC, s.moving, s.movingPC, s.inspect = {}, {}, nil, nil, nil
  s._filteredBox, s._filteredPC, s.motionFrom, s._giftProgress = nil, nil, nil, nil
  require("src.ui.kit.Transition").clear("box")
  readPC(s)
  s.notice, s.noticeKind = text, "ok"
  if imp.savesChanged then
    local source = s.sources[s.sourceIndex]
    if source and not source.external then
      imp:savesChanged(source.cartId and "cart_" .. tostring(source.cartId) or source.version)
    end
  end
  return true
end

function BoxPanel.importGCI(imp, bytes, why)
  local s = state(imp)
  if not bytes then s.notice, s.noticeKind = why or "The file could not be read.", "error"; return false end
  if not s.service then return false end
  return perform(imp, function() return s.service:importGCI(bytes) end, "Native Pokémon Box save imported.")
end

local function button(imp, x, y, w, h, id, text, action, active, disabled, icon)
  icon = icon or ({ summary = "eye", ["summary-back"] = "arrow-left", reload = "rotate-ccw",
    ["view-box"] = "package", ["view-pc"] = "monitor", multi = "check",
    deposit = "download", withdraw = "upload", ["select-visible"] = "check", ["clear-selection"] = "x",
    move = "arrow-left-right", rename = "pencil" })[id]
  return LV().btn(imp, x, y, w, h, "box-" .. id, Strings(text), {
    kind = active and "primary" or "ghost", font = "small",
    face = id == "multi" and "selection" or nil, active = active,
    enabled = not disabled, action = action, icon = icon,
  })
end

local function choose(imp, x, y, w, h, id, text, previous, nextOne, pick)
  local bw, gap = Kit.tapMin(), 4 * Kit.scale
  button(imp, x, y, bw, h, id .. "-prev", "", previous, false, false, "chevron-left")
  button(imp, x + w - bw, y, bw, h, id .. "-next", "", nextOne, false, false, "chevron-right")
  if pick then
    UI.button(imp, x + bw + gap, y, w - 2 * (bw + gap), h, id .. "-picker", text, pick,
      { face = "bare", trailingIcon = "chevron-down" })
  else
    Kit.textCenterBold("small", Kit.ellipsize("small", text, w - 2 * (bw + gap)),
      x + bw + gap, y + (h - Kit.textHeight("small")) / 2, w - 2 * (bw + gap), PAL.heading)
  end
end

local function rowsForPC(s)
  local cached = s._filteredPC
  if cached and cached.rows == s.pcRows and cached.box == s.pcBox and cached.query == s.query then
    return cached.result
  end
  local out, bySlot = {}, {}
  local matches = require("src.box.Search").compile(s.query)
  for _, row in ipairs(s.pcRows or {}) do
    if (s.pcBox == 0 and row.where == "party") or (row.where == "box" and row.box == s.pcBox) then
      if s.query ~= "" then
        if matches(row.entry, row.source) then out[#out + 1] = row end
      else bySlot[row.index] = row end
    end
  end
  if s.query == "" then
    local source = s.sources[s.sourceIndex]
    local generation = source and (source.generation or GameVersion.generation(source.version))
    local capacity = s.pcBox == 0 and 6 or source and source.adapter == "switch_letsgo" and 25 or source and (generation == 3 or source.external) and 30 or 20
    for i = 1, capacity do
      local ref = { where = s.pcBox == 0 and "party" or "box", box = s.pcBox, index = i }
      ref.key = Records.key(ref)
      out[i] = bySlot[i] or ref
    end
  end
  s._filteredPC = { rows = s.pcRows, box = s.pcBox, query = s.query, result = out }
  return out
end

local function rowsForBox(s)
  local cached = s._filteredBox
  if cached and cached.state == s.service.state and cached.box == s.box
      and cached.query == s.query and cached.sort == s.sort then return cached.result end
  local out = {}
  if s.query ~= "" then
    out = Store.search(s.service.state, s.query, s.sort)
  elseif s.sort ~= "slot" then
    for _, row in ipairs(Store.search(s.service.state, "", s.sort)) do
      if row.box == s.box then out[#out + 1] = row end
    end
  else
    for slot = 1, Store.SLOTS do
      out[#out + 1] = { box = s.box, slot = slot, entry = Store.at(s.service.state, s.box, slot) }
    end
  end
  s._filteredBox = { state = s.service.state, box = s.box, query = s.query, sort = s.sort, result = out }
  return out
end

local function count(selection)
  local n = 0
  for _ in pairs(selection) do n = n + 1 end
  return n
end

local function panel(x, y, w, h, accent)
  Theme.fillRounded(x + 4, y + 7, w, h, PAL.inverse, 0.5, Theme.cardRadius())
  Theme.card(x, y, w, h, { shadow = true, stroke = accent or PAL.line, strokeA = 0.65, strokeW = 2 })
end

local function externalSprite(entry, s)
  local dex = tonumber(entry.display and entry.display.national) or tonumber(entry.mon and entry.mon.species)
  if not dex then return nil end
  local shiny = entry.display and entry.display.shiny == true
  local key = tostring(dex) .. (shiny and ":shiny" or ":normal")
  s.externalSprites = s.externalSprites or {}
  if s.externalSprites[key] then return s.externalSprites[key] end
  local pokedex = s.imp and s.imp._pokedexState
  local pair = pokedex and pokedex.sprites and pokedex.sprites[dex]
  local image = pair and pair[shiny and "shiny" or "normal"]
  local path = "pokedex_sprites/" .. tostring(dex) .. (shiny and "_shiny" or "") .. ".png"
  if not image and love.filesystem.getInfo(path, "file") then
    local ok, loaded = pcall(love.graphics.newImage, path)
    if ok then image = loaded end
  end
  if image then
    s.externalSprites[key] = image
    return image
  end
  s.externalSpriteJobs = s.externalSpriteJobs or {}
  s.externalSpriteMisses = s.externalSpriteMisses or {}
  if not s.externalSpriteJobs[key] and not s.externalSpriteMisses[key] then
    love.filesystem.createDirectory("pokedex_sprites")
    local Fetch = require("src.net.Fetch")
    local url = "https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/"
      .. (shiny and "shiny/" or "") .. tostring(dex) .. ".png"
    s.externalSpriteJobs[key] = {
      id = dex, shiny = shiny, path = path,
      job = Fetch.download(url, path, { userAgent = "G1R-Boxes", maxSeconds = 20 }),
    }
  end
  return nil
end

pumpExternalSprites = function(s)
  if not s.externalSpriteJobs then return end
  local Fetch = require("src.net.Fetch")
  for key, pending in pairs(s.externalSpriteJobs) do
    local result = Fetch.poll(pending.job)
    if result.status ~= "pending" then
      Fetch.release(pending.job)
      s.externalSpriteJobs[key] = nil
      if result.status == "ok" then
        local ok, image = pcall(love.graphics.newImage, pending.path)
        if ok then
          s.externalSprites[key] = image
        else
          s.externalSpriteMisses[key] = true
        end
      else
        s.externalSpriteMisses[key] = true
      end
    end
  end
end

local function art(entry, x, y, size, small, s)
  if entry.external then
    local image = externalSprite(entry, s)
    if image then
      local iw, ih = image:getDimensions()
      local scale = math.min(size / iw, size / ih)
      love.graphics.setColor(1, 1, 1, 1)
      love.graphics.draw(image, x + (size - iw * scale) / 2,
        y + (size - ih * scale) / 2, 0, scale, scale)
    else
      local name = externalSpeciesName(entry.display and entry.display.national
        or entry.mon and entry.mon.species, s)
      Kit.textCenterBold("micro", Kit.ellipsize("micro", name, size),
        x, y + (size - Kit.textHeight("micro")) / 2, size,
        entry.display and entry.display.shiny and PAL.yellow or PAL.heading)
    end
    return
  end
  local image, version = Catalog.art(entry)
  if not image then
    Kit.textCenterBold("small", "?", x, y + (size - Kit.textHeight("small")) / 2, size, PAL.muted)
    return
  end
  local sw, sh = size * 0.58, math.max(3, size * 0.085)
  if love.graphics.ellipse then
    Theme.col(PAL.inverse, 0.35)
    love.graphics.ellipse("fill", x + size / 2, y + size * 0.86, sw / 2, sh / 2)
  else Theme.fillRounded(x + (size - sw) / 2, y + size * 0.82, sw, sh, PAL.inverse, 0.35, sh / 2) end
  if small then
    local frame = version == "emerald" and math.floor((s.artTime or 0) * 4) or 0
    if Sprites.drawIcon(image, x, y, size, frame) then return end
  end
  if not small and s.animationEntry == entry and Animation.draw(s.animation, x, y, size) then return end
  if not Sprites.drawFront(image, x, y, size) then Sprites.drawIcon(image, x, y, size) end
end

local function checkBadge(x, y, size, checked, accent)
  if checked then
    Theme.fillRounded(x, y, size, size, accent or PAL.green, 1, 4)
    Icons.draw("check", x + 2, y + 2, size - 4, PAL.inverse, 1)
  else
    Theme.fillRounded(x, y, size, size, PAL.bg, 0.95, 4)
    Theme.strokeRounded(x, y, size, size, PAL.line, 0.6, 1, 4)
  end
end

local function inspectEntry(s, kind, row)
  s.inspect, s.inspectKind, s.inspectRef = row.entry, kind, row
  animateInspection(s)
  require("src.box.Cry").play(row.entry)
end

local function openSummary(s, imp)
  if imp then UI.change(imp, s, "summary", true) else s.summary = true end
  Kit.blur()
  animateInspection(s)
  require("src.box.Cry").play(s.inspect)
end

local function selectEntry(s, kind, row)
  local key = kind == "pc" and row.key or (row.box .. ":" .. row.slot)
  local selection = kind == "pc" and s.selectedPC or s.selectedBox
  if s.multi == false then
    local was = selection[key] ~= nil
    s.selectedPC, s.selectedBox = {}, {}
    if was then return end
    selection = kind == "pc" and s.selectedPC or s.selectedBox
  end
  if selection[key] then selection[key] = nil
  elseif kind == "pc" then selection[key] = {
    where = row.where, box = row.box, index = row.index, key = row.key,
  }
  else selection[key] = { box = row.box, slot = row.slot } end
  inspectEntry(s, kind, row)
end

local function gridMetrics(w, m)
  local gap = math.max(3, math.floor(4 * m.s))
  local cols = w >= 620 * m.s and 12 or w >= 390 * m.s and 6 or 4
  local cellW = (w - (cols - 1) * gap) / cols
  local cellH = math.max(Kit.tapMin() + 6, math.min(cellW, (cols == 12 and 50 or 68) * m.s))
  return cols, gap, cellW, cellH, cols == 12 and Store.SLOTS or cols * 6
end

local function visibleRows(s, kind, w, m)
  local rows = kind == "pc" and rowsForPC(s) or rowsForBox(s)
  local _, _, _, _, perPage = gridMetrics(w, m)
  local first, last, page = Kit.pageBounds(kind == "pc" and s.pagePC or s.pageBox, #rows, perPage)
  return rows, first, last, page, perPage
end

local function grid(imp, s, kind, x, y, w, m)
  local rows, first, last, page, perPage = visibleRows(s, kind, w, m)
  local cols, gap, cellW, cellH = gridMetrics(w, m)
  local pageKey = kind == "pc" and "pagePC" or "pageBox"
  s[pageKey] = page
  local selection = kind == "pc" and s.selectedPC or s.selectedBox
  for i = first, last do
    local row, index = rows[i], i - first
    local entry = row.entry
    local cx = x + (index % cols) * (cellW + gap)
    local cy = y + math.floor(index / cols) * (cellH + gap)
    local key = kind == "pc" and row.key or (row.box .. ":" .. row.slot)
    local chosen = selection[key] ~= nil
    local focused = s.inspect == entry and entry ~= nil
    local emptyTarget = not entry and (kind == "box" and s.moving or kind == "pc" and s.movingPC)
    local id = "box-" .. kind .. "-" .. key
    local hot = entry and Kit.hover(cx, cy, cellW, cellH)
    local ring = Kit._ringShown and Kit.focusId == id
    if chosen or focused or hot or ring then
      local color = chosen and PAL.green or (focused or ring) and PAL.blue or PAL.line
      Theme.col(color, chosen and 0.3 or 0.15)
      if love.graphics.ellipse then
        love.graphics.ellipse("fill", cx + cellW / 2, cy + cellH * 0.7, cellW * 0.43, cellH * 0.28)
      else
        Theme.fillRounded(cx + 4, cy + cellH * 0.4, cellW - 8, cellH * 0.56, color, 0.2, 12)
      end
    end
    LV().btn(imp, cx, cy, cellW, cellH, id, "", {
      face = "bare", ring = false,
      enabled = entry ~= nil or not not emptyTarget, action = function()
        if kind == "box" and s.moving then
          local from = s.moving
          return perform(imp, function() return s.service:moveGroup(from, row.box, row.slot) end,
            "Pokémon moved.")
        end
        if kind == "pc" and s.movingPC then
          local from, source = s.movingPC, s.sources[s.sourceIndex]
          s.movingPC = nil
          return perform(imp, function()
            return s.service:movePC(source, from, { where = row.where, box = row.box, index = row.index }, s.pcBody)
          end, "Pokémon moved.")
        end
        selectEntry(s, kind, row)
      end,
    })
    if entry then
      local size = math.min(cellW - 2, cellH - 2)
      art(entry, cx + (cellW - size) / 2, cy + (cellH - size) / 2, size, true, s)
      local badge = math.max(12, math.min(18 * m.s, cellW * 0.27))
      checkBadge(cx + cellW - badge - 4, cy + 4, badge, chosen)
      if entry.display.shiny then Icons.draw("award", cx + 3, cy + 2, badge, PAL.yellow, 1) end
    else
      Kit.textCenter("micro", tostring(row.slot or row.index), cx,
        cy + (cellH - Kit.textHeight("micro")) / 2, cellW, PAL.faint)
    end
  end
  local nrows = math.max(1, math.ceil((last - first + 1) / cols))
  local height = nrows * (cellH + gap)
  if #rows == 0 then
    Kit.textWrapped("small", Strings("No Pokémon match this view."), x + 8, y + 10, w - 16, PAL.muted, 2)
  end
  if #rows > perPage then
    local h = Kit.tapMin()
    choose(imp, x, y + height, w, h, kind .. "-page",
      ("%d–%d / %d"):format(first, last, #rows),
      function() s[pageKey] = math.max(1, page - 1) end,
      function() s[pageKey] = math.min(math.ceil(#rows / perPage), page + 1) end)
    height = height + h + gap
  end
  return height
end

local TYPE_COLORS = {
  FIRE = PAL.railFireRed, WATER = PAL.buttonBlue, GRASS = PAL.railLeafGreen,
  ELECTRIC = PAL.yellow, POISON = PAL.buttonPurple, PSYCHIC = PAL.buttonPurple,
  ICE = PAL.blue, BUG = PAL.green, DRAGON = PAL.buttonPurple,
}

local function typeBadges(types, x, y, w, m, measure)
  local seen, names = {}, {}
  for name in tostring(types):gmatch("[^/]+") do
    name = name:match("^%s*(.-)%s*$"):upper()
    if name ~= "" and not seen[name] then names[#names + 1], seen[name] = name, true end
  end
  local h, gap, cx, cy = Kit.textHeight("micro") + 8 * m.s, 4 * m.s, x, y
  for _, name in ipairs(names) do
    local bw = math.min(w, Kit.textWidth("micro", name) + 16 * m.s)
    if cx > x and cx + bw > x + w then cx, cy = x, cy + h + gap end
    local color = TYPE_COLORS[name] or PAL.raised
    if not measure then
      Kit.tag(cx, cy, bw, h, name, color, {
        fill = true, bold = true, ink = (color == PAL.yellow or color == PAL.green) and PAL.inverse or PAL.heading,
      })
    end
    cx = cx + bw + gap
  end
  return #names == 0 and 0 or cy + h - y
end

local function detail(imp, s, x, y, w, m, compact, inspectOnly)
  local entry, pad = s.inspect, 12 * m.s
  local gap = 6 * m.s
  if not entry then
    local h = compact and 58 * m.s or 304 * m.s
    panel(x, y, w, h)
    if not compact then
      Icons.draw("package", x + (w - 64 * m.s) / 2, y + 54 * m.s, 64 * m.s, PAL.muted, 0.65)
    end
    Kit.textWrapped("small", Strings("Select a Pokémon to see it here."), x + pad,
      y + (compact and 12 or 148) * m.s, w - 2 * pad, PAL.muted, 2)
    return h
  end
  local name = entry.external
    and externalSpeciesName(entry.display.national or entry.mon and entry.mon.species, s)
    or tostring(entry.display.species)
  local nickname = entry.display.name ~= entry.display.species and tostring(entry.display.name) or nil
  local size = compact and math.max(128, 108 * m.s) or math.min(w - 2 * pad, 140 * m.s)
  local tw = compact and w - 2 * pad - size - gap or w - 2 * pad
  local item = entry.display.item ~= "" and entry.display.item or Strings("No held item")
  local fieldH = Kit.textHeight("button") + typeBadges(entry.display.types, 0, 0, tw, m, true)
    + Kit.wrapHeight("micro", item, tw, 2) + 3 * gap
  if nickname then fieldH = fieldH + Kit.wrapHeight("micro", nickname, tw, 2) + gap end
  local headerH = 48 * m.s
  local top = headerH + 8 * m.s
  local h = math.max((compact and 166 or 315) * m.s,
    top + (compact and math.max(size, fieldH + gap + Kit.tapMin())
      or size + gap + fieldH + Kit.textHeight("micro") + gap + Kit.tapMin()) + pad)
  if inspectOnly then
    h = compact and top + math.max(size, 3 * m.s + fieldH) + pad or h - Kit.tapMin() - gap
  end
  panel(x, y, w, h, PAL.blue)
  Theme.fillRounded(x + 2, y + 2, w - 4, headerH, PAL.raised, 1, 7)
  local dex = entry.display.national and ("#" .. ("%03d"):format(entry.display.national)) or ""
  local nameH, dexH = Kit.textHeight("button"), Kit.textHeight("micro")
  local headerY = y + 2 + (headerH - nameH - dexH - 2 * m.s) / 2
  Kit.textCenterBold("button", Kit.ellipsize("button", name, w - 2 * pad), x + pad, headerY, w - 2 * pad, PAL.heading)
  Kit.textCenter("micro", dex, x + pad, headerY + nameH + 2 * m.s, w - 2 * pad, PAL.muted)
  local ax = compact and x + pad or x + (w - size) / 2
  local ay = y + top
  Theme.fillRounded(ax, ay, size, size, PAL.bg, 1, 7)
  art(entry, ax, ay, size, false, s)
  local tx = compact and ax + size + gap or x + pad
  local ty = compact and ay + 3 * m.s or ay + size + gap
  Kit.textBold("button", "Lv. " .. tostring(entry.display.level), tx, ty, PAL.heading)
  ty = ty + Kit.textHeight("button") + gap
  ty = ty + typeBadges(entry.display.types, tx, ty, tw, m) + gap
  ty = ty + Kit.textWrapped("micro", item, tx, ty, tw, PAL.text, 2) + gap
  if nickname then ty = ty + Kit.textWrapped("micro", nickname, tx, ty, tw, PAL.heading, 2) + gap end
  if not compact then
    local origin = entry.external and (entry.sourceTitle or "External save")
      or GameVersion.info(entry.version).label
    local sourceLocation = entry.external and entry.origin and entry.origin.location
      and entry.origin.location.label
    Kit.textWrapped("micro", origin .. (sourceLocation and " · " .. sourceLocation or "")
      .. (entry.display.egg and " · Egg" or entry.display.shiny and " · Shiny" or ""),
      tx, ty, tw, PAL.muted, 2)
  end
  local by = y + h - Kit.tapMin() - pad
  if not inspectOnly and not entry.external then button(imp, compact and tx or x + pad, by, compact and tw or w - 2 * pad, Kit.tapMin(),
    "summary", "Summary", function() openSummary(s, imp) end) end
  return h
end

local function summary(imp, s, x, y, w, m)
  local entry = s.inspect
  if not entry then return 0 end
  local top, gap = y, 8 * m.s
  local Details = require("src.import.BoxDetails")
  s.summarySection = s.summarySection or "Overview"
  local sectionH = math.max(m.btnH, Kit.tapMin())
  UI.dropdown(imp, x, y, w - sectionH - gap, sectionH, "summary-section", s.summarySection,
    UI.values(Details.SECTIONS, nil, "book-open"), s.summarySection,
    function(value) UI.change(imp, s, "summarySection", value) end, "book-open")
  UI.button(imp, x + w - sectionH, y, sectionH, sectionH, "summary-section-next", "", function()
    local sections, at = Details.SECTIONS, 1
    for i, name in ipairs(sections) do if name == s.summarySection then at = i end end
    UI.change(imp, s, "summarySection", sections[at % #sections + 1])
  end, { face = "invert", icon = "arrow-right" })
  y = y + sectionH + gap
  if w >= 740 * m.s then
    local cardW = math.min(w * .25, 280 * m.s)
    local cardH = detail(imp, s, x, y, cardW, m, false, true)
    local fx, fw = x + cardW + 2 * gap, w - cardW - 2 * gap
    local fieldsH = Details.draw(imp, entry, s.summarySection, fx, y, fw, m)
    y = y + math.max(cardH, fieldsH) + gap
  else
    y = y + detail(imp, s, x, y, w, m, true, true) + gap
    y = y + Details.draw(imp, entry, s.summarySection, x, y, w, m) + gap
  end
  local context = s.inspectKind == "pc" and rowsForPC(s) or rowsForBox(s)
  local neighbors, position = {}, 1
  for _, row in ipairs(context) do
    if row.entry then
      neighbors[#neighbors + 1] = row
      if row.entry == entry then position = #neighbors end
    end
  end
  local navW = (w - 2 * gap) / 3
  button(imp, x + navW + gap, y, navW, m.btnH, "summary-prev", "Previous", function()
    local row = neighbors[position - 1]
    if row then inspectEntry(s, s.inspectKind or "box", row) end
  end, false, position <= 1, "chevron-left")
  button(imp, x, y, navW, m.btnH, "summary-back", "Box", function() UI.change(imp, s, "summary", nil, -1) end)
  button(imp, x + 2 * (navW + gap), y, navW, m.btnH, "summary-next", "Next", function()
    local row = neighbors[position + 1]
    if row then inspectEntry(s, s.inspectKind or "box", row) end
  end, false, position >= #neighbors, "chevron-right")
  return y + m.btnH - top
end

local function boxName(s)
  if s.view ~= "pc" then return s.service.state.boxes[s.box].name end
  if s.pcBox == 0 then return Strings("Party") end
  local source = s.sources[s.sourceIndex]
  local name = s.pcSave and (GameVersion.generation(source.version) == 3
    and s.pcSave.storage and s.pcSave.storage.boxes and s.pcSave.storage.boxes[s.pcBox]
      and s.pcSave.storage.boxes[s.pcBox].name
    or s.pcSave.boxNames and s.pcSave.boxNames[s.pcBox])
  return name or "PC BOX " .. s.pcBox
end

local function changeBox(imp, s, delta)
  if s.view == "pc" then
    local source = s.sources[s.sourceIndex]
    local total = source and source.external
      and (source.generation == 4 and 18 or source.generation == 5 and 24 or source.generation == 8 and 32 or source.adapter == "switch_letsgo" and 40 or 31)
      or source and GameVersion.generation(source.version) == 1 and 12 or 14
    UI.change(imp, s, "pcBox", (s.pcBox + delta) % (total + 1), delta); s.pagePC = 1
  else
    UI.change(imp, s, "box", (s.box - 1 + delta) % Store.BOXES + 1, delta); s.pageBox, s.railFirst = 1, nil
  end
end

local function thumbnail(imp, s, x, y, w, h, m, kind, box)
  local active = s.view == kind and (kind == "pc" or s.box == box)
  local accent = kind == "pc" and PAL.blue or PAL.green
  panel(x, y, w, h, active and accent or nil)
  LV().btn(imp, x, y, w, h, "box-thumb-" .. kind .. "-" .. (box or 0), "", {
    face = "invert", fill = active and PAL.raised or PAL.surface, ring = false,
    action = function()
      if s.view ~= kind then UI.change(imp, s, "view", kind, kind == "pc" and 1 or -1)
      elseif box then UI.change(imp, s, "box", box, box >= s.box and 1 or -1) end
      s.summary = nil; if box then s.box, s.pageBox = box, 1 end
    end,
  })
  if active then Theme.strokeRounded(x + 1, y + 1, w - 2, h - 2, accent, 1, 3, 8) end
  local source = s.sources[s.sourceIndex]
  local label = kind == "pc"
    and (source and (source.external and source.title or GameVersion.info(source.version).label) .. " PC" or "Game PC")
    or s.service.state.boxes[box].name
  Kit.textCenterBold("micro", Kit.ellipsize("micro", label, w - 10), x + 5, y + 5 * m.s, w - 10, active and accent or PAL.heading)
  local entries, occupied, capacity = {}, 0, Store.SLOTS
  if kind == "pc" then
    local source = s.sources[s.sourceIndex]
    local generation = source and (source.generation or GameVersion.generation(source.version))
    capacity = s.pcBox == 0 and 6
      or source and (generation == 3 or source.external) and 30 or 20
    for _, row in ipairs(s.pcRows or {}) do
      if (s.pcBox == 0 and row.where == "party") or row.where == "box" and row.box == s.pcBox then
        entries[row.index] = row.entry; occupied = occupied + 1
      end
    end
  else
    entries = s.service.state.boxes[box].mons
    for _ in pairs(entries) do occupied = occupied + 1 end
  end
  local cols = kind == "pc" and 6 or 10
  local pad, gy = 8 * m.s, y + 27 * m.s
  local cw = (w - 2 * pad) / cols
  local gh = h - 50 * m.s
  local ch = gh / math.ceil(capacity / cols)
  for i = 1, capacity do
    local gx = x + pad + ((i - 1) % cols) * cw
    local yy = gy + math.floor((i - 1) / cols) * ch
    local entry = entries[i]
    if entry then
      local size = math.min(cw, ch)
      art(entry, gx + (cw - size) / 2, yy, size, true, s)
    else
      Theme.fillRounded(gx + cw / 2 - 1, yy + ch / 2 - 1, 2, 2, PAL.line, 0.25, 1)
    end
  end
  Kit.textCenter("micro", occupied .. " / " .. capacity, x, y + h - 20 * m.s, w, PAL.muted)
end

local function boxRail(imp, s, x, y, w, m)
  local gap, h = 8 * m.s, 120 * m.s
  local n = w >= 760 * m.s and 5 or w >= 500 * m.s and 4 or 2
  local storageN = n - 1
  local first = s.railFirst or math.floor((s.box - 1) / storageN) * storageN + 1
  first = math.max(1, math.min(first, Store.BOXES - storageN + 1))
  s.railFirst = first
  Kit.textBold("small", Strings("Your boxes"), x, y, PAL.heading)
  local bw = Kit.tapMin()
  button(imp, x + w - 2 * bw - gap, y, bw, bw, "rail-prev", "",
    function() s.railFirst = math.max(1, first - storageN) end, false, first == 1, "chevron-left")
  button(imp, x + w - bw, y, bw, bw, "rail-next", "",
    function() s.railFirst = math.min(Store.BOXES - storageN + 1, first + storageN) end,
    false, first + storageN > Store.BOXES, "chevron-right")
  y = y + bw + gap
  local tw = (w - (n - 1) * gap) / n
  thumbnail(imp, s, x, y, tw, h, m, "pc")
  for i = 1, storageN do thumbnail(imp, s, x + i * (tw + gap), y, tw, h, m, "box", first + i - 1) end
  return bw + gap + h + gap
end

local function locations(s, pc, party)
  local options = {}
  if pc then
    local source = s.sources[s.sourceIndex]
    local total = source and source.external
      and (source.generation == 4 and 18 or source.generation == 5 and 24 or source.generation == 8 and 32 or 31)
      or source and GameVersion.generation(source.version) == 1 and 12 or 14
    if party then options[#options + 1] = { id = 0, label = "Party", icon = "users" } end
    for b = 1, total do options[#options + 1] = { id = b, label = "PC box " .. b, icon = "monitor" } end
  else
    for b, box in ipairs(s.service.state.boxes) do
      local n = 0; for _ in pairs(box.mons) do n = n + 1 end
      options[#options + 1] = { id = b, label = box.name .. " · " .. n .. "/60", icon = "package" }
    end
  end
  return options
end

local function controls(imp, s, x, y, w, m, gridW)
  local gap, h = 6 * m.s, math.max(Kit.tapMin(), 32 * m.s)
  local kind = s.view == "pc" and "pc" or "box"
  local selection = kind == "pc" and s.selectedPC or s.selectedBox
  local source, n = s.sources[s.sourceIndex], count(selection)
  local top = y
  local target = kind == "pc" and s.service.state.boxes[s.box].name
    or (s.pcBox == 0 and "Choose a PC box" or "PC box " .. s.pcBox)
  local game = source and (source.external and source.title or GameVersion.info(source.version).label) or "game"
  UI.dropdown(imp, x, y, w, h, "transfer-target", "To: " .. (kind == "box" and game .. " · " or "") .. target,
    locations(s, kind == "box", source and source.external and source.adapter == "switch_swsh"), kind == "pc" and s.box or s.pcBox, function(value)
      if kind == "pc" then s.box, s.railFirst = value, nil else s.pcBox = value end
    end, kind == "pc" and "package" or "monitor")
  y = y + h + gap
  local label = kind == "pc"
    and ((isWritableExternal(source) and "Move %d to Box"
      or source and source.external and "Copy %d to Box" or "Store %d in Box"):format(n))
    or ((source and source.external and isWritableExternal(source) and "Move %d to save" or "Send %d to game"):format(n))
  local compact = w < 560 * m.s
  local multiW, selectW = 86 * m.s, 145 * m.s
  local primaryW = compact and w - multiW - gap or w - multiW - selectW - h - 3 * gap
  button(imp, x, y, primaryW, h, kind == "pc" and "deposit" or "withdraw", label, function()
    local refs = selected(selection)
    local function transfer(repair)
      perform(imp, function()
        if kind == "pc" and source and source.external then
          local dex = require("src.save_convert.ExternalDex").load(s.service.fs)
          local indexed = dex and dex.sources[source.externalId]
          if not indexed then return nil, "That scanned save is no longer indexed." end
          local envelopes = {}
          for _, ref in ipairs(refs) do
            local record = indexed.records[ref.key]
            if not record then return nil, "A selected save Pokémon is missing." end
            local envelope, why = require("src.save_convert.TransferRecord").fromIndexed(record)
            if not envelope then return nil, why end
            envelopes[#envelopes + 1] = envelope
          end
          local deposited, why = s.service:depositExternal(envelopes, s.box)
          if not deposited then return nil, why end
          if isWritableExternal(source) then
            local removals = {}
            for _, ref in ipairs(refs) do
              local record = indexed.records[ref.key]
              removals[#removals + 1] = {
                recordData = record.mon.recordData, location = record.location,
              }
            end
            local moved, writeWhy
            if source.adapter == "switch_swsh" then
              moved, writeWhy = require("src.save_convert.Gen8Save").writeFile(
                source.path, { remove = removals })
            else
              moved, writeWhy = require("src.save_convert.ExternalSave").writeFile(
                source.adapter, source.path, { remove = removals })
            end
            if not moved then
              return nil, "Copied to Home, but the source save was left unchanged: " .. tostring(writeWhy)
            end
            local indexedRemoved, indexWhy = removeExternalIndexRecords(s, source, refs)
            if not indexedRemoved then
              return nil, "The Pokémon moved out of the source save, but G1R could not update its listing: " .. tostring(indexWhy)
            end
            return true
          end
          return true
        end
        if kind == "pc" then return s.service:deposit(source, refs, s.box, s.pcBody, repair) end
        local moved, why = s.service:withdraw(source, refs, s.pcBox, repair)
        if not moved then return nil, why end
        if source and isWritableExternal(source) then
          local refreshed, refreshWhy = refreshExternalIndex(s, source)
          if not refreshed then return true, "Moved to save and updated Home; refresh its save index: " .. tostring(refreshWhy) end
        end
        return true
      end, source and isWritableExternal(source)
          and (kind == "pc" and "Moved Pokémon from save to Home Box." or "Moved Pokémon to save; Home Box updated.")
        or (source and source.external and "Copied Pokémon into Home Box."
        or (repair and (kind == "pc" and "Pokémon repaired and deposited." or "Pokémon repaired and withdrawn.")
        or (kind == "pc" and "Pokémon deposited." or "Pokémon withdrawn."))))
    end
    if source and source.external then
      if kind == "box" and (source.generation == 4 or source.generation == 5 or source.generation == 6) then
        local warnings = {}
        for _, ref in ipairs(refs) do
          local entry = Store.at(s.service.state, ref.box, ref.slot)
          local forwardExternalRoute = entry and ((entry.generation == 4 and source.generation == 5)
            or (entry.generation == 5 and source.generation == 6)
            or (entry.generation == 4 and source.generation == 6)
            or (entry.generation == 5 and source.generation == 4))
          if forwardExternalRoute and entry.external and entry.mon
              and entry.mon.recordFormat == "pk136" and type(entry.mon.recordData) == "string" then
            local raw = (entry.mon.recordData:gsub("%x%x", function(pair)
              return string.char(tonumber(pair, 16))
            end))
            local mon = require("src.save_convert.Gen45Pokemon").decode(raw)
            if mon then
              if entry.generation == 5 and source.generation == 4 then
                warnings[#warnings + 1] = "This is a G1R-only return; Black/White cannot transfer Pokémon to Gen 4."
                if mon.species > 493 then
                  warnings[#warnings + 1] = "Species introduced after Gen 4 cannot be stored in Platinum / HeartGold / SoulSilver."
                end
                if (raw:byte(67) or 0) % 2 == 1 then
                  warnings[#warnings + 1] = "Gen 5 Hidden Abilities cannot be stored in Gen 4; this Pokémon will be refused."
                end
                local hasNewMove = false
                for _, move in ipairs(mon.moves or {}) do
                  if move >= 468 then hasNewMove = true; break end
                end
                if hasNewMove then warnings[#warnings + 1] = "Moves introduced in Gen 5 will be removed." end
              end
              if (entry.generation == 5 or entry.generation == 4) and source.generation == 6 then
                if entry.generation == 5 then
                  warnings[#warnings + 1] = "Friendship will be set to 70 by this converter."
                end
                local evNames = { "HP", "Attack", "Defense", "Speed", "Special Attack", "Special Defense" }
                local evValues = { mon.evs and mon.evs.hp, mon.evs and mon.evs.atk,
                  mon.evs and mon.evs.def, mon.evs and mon.evs.spe,
                  mon.evs and mon.evs.spa, mon.evs and mon.evs.spd }
                local capped = {}
                for stat, value in ipairs(evValues) do
                  if (tonumber(value) or 0) > 252 then capped[#capped + 1] = evNames[stat] end
                end
                if #capped > 0 then
                  warnings[#warnings + 1] = "EVs above 252 will be capped: " .. table.concat(capped, ", ") .. "."
                end
                warnings[#warnings + 1] = "The ability slot may be normalized to match Gen 6 data."
                warnings[#warnings + 1] = "Gen 5 ribbons and handler details are not carried into the new record."
              end
              if (tonumber(mon.heldItem) or 0) > 0 then
                warnings[#warnings + 1] = mon.heldItem == 229
                  and "Everstone will be removed." or ("Held item #%d will be removed."):format(mon.heldItem)
              end
              if entry.generation == 4 and (source.generation == 5 or source.generation == 6) and mon.species == 493
                  and (raw:byte(65) or 0) > 7 then
                warnings[#warnings + 1] = "Arceus will change to its Normal form."
              end
              if entry.generation == 4 and (source.generation == 5 or source.generation == 6) then
                warnings[#warnings + 1] = "Friendship will reset to 70."
                warnings[#warnings + 1] = "Met location will become Poké Transfer."
                local blocked = { [15] = true, [19] = true, [57] = true, [70] = true,
                  [127] = true, [249] = true, [250] = true, [431] = true, [432] = true }
                local removed = false
                for _, move in ipairs(mon.moves or {}) do
                  if blocked[move] then removed = true; break end
                end
                if removed then warnings[#warnings + 1] = "Gen 4 HM moves that Gen 5 cannot accept will be removed." end
              end
            end
          end
        end
        if #warnings > 0 then
          local options = {}
          for i, warning in ipairs(warnings) do
            options[#options + 1] = { id = "warning-" .. i, label = warning,
              icon = "triangle-alert", disabled = true }
          end
          options[#options + 1] = { id = "confirm", label = "Transfer with these changes", icon = "arrow-right" }
          options[#options + 1] = { id = "cancel", label = "Cancel", icon = "x" }
          UI.open(imp, source.generation == 5 and "Review transfer to Gen 5"
            or source.generation == 4 and "Review return to Gen 4" or "Review transfer to Gen 6", options, nil,
            function(id) if id == "confirm" then transfer(false) end end)
          return
        end
      end
      return transfer(false)
    end
    local illegal = s.service:audit(source, refs, kind)
    if #illegal == 0 then return transfer(false) end
    local options = {}
    for _, row in ipairs(illegal) do
      local fixes = {}
      for _, fix in ipairs(row.fixes) do fixes[#fixes + 1] = fix.label end
      options[#options + 1] = { id = "info-" .. #options, label = tostring(row.name) .. ": " .. table.concat(fixes, ", "),
        icon = "triangle-alert", disabled = true }
    end
    options[#options + 1] = { id = "repair", label = kind == "pc" and "Repair and store" or "Repair and send", icon = "check" }
    options[#options + 1] = { id = "cancel", label = "Cancel", icon = "x" }
    UI.open(imp, #illegal == 1 and "Repair illegal Pokémon?" or ("Repair %d illegal Pokémon?"):format(#illegal),
      options, nil, function(id) if id == "repair" then transfer(true) end end)
  end, true, n == 0 or not source or kind == "box" and (source.external and not isWritableExternal(source)))
  button(imp, x + primaryW + gap, y, 86 * m.s, h, "multi", "Multi",
    function() s.multi = s.multi == false end, s.multi ~= false)
  local bx = x + primaryW + multiW + 2 * gap
  if compact then y = y + h + gap; bx = x end
  local clearW = h
  button(imp, bx, y, compact and w - clearW - gap or selectW, h, "select-visible", "Select visible", function()
    local rows, first, last = visibleRows(s, kind, gridW, m)
    for i = first, last do
      local row = rows[i]
      if row.entry then
        local key = kind == "pc" and row.key or row.box .. ":" .. row.slot
        selection[key] = kind == "pc" and { where = row.where, box = row.box, index = row.index }
          or { box = row.box, slot = row.slot }
      end
    end
    s.multi = true
  end)
  button(imp, x + w - clearW, y, clearW, h, "clear-selection", "", function()
    s.selectedPC, s.selectedBox = {}, {}
  end, false, count(s.selectedPC) + count(s.selectedBox) == 0)
  return y + h + gap - top
end

local function drawBody(imp, s, x, y, w, _, m)
  s.view = s.view or "box"
  local top, gap, pad = y, 8 * m.s, 10 * m.s
  local rowH = math.max(Kit.tapMin(), 32 * m.s)
  Kit.textBold("button", Strings(s.summary and "SUMMARY" or "BOX"), x, y, PAL.heading)
  if s.service then
    Kit.textRight("small", ("%d / %d"):format(Store.count(s.service.state), Store.BOXES * Store.SLOTS), x + w, y + 3, PAL.muted)
  end
  y = y + Kit.textHeight("button") + gap
  if s.notice and not s.service then y = y + Kit.textWrapped("small", Strings(s.notice), x, y, w, PAL.red, 3) + gap end
  local queryAffectsPage = not s.summary and (not s.toolsPage or s.toolsPage=="List"
    or s.toolsPage=="Filters" or s.toolsPage=="Showcase"
    or s.toolsPage=="Arrange" and s.arrangeSection=="Move")
  if queryAffectsPage and s.query and s.query ~= "" then
    local filtered = s.filterQuery == s.query
    local label = filtered and "Filters applied" or ("Search: " .. s.query)
    Icons.draw(filtered and "list-filter" or "search", x, y, 14 * m.s, PAL.blue, 1)
    Kit.text("micro", Kit.ellipsize("micro", label, w - 24 * m.s), x + 22 * m.s, y, PAL.muted)
    y = y + Kit.textHeight("micro") + gap
  end
  if s.service and s.summary then return y - top + summary(imp, s, x, y, w, m) end
  local source = s.sources[s.sourceIndex]
  local wide = w >= 740 * m.s
  local tools = require("src.import.BoxTools")
  local inlineTools = wide and s.service and not s.summary
  local sourceW = inlineTools and (w - gap) * .58 or w
  local headerH = inlineTools and math.max(m.btnH, rowH) or rowH
  local options = {}; for i, save in ipairs(s.sources) do options[i] = { id = i, label = save.label, icon = "gamepad-2" } end
  UI.dropdown(imp, x, y, sourceW - headerH - gap, headerH, "choose-save", source and "Save: " .. source.label or "Choose a save",
    options, s.sourceIndex, function(index)
      if index == s.sourceIndex then return end
      s.sourceUserSelected = true
      UI.change(imp, s, "sourceIndex", index)
      s.pcBox, s.pagePC, s.selectedPC, s.movingPC = 1, 1, {}, nil
      if s.inspectKind == "pc" then s.inspect, s.inspectKind, s.inspectRef = nil, nil, nil end
      if not s.toolsPage then s.view = "pc" end
      readPC(s)
    end, "gamepad-2")
  button(imp, x + sourceW - headerH, y, headerH, headerH, "reload", "", function() BoxPanel.refresh(imp) end)
  if not s.service then return y + headerH - top end
  if inlineTools then tools.navigation(imp, s, x + sourceW + gap, y, w - sourceW - gap, m) end
  y = y + headerH + gap
  local toolsH, toolsPage = tools.draw(imp, s, x, y, w, m, {
    button = button, perform = perform, selected = selected, selectEntry = selectEntry,
    openSummary = function(target) openSummary(target, imp) end,
    navigationDone = inlineTools,
  })
  y = y + toolsH
  if toolsPage then return y - top end
  local optionW = 112 * m.s
  local qx, qy, qw = x, y, w - optionW - 2 * rowH - 3 * gap
  local query = Kit.textfield("box-search", qx, qy, qw, rowH, s.query, Strings("Search Pokémon"))
  if query ~= s.query then s.query, s.pageBox, s.pagePC = query, 1, 1 end
  UI.button(imp, x + qw + gap, y, rowH, rowH, "sort", "", function()
    local tools = require("src.import.BoxTools")
    UI.open(imp, "Sort", UI.values(tools.SORTS, tools.SORT_LABELS, "arrow-up-down"), s.sort,
      function(value) s.sort, s.pageBox = value, 1 end)
  end, { icon = "arrow-up-down" })
  UI.button(imp, x + qw + rowH + 2 * gap, y, rowH, rowH, "filters", "", function()
    UI.change(imp, s, "toolsPage", "Filters")
  end, { icon = "list-filter" })
  local actionOptions = {
    { label = "Load scanned save inventory", icon = "folder-open", action = function()
      local remembered = require("src.import.PokedexCollection").lastInventoryPath()
      require("src.import.BoxPrompt").open(imp, "Scan inventory JSON path",
        remembered, 512, function(path)
          path = (path or ""):gsub("^%s+", ""):gsub("%s+$", "")
          if path == "" then return end
          local file, openError = require("src.core.SaveData").openNative(path, "rb")
          if not file then
            s.notice, s.noticeKind = "Could not open that inventory file: " .. tostring(openError), "error"
            return
          end
          local size = file:seek("end")
          if not size or size > 4 * 1024 * 1024 then
            file:close()
            s.notice, s.noticeKind = "The inventory file is empty or larger than 4 MB.", "error"
            return
          end
          file:seek("set", 0)
          local body = file:read("*a")
          file:close()
          local inventory, decodeError = require("src.link.Json").decode(body, 4 * 1024 * 1024)
          if type(inventory) ~= "table" then
            s.notice, s.noticeKind = "Could not read the scanner JSON: " .. tostring(decodeError), "error"
            return
          end
          local ok, countOrError = require("src.import.PokedexCollection").importInventory(inventory, path)
          if not ok then
            s.notice, s.noticeKind = tostring(countOrError), "error"
            return
          end
          BoxPanel.refresh(imp)
          local refreshed = imp._boxState
          if refreshed then
            local swordPath, swordCount
            for _, scanned in ipairs(inventory.saves or {}) do
              if scanned.generation == 8 and type(scanned.source_save) == "string" then
                swordPath, swordCount = scanned.source_save, #(scanned.pokemon or {})
                break
              end
            end
            if swordPath then
              for index, source in ipairs(refreshed.sources) do
                if source.external and source.path == swordPath then
                  refreshed.sourceIndex, refreshed.view = index, "pc"
                  refreshed.pcBox, refreshed.pagePC, refreshed.selectedPC = 1, 1, {}
                  readPC(refreshed)
                  break
                end
              end
            end
            refreshed.notice, refreshed.noticeKind = swordPath
              and ("Sword / Shield save selected · %d Pokémon found."):format(swordCount or 0)
              or ("Loaded %d scanned Pokémon into the save picker."):format(countOrError), "ok"
          end
        end)
    end },
    { label = "Rename this Box", icon = "pencil", action = function()
      require("src.import.BoxPrompt").open(imp, "Box name", s.service.state.boxes[s.box].name, 32,
        function(value) perform(imp, function() return s.service:rename(s.box, value) end, "Box renamed.") end)
    end },
    { label = "Select whole Box", icon = "check", action = function()
      s.selectedBox, s.multi = {}, true
      for slot in pairs(s.service.state.boxes[s.box].mons) do s.selectedBox[s.box .. ":" .. slot] = { box = s.box, slot = slot } end
    end },
    { label = "Box theme", icon = "paintbrush", action = function()
      local box = s.service.state.boxes[s.box]
      local options = UI.values(Store.THEMES, nil, "paintbrush")
      for _, option in ipairs(options) do option.disabled = option.id == "Showcase" and not box.wallpaper end
      for index, stage in pairs(s.service.state.stages or {}) do
        options[#options + 1] = { label = "Stage " .. index .. " · " .. stage.name, icon = "paintbrush", action = function()
          perform(imp, function() return s.service:exportStage(index, s.box) end, "Showcase wallpaper saved.")
        end }
      end
      UI.open(imp, "Box theme", options, box.theme or "Launcher", function(theme)
        perform(imp, function() return s.service:theme(s.box, theme, theme == "Showcase" and box.wallpaper or nil) end, "Theme saved.")
      end)
    end },
  }
  UI.dropdown(imp, x + w - optionW, y, optionW, rowH, "options", "Options", actionOptions, nil, nil, "ellipsis")
  y = qy + rowH + gap
  local kind = s.view == "pc" and "pc" or "box"
  local selection = kind == "pc" and s.selectedPC or s.selectedBox
  local mainY = y
  local detailW = wide and math.min(w * 0.22, 230 * m.s) or w
  local gx, gw = wide and x + detailW + gap or x, wide and w - detailW - gap or w
  local detailH
  if wide then detailH = detail(imp, s, x, y, detailW, m, false)
  else y = y + detail(imp, s, x, y, w, m, true) + gap end
  local stageY = y
  local gridW = gw - 2 * pad
  local rows, first, last = visibleRows(s, kind, gridW, m)
  local cols, cg, _, ch, perPage = gridMetrics(gridW, m)
  local gridH = math.max(1, math.ceil((last - first + 1) / cols)) * (ch + cg)
  if #rows > perPage then gridH = gridH + Kit.tapMin() + cg end
  local stageH = 2 * pad + (wide and rowH + gap or 2 * (rowH + gap)) + gridH
  panel(gx, stageY, gw, stageH, kind == "box" and PAL.green or PAL.blue)
  if kind == "box" then
    require("src.box.Themes").draw(s.service.state.boxes[s.box], gx + pad, stageY + pad,
      gw - 2 * pad, stageH - 2 * pad, m.s)
  end
  local tabW = wide and 140 * m.s or (gw - 2 * pad - gap) / 2
  button(imp, gx + pad, y + pad, tabW, rowH, "view-box", "Box storage", function() UI.change(imp, s, "view", "box", -1) end, kind == "box")
  button(imp, gx + pad + tabW + gap, y + pad, tabW, rowH, "view-pc", "Game PC", function() UI.change(imp, s, "view", "pc", 1) end, kind == "pc")
  local selectorX, selectorW = gx + pad, gridW
  if wide then selectorX = selectorX + 2 * (tabW + gap); selectorW = gridW - 2 * (tabW + gap) end
  local selectorY = y + pad + (wide and 0 or rowH + gap)
  local movingKey = kind == "pc" and "movingPC" or "moving"
  if s[movingKey] or count(selection) > 0 then
    local moving = s[movingKey]
    local moveW = math.min(150 * m.s, selectorW * .3)
    if moving then
      local glow = 0.45 + 0.4 * math.sin(Kit.time * 5)
      Theme.strokeRounded(selectorX - 3, selectorY - 3, moveW + 6, rowH + 6, PAL.yellow, glow, 3 * m.s)
    end
    button(imp, selectorX, selectorY, moveW, rowH, "move", moving and "Move where?" or "Move", function()
      if s[movingKey] then return end
      s[movingKey] = selected(selection); s.query = ""
      if kind == "box" then s.sort = "slot" end
      s.notice, s.noticeKind = kind == "box" and "Pick the first destination slot. Occupied slots swap back."
        or "Pick a slot. The Pokémon fill that slot and the next free ones.", "info"
    end, moving ~= nil)
    local used = moveW + gap
    if moving then
      local cancelW = math.min(110 * m.s, selectorW * .2)
      LV().btn(imp, selectorX + used, selectorY, cancelW, rowH, "box-move-cancel", Strings("Cancel"), {
        kind = "danger", font = "small", icon = "x",
        action = function() s[movingKey] = nil; UI.toast(imp, nil) end,
      })
      used = used + cancelW + gap
    end
    selectorX, selectorW = selectorX + used, selectorW - used
  end
  local suffix = " · " .. count(selection) .. " selected"
  local titleW = selectorW - 2 * (Kit.tapMin() + 4 * Kit.scale)
  local title = Kit.ellipsize("small", boxName(s), math.max(0, titleW - Kit.textWidth("small", suffix))) .. suffix
  choose(imp, selectorX, selectorY, selectorW, rowH, "active-box", title,
    function() changeBox(imp, s, -1) end, function() changeBox(imp, s, 1) end, function()
      local pc = s.view == "pc"
      UI.open(imp, pc and "Game PC" or "Box storage", locations(s, pc, true), pc and s.pcBox or s.box, function(value)
        UI.change(imp, s, pc and "pcBox" or "box", value)
        s.pageBox, s.pagePC, s.railFirst = 1, 1, nil
      end)
    end)
  y = selectorY + rowH + gap
  grid(imp, s, kind, gx + pad, y, gridW, m)
  y = (wide and math.max(stageY + stageH, mainY + detailH) or stageY + stageH) + gap
  y = y + controls(imp, s, x, y, w, m, gridW)
  y = y + boxRail(imp, s, x, y, w, m)
  return y - top
end

function BoxPanel.draw(imp, x, y, w, h, m)
  local current = state(imp)
  if current.notice and current.service then
    UI.toast(imp, current.notice, current.noticeKind, current.noticeSticky)
    current.notice, current.noticeKind, current.noticeSticky = nil, nil, nil
  end
  local f=imp._boxOrganizerFooter
  if f and imp._boxState==f.s and f.s.toolsPage=="Arrange" then
    Kit.occlude(f.x,f.y-10*m.s,f.w,f.h+20*m.s)
  end
  imp._boxOrganizerFooter = nil
  return UI.pages(imp, state(imp), x, y, w, h, m, drawBody)
end

function BoxPanel.textinput(imp, text)
  if imp._boxPopup then
    if Kit.focus == "box-chooser-filter" then Kit.textinput(text) end
    return true
  end
  if imp.tab ~= "box" or Kit.focus ~= "box-search" then return false end
  Kit.textinput(text)
  return true
end

function BoxPanel.keypressed(imp, key)
  if imp.tab ~= "box" or Kit.focus ~= "box-search" then return false end
  Kit.keypressed(key)
  return true
end

return BoxPanel
