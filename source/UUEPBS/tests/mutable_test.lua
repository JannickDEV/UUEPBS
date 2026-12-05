-- UUEPBS - Mutable character-creator sliders (Scripts/uuepbs_mutable.lua) against a mocked engine.
--   lua mutable_test.lua ../../../mod/UUEPBS/Scripts
-- Checks: the instance is found through the mesh's attached CustomizableSkeletalComponent (and on the
-- actor as a fallback), only float parameters are listed, a slider sets the parameter and regenerates
-- the mesh (throttled while dragging), Reset puts the original back, the game overwriting a value is
-- fought a few times only, and a character that leaves gets its values back.
local dir = arg[1] or "../../../mod/UUEPBS/Scripts"
package.path = dir .. "/?.lua;" .. package.path

local failures = 0
local function check(cond, what)
    if not cond then
        failures = failures + 1
        print("FAIL: " .. what)
    end
end

local nextAddr = 0x1000
local function object(cls, t)
    nextAddr = nextAddr + 0x10
    local addr = nextAddr
    t = t or {}
    t.alive = true
    t.IsValid = function(self) return self.alive end
    t.GetAddress = function() return addr end
    t.GetClass = function()
        return { GetFName = function() return { ToString = function() return cls end } end }
    end
    return t
end
local function fstring(s)
    return { ToString = function() return s end }
end
local function tarray(list)
    return {
        ForEach = function(_, fn)
            for i, v in ipairs(list) do
                fn(i, { get = function() return v end })
            end
        end,
    }
end

-- Customizable Object: three parameters, two of them floats
local co = object("CustomizableObject", {
    params = { "Breast Size", "Skin Colour", "Fat", "Bra_Latex_Roughness" },
    GetParameterCount = function(self) return #self.params end,
    GetParameterName = function(self, i) return fstring(self.params[i + 1]) end,
})
local inst = object("CustomizableObjectInstance", {
    values = { ["Breast Size"] = 0.5, ["Fat"] = 0.2, ["Bra_Latex_Roughness"] = 0.4 },
    sets = 0, updates = 0,
    GetCustomizableObject = function() return co end,
    ContainsFloatParameter = function(self, n) return self.values[n] ~= nil end,
    GetFloatParameterSelectedOption = function(self, n, _) return self.values[n] end,
    SetFloatParameterSelectedOption = function(self, n, v, _)
        self.sets = self.sets + 1
        self.values[n] = v
    end,
    UpdateSkeletalMeshAsync = function(self) self.updates = self.updates + 1 end,
})
local mc = object("CustomizableSkeletalComponent", { GetCustomizableObjectInstance = function() return inst end })
local actor = object("B_GAS_Brittany_C")
local body = object("SkeletalMeshComponent", { AttachChildren = tarray({ mc }), GetOwner = function() return actor end })

