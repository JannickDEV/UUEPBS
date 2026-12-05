-- UUEPBS - Mutable: the game's own character-creator sliders (Unreal's Mutable / Customizable Objects)
--
-- Games built with Mutable (Sensual Adventures - Treasure Island, for example) do not ship their body
-- shapes as morph targets on the visible mesh: a Customizable Object Instance holds float parameters
-- ("Breast Size", "Fat"...) and Mutable bakes them into a freshly generated mesh. The log then shows
-- the base mesh with its morphs for a moment ("Brittany_Mutable_All_Morphs, 31 morphs") and after
-- that a transient "Body_2147..." mesh with none.
--
-- This module finds the instance behind a character's mesh (a CustomizableSkeletalComponent attached
-- to it or on the same actor), lists its float parameters and
-- hands them to the window as extra morph names, so they show up as Body tab sliders, in presets,
-- share codes and undo like any morph. A slider sets the parameter
-- (SetFloatParameterSelectedOption) and Mutable regenerates the mesh (UpdateSkeletalMeshAsync), at
-- most every UPDATE_MS while a slider is dragged. A parameter that leaves the window's list (Reset)
-- gets the value it had before. Material finish parameters (*Metallic, *Roughness...) are left out. The game writing its own value back (loading a save, its own
-- character creator) is noticed and ours is put back, a few times at most.
--
-- Turn it off with Mutable = false in config.lua.

local M = {}

local ctx = nil
local UPDATE_MS = 350 -- Mutable regenerates the whole mesh: no more often than this while dragging
local WATCH_MS = 2000 -- how often set parameters are checked against what the game holds
local MAX_FIGHTS = 5
local MAX_PARAMS = 512

local byActor = {} -- actor address -> { at, instances = { { inst, addr, params = { lower -> name } } } }
local records = {} -- instance address -> { inst, params = { name -> { original, value, fights } }, dirty, last, said }
local lastWatch = 0
local saidFound = {} -- actor address .. names -> true (log once)

local function say(fmt, ...)
    if ctx and ctx.say then
        ctx.say("mutable: " .. fmt, ...)
    end
end

local function chatter(fmt, ...)
    if ctx and ctx.chatter then
        ctx.chatter("mutable: " .. fmt, ...)
    end
end

local function valid(obj)
    local ok, v = pcall(function()
        return obj ~= nil and obj:IsValid()
    end)
    return ok and v == true
end

local function addr(obj)
    local ok, a = pcall(function()
        return obj:GetAddress()
    end)
    return ok and a or nil
end

local function text_of(v)
    if type(v) == "string" then
        return v
    end
    local ok, s = pcall(function()
        return v:ToString()
    end)
    return ok and type(s) == "string" and s or ""
end

local function class_name(obj)
    local ok, s = pcall(function()
        return obj:GetClass():GetFName():ToString()
    end)
    return ok and type(s) == "string" and s or ""
end

local function array_each(arr, fn)
    if arr == nil then
        return
    end
    pcall(function()
        if arr.ForEach then
            arr:ForEach(function(_, elem)
                local e = elem
                pcall(function()
                    if elem.get then
                        e = elem:get()
                    end
                end)
                fn(e)
            end)
        else
            for i = 1, #arr do
                fn(arr[i])
            end
        end
    end)
end

-- The Customizable Object Instance of a CustomizableSkeletalComponent / CustomizableObjectInstanceUsage.
local function instance_of(holder)
    local inst = nil
    pcall(function()
        inst = holder:GetCustomizableObjectInstance()
    end)
    if not valid(inst) then
        pcall(function()
            inst = holder.CustomizableObjectInstance
        end)
    end
    return valid(inst) and inst or nil
end

local function is_holder(obj)
    local c = class_name(obj)
    return c:find("CustomizableSkeletalComponent", 1, true) ~= nil or c:find("CustomizableObjectInstanceUsage", 1, true) ~= nil
end

-- Every distinct instance behind the actor's meshes.
local function find_instances(actor, comps)
    local found, seen = {}, {}
    local function add(holder)
        if not valid(holder) or not is_holder(holder) then
            return
        end
        local inst = instance_of(holder)
        local a = inst and addr(inst)
        if a and not seen[a] then
            seen[a] = true
            found[#found + 1] = inst
        end
    end
    -- 1) attached to the mesh component (the usual setup)
    for _, comp in ipairs(comps) do
        pcall(function()
            array_each(comp.AttachChildren, add)
        end)
    end
    -- 2) anywhere on the actor
    -- (not in games whose profile says the direct component lookup is broken: "WorldMeshSearch")
    if #found == 0 and valid(actor) and not (ctx and ctx.no_component_lookup and ctx.no_component_lookup()) then
        pcall(function()
            local cls = StaticFindObject("/Script/CustomizableObject.CustomizableSkeletalComponent")
            if valid(cls) then
                array_each(actor:K2_GetComponentsByClass(cls), add)
            end
        end)
    end
    -- 3) an instance usage (no component) attached to one of the meshes
    if #found == 0 then
        for _, comp in ipairs(comps) do
            pcall(function()
                local usage = comp.CustomizableObjectInstanceUsage
                if valid(usage) then
                    add(usage)
                end
            end)
        end
    end
    return found
end