-- a game without the Mutable plugin: nothing looked up at all
StaticFindObject = function() return nil end
local said = {}
local M = require("uuepbs_mutable")
M.setup({ say = function(fmt, ...) said[#said + 1] = string.format(fmt, ...) end })
check(M.names(object("A"), {}) == nil and #said == 0, "no Mutable plugin, no lookup")
M._reset_game_check()
StaticFindObject = function() return object("Class") end
said = {}
M.setup({ say = function(fmt, ...) said[#said + 1] = string.format(fmt, ...) end })

local names = M.names(actor, { body }, "player")
check(names and #names == 2 and names[1] == "Breast Size" and names[2] == "Fat", "float shape parameters listed (material finish left out): " .. table.concat(names or {}, ","))
check(#said == 2 and said[2]:find("2 shape parameter") ~= nil, "found once in the log")

local rigs = { { comp = body, actorKey = "player", primary = true } }
local t = 10000

-- nothing wanted: nothing touched
M.apply(rigs, {}, t)
check(inst.sets == 0 and inst.updates == 0, "nothing wanted, nothing set")

-- a slider: set + regenerate
M.apply(rigs, { player = { ["breast size"] = { name = "Breast Size", weight = 0.9 } } }, t)
check(inst.values["Breast Size"] == 0.9 and inst.updates == 1, "slider sets the parameter and regenerates")

-- dragging: set right away, regenerate at most every 350 ms
t = t + 100
M.apply(rigs, { player = { ["breast size"] = { name = "Breast Size", weight = 1.0 } } }, t)
check(inst.values["Breast Size"] == 1.0 and inst.updates == 1, "no second regenerate within 350 ms")
t = t + 300
M.apply(rigs, { player = { ["breast size"] = { name = "Breast Size", weight = 1.0 } } }, t)
check(inst.updates == 2, "regenerated once the throttle passed")
t = t + 1000
M.apply(rigs, { player = { ["breast size"] = { name = "Breast Size", weight = 1.0 } } }, t)
check(inst.updates == 2, "no regenerate without a change")

-- unknown names (real morphs) are not parameters
M.apply(rigs, { player = { ["breast size"] = { name = "Breast Size", weight = 1.0 }, smile = { name = "Smile", weight = 1 } } }, t)
check(inst.values["Smile"] == nil, "a morph name is not set as a parameter")

-- the game writes its own value back: ours again, but only a few times
local fights = 0
for _ = 1, 8 do
    inst.values["Breast Size"] = 0.3
    t = t + 2500
    M.apply(rigs, { player = { ["breast size"] = { name = "Breast Size", weight = 1.0 } } }, t)
    if inst.values["Breast Size"] == 1.0 then
        fights = fights + 1
    end
end
check(fights == 4, "fought the game 4 times, got " .. fights)
check(said[#said]:find("keeps being set") ~= nil, "gave up with a log line")

-- Reset: the original value comes back
t = t + 1000
M.apply(rigs, { player = {} }, t)
check(inst.values["Breast Size"] == 0.5, "reset restores the original value")

-- a character that leaves the list keeps its values and its instance is never called again
M.apply(rigs, { player = { fat = { name = "Fat", weight = 1.5 } } }, t)
check(inst.values["Fat"] == 1.5, "fat set")
local before = inst.sets
t = t + 6000
M.apply({}, {}, t)
check(inst.values["Fat"] == 1.5 and inst.sets == before, "left: forgotten, not touched")

-- the level changes: the instance dies; nothing is called on it, before or after the reset
inst.alive = false
local poisoned = false
for _, f in ipairs({ "GetFloatParameterSelectedOption", "SetFloatParameterSelectedOption", "UpdateSkeletalMeshAsync" }) do
    inst[f] = function() poisoned = true; error("called on a dead instance") end
end
M.apply(rigs, { player = { fat = { name = "Fat", weight = 0.7 } } }, t + 10000)
M.reset()
M.apply(rigs, { player = { fat = { name = "Fat", weight = 0.9 } } }, t + 20000)
check(not poisoned, "a dead instance gets no calls")

-- fallback: the component sits on the actor, not under the mesh; descriptor names when the object lists none
local inst2 = object("CustomizableObjectInstance", {
    values = { Height = 1 },
    GetCustomizableObject = function() return nil end,
    Descriptor = { FloatParameters = tarray({ { ParameterName = fstring("Height") } }) },
    GetFloatParameterSelectedOption = function(self, n) return self.values[n] end,
    SetFloatParameterSelectedOption = function(self, n, v) self.values[n] = v end,
    UpdateSkeletalMeshAsync = function() end,
})
local mc2 = object("CustomizableSkeletalComponent", { CustomizableObjectInstance = inst2 })
local actor2 = object("NPC", { K2_GetComponentsByClass = function() return tarray({ mc2 }) end })
local body2 = object("SkeletalMeshComponent", { AttachChildren = tarray({}), GetOwner = function() return actor2 end })
local n2 = M.names(actor2, { body2 }, "npc")
check(n2 and n2[1] == "Height", "actor component + descriptor fallback")

-- no Mutable at all: nil
local actor3 = object("Plain")
local body3 = object("SkeletalMeshComponent", { AttachChildren = tarray({}), GetOwner = function() return actor3 end })
check(M.names(actor3, { body3 }, "plain") == nil, "no Mutable, no names")

if failures > 0 then
    print(failures .. " mutable test(s) failed")
    os.exit(1)
end
print("mutable tests passed")