-- Float parameter names of an instance: from its Customizable Object's parameter list, else from
-- the instance descriptor's FloatParameters.
local function float_params(inst)
    local names, seen = {}, {}
    local function add(n)
        n = text_of(n)
        if n ~= "" and not seen[n:lower()] and #names < MAX_PARAMS then
            seen[n:lower()] = true
            names[#names + 1] = n
        end
    end
    pcall(function()
        local co = inst:GetCustomizableObject()
        if not valid(co) then
            return
        end
        local count = co:GetParameterCount() or 0
        for i = 0, math.min(count, MAX_PARAMS * 4) - 1 do
            local n = text_of(co:GetParameterName(i))
            if n ~= "" then
                local isFloat = false
                local okC, c = pcall(function()
                    return inst:ContainsFloatParameter(n)
                end)
                if okC and c ~= nil then
                    isFloat = c == true
                else
                    local okT, t = pcall(function()
                        return co:GetParameterTypeByName(n)
                    end)
                    isFloat = okT and tonumber(t) == 3 -- EMutableParameterType::Float
                end
                local multi = false
                pcall(function()
                    multi = co:IsParameterMultidimensional(n) == true
                end)
                if isFloat and not multi then
                    add(n)
                end
            end
        end
    end)
    if #names == 0 then
        pcall(function()
            local d = inst.Descriptor
            local list = d and d.FloatParameters
            array_each(list, function(p)
                pcall(function()
                    add(p.ParameterName)
                end)
            end)
        end)
    end
    return names
end

local function get_param(inst, name)
    local ok, v = pcall(function()
        return inst:GetFloatParameterSelectedOption(name, -1)
    end)
    return ok and tonumber(v) or nil
end

local function set_param(inst, name, v)
    local ok = pcall(function()
        inst:SetFloatParameterSelectedOption(name, v, -1)
    end)
    return ok
end

local function update(inst)
    local ok = pcall(function()
        inst:UpdateSkeletalMeshAsync(true, true)
    end)
    return ok
end

function M.setup(c)
    ctx = c
end

-- Float parameters of the Mutable instance(s) behind `comps` (the actor's meshes), as a list of
-- names. Called by the scan for the primary mesh. Remembers them for apply().
local hasMutable = nil -- the game has the CustomizableObject module (checked once)
local function mutable_game()
    if hasMutable == nil then
        hasMutable = false
        pcall(function()
            hasMutable = valid(StaticFindObject("/Script/CustomizableObject.CustomizableObjectInstance"))
        end)
        if hasMutable then
            say("the game uses Mutable (Customizable Objects): its character creator sliders are listed with the morphs")
        end
    end
    return hasMutable
end

-- Material finish parameters (Belt_Chrome_Metallic, Bra_Latex_Roughness...) are not body shapes.
local SKIP_WORDS = { "metallic", "roughness", "specular", "emissive", "opacity", "glossiness" }
local function skipped(name)
    local l = name:lower()
    for _, w in ipairs(SKIP_WORDS) do
        if l:find(w, 1, true) then
            return true
        end
    end
    return false
end

-- Float parameters of the Mutable instance(s) behind `comps` (the actor's meshes), as a list of
-- names. Called by the scan for the primary mesh with the character's actor key. Remembers them
-- for apply(), which then never has to touch the actor or its meshes.
function M.names(actor, comps, key)
    if not mutable_game() then
        return nil
    end
    key = key or addr(actor)
    if not key or not valid(actor) then
        return nil
    end
    local entry = { instances = {} }
    local all, seen = {}, {}
    for _, inst in ipairs(find_instances(actor, comps)) do
        local params = {}
        for _, n in ipairs(float_params(inst)) do
            if not skipped(n) then
                params[n:lower()] = n
                if not seen[n:lower()] then
                    seen[n:lower()] = true
                    all[#all + 1] = n
                end
            end
        end
        entry.instances[#entry.instances + 1] = { inst = inst, addr = addr(inst), params = params }
    end
    if #entry.instances == 0 then
        byActor[key] = nil
        return nil
    end
    byActor[key] = entry
    local tag = tostring(key) .. "|" .. table.concat(all, ",")
    if not saidFound[tag] then
        saidFound[tag] = true
        say("%d Customizable Object instance(s), %d shape parameter(s)%s", #entry.instances, #all,
            #all > 0 and (": " .. table.concat(all, ", ", 1, math.min(#all, 40)) .. (#all > 40 and ", ..." or "")) or
                " (none: the sliders stay bone-only)")
    end
    return #all > 0 and all or nil
end

-- The level changed (or the game restarted the player): every instance held may be gone. Forget
-- them without touching them; the next scan finds the new ones and apply() sets the values again.
function M.reset()
    byActor, records = {}, {}
end

-- rigs: main.lua's tracked meshes; wanted: actor key -> folded name -> { name, weight }.
-- Only instances found by the last scan of a character that is still tracked are touched, and each
-- is checked with IsValid right before every call (an instance of a level being torn down must never
-- get a function call: that crashed the game in UE4SS). Returns true when something was regenerated.
function M.apply(rigs, wanted, now)
    now = now or 0
    local changed = false
    local live, doneKey = {}, {}
    for _, r in ipairs(rigs or {}) do
        local key = r.actorKey
        local entry = key and byActor[key]
        if entry and not doneKey[key] then
            doneKey[key] = true
            local want = wanted and wanted[key] or {}
            for _, e in ipairs(entry.instances) do
                if e.addr and valid(e.inst) then
                    live[e.addr] = true
                    local rec = records[e.addr]
                    if not rec then
                        rec = { inst = e.inst, params = {}, dirty = false, last = 0 }
                        records[e.addr] = rec
                    end
                    rec.inst = e.inst
                    for folded, w in pairs(want) do
                        local name = e.params[folded]
                        if name and type(w.weight) == "number" then
                            local p = rec.params[name]
                            if not p then
                                p = { original = get_param(e.inst, name), fights = 0 }
                                rec.params[name] = p
                            end
                            if p.value ~= w.weight and set_param(e.inst, name, w.weight) then
                                p.value = w.weight
                                rec.dirty = true
                            end
                        end
                    end
                    for name, p in pairs(rec.params) do
                        if not want[name:lower()] then
                            if p.original ~= nil then
                                set_param(e.inst, name, p.original)
                            end
                            rec.params[name] = nil
                            rec.dirty = true
                        end
                    end
                end
            end
        end
    end
    -- Instances no longer tracked (character dropped, actor gone): forgotten, never called again.
    -- A character that is only dropped from the list keeps the values; Reset first to give them back.
    for a in pairs(records) do
        if not live[a] then
            records[a] = nil
        end
    end
    -- The game put its own value back (save loaded, its character creator): ours again, a few times.
    if now - lastWatch >= WATCH_MS then
        lastWatch = now
        for _, rec in pairs(records) do
            if valid(rec.inst) then
                for name, p in pairs(rec.params) do
                    if p.value ~= nil and p.fights < MAX_FIGHTS then
                        local cur = get_param(rec.inst, name)
                        if cur ~= nil and math.abs(cur - p.value) > 1e-4 then
                            p.fights = p.fights + 1
                            if p.fights == MAX_FIGHTS then
                                say("%s keeps being set by the game; leaving it to the game", name)
                            else
                                set_param(rec.inst, name, p.value)
                                rec.dirty = true
                            end
                        end
                    end
                end
            end
        end
    end
    -- Regenerate the mesh, throttled.
    for _, rec in pairs(records) do
        if rec.dirty and now - rec.last >= UPDATE_MS and valid(rec.inst) then
            rec.dirty = false
            rec.last = now
            if update(rec.inst) then
                changed = true
            elseif not rec.said then
                rec.said = true
                say("UpdateSkeletalMeshAsync failed; parameter changes show when the game rebuilds the character")
            end
        end
    end
    return changed
end

-- For tests / diagnostics.
function M._reset_game_check()
    hasMutable = nil
end

function M._state()
    return byActor, records
end

return M
