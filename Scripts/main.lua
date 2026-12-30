-- Real minutes for Dawn + Day + Twilight + Night, split 3:9:4:8.
local cycleMinutes = 24
local fadeSeconds = 3 -- Set to 0 for immediate transitions.
local moveSkyDiscs = true
local shadowsOnByDefault = true
local discPeakDegrees = 60 -- Maximum elevation above the southern horizon.
local autoStart = true
local clockKey = Key.F3
local config = {nextKey = Key.F5, restoreKey = Key.F6, dawnWeight = 0.25, twilightWeight = 0.20}
local modifiers = {ModifierKey.CONTROL, ModifierKey.SHIFT}
local phases = {
    {name = "Dawn", preset = 1, weight = config.dawnWeight},
    {name = "Day"},
    {name = "Twilight", preset = 4, weight = config.twilightWeight},
    {name = "Night", preset = 4}
}
local session, index = nil, 0

local function log(message)
    print("[ForestCycle] " .. message .. "\n")
end

local function valid(o)
    return o and o:IsValid()
end

-- Linear RGB on the existing sky material. Preserve each native alpha.
local palettes = {
    Dawn = {["Horizon color"] = {1.00, 0.31, 0.085}, ["Zenith Color"] = {0.32, 0.25, 0.42}},
    Twilight = {["Horizon color"] = {0.15, 0.20, 0.40}, ["Zenith Color"] = {0.072, 0.11, 0.27}}
}
local sunsetEntryCap = 1.4
local twilightStarScale = 0.18 -- Fraction of the native Night star brightness.
local tintNames = {"Horizon color", "Zenith Color"}

local function readColor(material, name)
    local c = material:K2_GetVectorParameterValue(FName(name))
    return {R = c.R, G = c.G, B = c.B, A = c.A}
end

local function writeColor(material, name, color)
    material:SetVectorParameterValue(FName(name), color)
    local actual = readColor(material, name)
    for _, channel in ipairs({"R", "G", "B", "A"}) do
        assert(math.abs(actual[channel] - color[channel]) < 0.0001, name .. " readback mismatch")
    end
end

-- Only a live transition schedules callbacks. Cache the sky objects once per phase.
local fade
local channels = {"R", "G", "B", "A"}

local function sameColor(a, b)
    for _, k in ipairs(channels) do
        if math.abs(a[k] - b[k]) > 0.0001 then return false end
    end
    return true
end

local function sampleSky(target)
    if fadeSeconds <= 0 then return nil end
    local material = target.sky.SkyMaterial
    if not valid(material) then return nil end
    local sample = {material=material, night=target.night, colors={}}
    for _, name in ipairs(tintNames) do sample.colors[name] = readColor(material, name) end
    sample.weight = target.night.bEnabled and target.night.BlendWeight or 0
    return sample
end

local function drawFade(f, t)
    -- Drop any channel the game has taken back, especially during automatic Day.
    for _, name in ipairs(tintNames) do
        local last = f.last[name]
        if last and valid(f.to.material) then
            if sameColor(readColor(f.to.material, name), last) then
                local color = {}
                for _, k in ipairs(channels) do
                    local a, b = f.from.colors[name][k], f.to.colors[name][k]
                    color[k] = a + (b-a)*t
                end
                f.to.material:SetVectorParameterValue(FName(name), color)
                f.last[name] = color
            else
                f.last[name] = nil
            end
        end
    end
    if f.lastWeight and valid(f.to.night) and f.to.night.bEnabled then
        if math.abs(f.to.night.BlendWeight - f.lastWeight) < 0.0001 then
            f.lastWeight = f.from.weight + (f.to.weight-f.from.weight)*t
            f.to.night.BlendWeight = f.lastWeight
        else
            f.lastWeight = nil
        end
    end
end

local function finishFade()
    local f = fade
    fade = nil
    if f then drawFade(f, 1) end
end

local function beginFade(before, target, gameplay, state, phase)
    if not before then return end
    local after = sampleSky(target)
    if not after or not valid(before.material) or before.material:GetAddress() ~= after.material:GetAddress() then return end
    local f = {from=before, to=after, last={}, started=gameplay:GetRealTimeSeconds(state)}
    for _, name in ipairs(tintNames) do f.last[name] = after.colors[name] end
    if phase == "Twilight" then
        -- At the preset switch, keep only the departing brightness. Replaying
        -- Day's cyan under the new exposure produced a green first frame.
        for _, name in ipairs(tintNames) do
            local c, sunset = before.colors[name], after.colors[name]
            local dayY = 0.2126*c.R + 0.7152*c.G + 0.0722*c.B
            local sunsetY = 0.2126*sunset.R + 0.7152*sunset.G + 0.0722*sunset.B
            local y = math.max(0, math.min(dayY, sunsetEntryCap * sunsetY))
            -- Enter on a muted afternoon blue before fading toward blue-violet.
            local r, g, b = 0.77, 1.01, 1.44
            if name == "Zenith Color" then r, g, b = 0.70, 0.96, 1.56 end
            local scale = y / (0.2126*r + 0.7152*g + 0.0722*b)
            c.R, c.G, c.B = r*scale, g*scale, b*scale
        end
    elseif phase ~= "Day" and after.night.bEnabled then
        f.lastWeight = after.weight
    end
    fade = f
    drawFade(f, 0)
    local function tick()
        if fade ~= f then return end
        local ok, err = pcall(function()
            if not valid(state) then finishFade(); return end
            local t = math.min(1, math.max(0, (gameplay:GetRealTimeSeconds(state)-f.started)/fadeSeconds))
            drawFade(f, t*t*(3-2*t))
            if t >= 1 then fade = nil; return end
            ExecuteInGameThreadWithDelay(75, tick)
        end)
        if not ok then
            log("Phase fade error: " .. tostring(err))
            local fixed, why = pcall(finishFade)
            if not fixed then log("Fade cleanup error: " .. tostring(why)) end
        end
    end
    ExecuteInGameThreadWithDelay(75, tick)
    log(string.format("%s visual fade: %g seconds", phase, fadeSeconds))
end

local function setStars(material, value)
    local name = FName("Stars brightness")
    material:SetScalarParameterValue(name, value)
    local actual = material:K2_GetScalarParameterValue(name)
    assert(math.abs(actual - value) < 0.0001, "Stars brightness readback mismatch")
    return actual
end

local function undoTint()
    local tint = session.tint
    if not tint then return end
    if valid(tint.material) then
        for _, name in ipairs(tintNames) do
            writeColor(tint.material, name, tint.original[name])
        end
        if tint.stars ~= nil then
            log("Restored Stars brightness=" .. setStars(tint.material, tint.stars))
        end
        log("Restored native horizon and zenith colors (readback verified)")
    end
    session.tint = nil
end

local function applyTint(phase)
    local palette = palettes[phase]
    local mesh, material = session.sky.SkySphereMesh, session.sky.SkyMaterial
    assert(valid(mesh) and valid(material) and material:IsA("/Script/Engine.MaterialInstanceDynamic"),
        "Dynamic sky material unavailable")
    local assigned = mesh:GetMaterial(0)
    assert(valid(assigned) and assigned:GetAddress() == material:GetAddress(), "Sky material slot changed")
    local original = {}
    for _, name in ipairs(tintNames) do original[name] = readColor(material, name) end
    session.tint = {material = material, original = original}
    for _, name in ipairs(tintNames) do
        local rgb = palette[name]
        writeColor(material, name, {R = rgb[1], G = rgb[2], B = rgb[3], A = original[name].A})
    end
    if phase == "Twilight" then
        local stars = material:K2_GetScalarParameterValue(FName("Stars brightness"))
        if type(stars) == "number" and stars > 0 then
            session.tint.stars = stars
            local actual = setStars(material, stars * twilightStarScale)
            log("Twilight Stars brightness: " .. stars .. " -> " .. actual)
        else
            log("Twilight Stars brightness unavailable or already dark; skipped")
        end
    end
    log(phase .. " sky tint applied (readback verified)")
end

local shaftAsset = "NiagaraSystem /Game/Art/Vfx/Niagaras/Environment/NS_LightShaft.NS_LightShaft"

-- Read the component's reflected user parameter store. Only the typed Niagara setter writes.
local function shaftColor(component)
    local store = component.OverrideParameters
    local offset
    store.SortedParameterOffsets:ForEach(function(_, entry)
        local variable = entry:get()
        if variable.Name:ToString() == "User.Color" then offset = variable.Offset end
    end)
    local bytes = store.ParameterData
    assert(type(offset) == "number" and offset >= 0 and offset + 16 <= #bytes, "User.Color unavailable")
    local data = {}
    for i = 1, 16 do data[i] = string.char(bytes[offset + i]) end
    local r, g, b, a = string.unpack("<ffff", table.concat(data))
    for _, value in ipairs({r, g, b, a}) do assert(math.abs(value) < math.huge, "Invalid shaft color") end
    return {R = r, G = g, B = b, A = a}
end

local function isForestShaft(c)
    if not valid(c) then return false end
    local asset = c.Asset
    return valid(asset) and asset:GetFullName() == shaftAsset
end

local function restoreShafts()
    for _, entry in ipairs(session.shafts or {}) do
        local c = entry.component
        if isForestShaft(c) then
            if entry.color then
                c:SetVariableLinearColor(FName("User.Color"), entry.color)
            else
                c:SetVisibility(true, false)
            end
        end
    end
    session.shafts = nil
end

local engine
local function viewportWorld()
    if not valid(engine) then engine = FindFirstOf("GameEngine") end
    if valid(engine) and valid(engine.GameViewport) then return engine.GameViewport.World end
end

-- Only this cooked rest-spot class owns the sunning interaction.
local sunningClass = "BP_Interactable_Sleep_Sunspot_C"
local sunningEffect = "NiagaraSystem /Game/Art/Vfx/Niagaras/GameplayElements/NS_GPE_SunSpot.NS_GPE_SunSpot"
local function updateSunningSpots()
    local world = viewportWorld()
    local primitive = StaticFindObject("/Script/Engine.PrimitiveComponent")
    if not valid(world) or not valid(primitive) then return end
    local first = session.sunning == nil
    session.sunning = session.sunning or {}
    local effects, triggers, actors = 0, 0, 0
    for _, actor in ipairs(FindAllOf(sunningClass) or {}) do
        local ownerWorld = valid(actor) and actor:GetWorld()
        if valid(ownerWorld) and ownerWorld:GetAddress() == world:GetAddress() then
            actors = actors + 1
            actor:K2_GetComponentsByClass(primitive):ForEach(function(_, value)
                local c = value:get()
                if not valid(c) then return end
                local id = c:GetAddress()
                local entry = session.sunning[id]
                if entry and valid(entry.component) then return end
                if c:IsA("/Script/Niagara.NiagaraComponent") then
                    if valid(c.Asset) and c.Asset:GetFullName() == sunningEffect and c.bVisible then
                        session.sunning[id] = {component=c, effect=true}
                        c:SetVisibility(false, false)
                        if not c.bVisible then effects = effects + 1 end
                    end
                elseif c:GetCollisionEnabled() ~= 0 and c:GetGenerateOverlapEvents()
                    and c:GetCollisionResponseToChannel(2) == 1 then
                    -- Pawn overlap -> ignore. Solid surfaces on the spot retain their blocking response.
                    session.sunning[id] = {component=c}
                    c:SetCollisionResponseToChannel(2, 0)
                    if c:GetCollisionResponseToChannel(2) == 0 then triggers = triggers + 1 end
                end
            end)
        end
    end
    if first or effects + triggers > 0 then
        log(string.format("Night sunning spots: %d actors, %d sunlight effects hidden, %d pawn overlaps disabled", actors, effects, triggers))
    end
end

local function restoreSunningSpots()
    if not session.sunning then return end
    local effects, triggers = 0, 0
    for _, entry in pairs(session.sunning) do
        local c = entry.component
        if valid(c) then
            if entry.effect then
                if not c.bVisible then c:SetVisibility(true, false) end
                if c.bVisible then effects = effects + 1 end
            elseif c:GetCollisionResponseToChannel(2) == 0 then
                c:SetCollisionResponseToChannel(2, 1)
                if c:GetCollisionResponseToChannel(2) == 1 then triggers = triggers + 1 end
            end
        end
    end
    session.sunning = nil
    log(string.format("Restored sunning spots: %d sunlight effects, %d pawn overlaps", effects, triggers))
end

local function updateShafts(phase)
    if phase ~= "Twilight" and phase ~= "Night" then return end
    local world = viewportWorld()
    assert(valid(world), "Viewport world unavailable")
    session.shafts = {}
    local skipped = 0
    for _, c in ipairs(FindAllOf("NiagaraComponent") or {}) do
        if isForestShaft(c) and c.bVisible == true then
            local ownerWorld = c:GetWorld()
            if valid(ownerWorld) and ownerWorld:GetAddress() == world:GetAddress() then
                if phase == "Twilight" then
                    table.insert(session.shafts, {component = c})
                    c:SetVisibility(false, false)
                else
                    local ok, original = pcall(shaftColor, c)
                    if ok then
                        local peak = math.max(original.R, original.G, original.B)
                        table.insert(session.shafts, {component = c, color = original})
                        c:SetVariableLinearColor(FName("User.Color"), {R=peak, G=peak, B=peak, A=original.A})
                    else
                        skipped = skipped + 1
                        if skipped == 1 then log("Shaft color unavailable: " .. tostring(original)) end
                    end
                end
            end
        end
    end
    log(string.format("%s forest shafts: %d updated, %d skipped", phase, #session.shafts, skipped))
end

local outdoorClans = {ThunderClan="Thunder", ShadowClan="Shadow", RiverClan="River", WindClan="Wind"}
-- Desired stored light color (RGB bytes); intensity and temperature remain game-owned.
local spotColors = {Twilight = {173, 146, 132}, Night = {64, 145, 255}}

local function writeSpotColor(c, rgb, alpha)
    c:SetLightColor({R=rgb[1]/255, G=rgb[2]/255, B=rgb[3]/255, A=alpha/255}, false)
    local v = c.LightColor
    return v.R == rgb[1] and v.G == rgb[2] and v.B == rgb[3] and v.A == alpha
end

local function tintSpots(phase, streamed)
    local rgb = spotColors[phase]
    if not rgb or not session then return end
    local world = viewportWorld()
    local gameplay = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if not valid(world) or not valid(world.GameState) or not valid(session.sky) then return end
    local state = world.GameState
    local stateId = state:GetAddress()
    local skyState = gameplay:GetGameState(session.sky)
    if not valid(skyState) or skyState:GetAddress() ~= stateId or state.CurrentPhase ~= 4 or valid(state.Director) then return end

    session.spots = session.spots or {}
    for address, entry in pairs(session.spots) do
        if not valid(entry.component) then session.spots[address] = nil end
    end
    local applied, refused = 0, 0
    for _, c in ipairs(FindAllOf("SpotLightComponent") or {}) do
        if valid(c) and not session.spots[c:GetAddress()] then
            local label = c:GetFullName()
            local clan, level = label:match("/Game/Art/Maps/Gameplay/Sublevels/Art/(%w+Clan)/[^/]+/([^/.]+)%.[^:]+:PersistentLevel%.")
            local prefix = clan and outdoorClans[clan]
            if prefix and level:match("^L_" .. prefix .. "_Zone_%d+$") then
                local v = c.LightColor
                if v.R >= v.G and v.G >= v.B and v.R > v.B then
                    local ownerState = gameplay:GetGameState(c)
                    if valid(ownerState) and ownerState:GetAddress() == stateId then
                        local entry = {component=c, label=label, original={v.R,v.G,v.B}, alpha=v.A}
                        session.spots[c:GetAddress()] = entry
                        if writeSpotColor(c, rgb, entry.alpha) then
                            applied = applied + 1
                        else
                            refused = refused + 1
                            log("Spotlight tint readback mismatch: " .. label)
                        end
                    end
                end
            end
        end
    end
    if not streamed or applied + refused > 0 then
        log(string.format("%s outdoor spotlights: %d newly tinted, %d mismatches", phase, applied, refused))
    end
end

local function restoreSpots()
    for _, entry in pairs(session.spots or {}) do
        local c = entry.component
        if valid(c) then
            assert(writeSpotColor(c, entry.original, entry.alpha), entry.label .. " restore readback mismatch")
            log(string.format("Restored %s RGB=(%d,%d,%d) verified", entry.label, table.unpack(entry.original)))
        end
    end
    session.spots = nil
end

local function undoVisuals()
    restoreSunningSpots()
    restoreSpots()
    restoreShafts()
    undoTint()
    if session and session.saved then
        if valid(session.night) then
            session.night.BlendWeight = session.saved.weight
            session.night.bEnabled = session.saved.enabled
        end
        session.saved = nil
    end
end

local directionTest, discOrbit
local function vectorText(v)
    return string.format("(%.6g, %.6g, %.6g, %.6g)", v.R, v.G, v.B, v.A)
end

local function restoreDirection(reason)
    if not directionTest then return end
    local m = directionTest.material
    if valid(m) then
        local observed = readColor(m, "Light direction")
        writeColor(m, "Light direction", directionTest.original)
        log("Disc test " .. reason .. ": observed=" .. vectorText(observed)
            .. " restored=" .. vectorText(directionTest.original) .. " verified")
    else
        log("Disc test: sky material unloaded")
    end
    directionTest = nil
end

local function discMaterial(sky)
    local m, mesh = sky.SkyMaterial, sky.SkySphereMesh
    assert(valid(m) and m:IsA("/Script/Engine.MaterialInstanceDynamic") and valid(mesh), "No dynamic sky material")
    local slot = mesh:GetMaterial(0)
    assert(valid(slot) and slot:GetAddress() == m:GetAddress(), "Sky material is not assigned to slot 0")
    return m
end

local function rotatedDirection(v, degrees)
    local length = math.sqrt(v.R*v.R + v.G*v.G + v.B*v.B)
    assert(length > 0.00001 and length < math.huge, "No usable Light direction vector")
    -- Turn toward a horizontal perpendicular, even for a nearly vertical vector.
    local horizontal = math.sqrt(v.R*v.R + v.G*v.G)
    local x, y = 1, 0
    if horizontal > 0 then x, y = -v.G/horizontal, v.R/horizontal end
    local angle = math.rad(degrees)
    local a, b = math.cos(angle), length*math.sin(angle)
    return {R=a*v.R+b*x, G=a*v.G+b*y, B=a*v.B, A=v.A}
end

local function nudgeDirection(sky)
    local m = discMaterial(sky)
    local v = readColor(m, "Light direction")
    local nudged = rotatedDirection(v, 12)
    directionTest = {material=m, original=v}
    writeColor(m, "Light direction", nudged)
    log("Disc test " .. (phases[index] and phases[index].name or "automatic")
        .. ": original=" .. vectorText(v) .. " nudged=" .. vectorText(nudged) .. " verified")
end

local shadowTrack
local shadowsWanted = shadowsOnByDefault

local function worldRotation(light)
    local r = light:K2_GetComponentRotation()
    for _, axis in ipairs({"pitch", "Yaw", "Roll"}) do
        assert(type(r[axis]) == "number" and math.abs(r[axis]) < math.huge,
            "Invalid world rotation field " .. axis)
    end
    return {pitch=r.pitch, Yaw=r.Yaw, Roll=r.Roll}
end

local function rotationText(r)
    return string.format("(pitch=%.2f yaw=%.2f roll=%.2f)", r.pitch, r.Yaw, r.Roll)
end

local function setShadowRotation(light, target)
    light:K2_SetWorldRotation({pitch=target.pitch, Yaw=target.Yaw, Roll=target.Roll}, false, {}, true)
    local actual = worldRotation(light)
    for _, axis in ipairs({"pitch", "Yaw", "Roll"}) do
        local delta = (actual[axis] - target[axis] + 180) % 360 - 180
        assert(math.abs(delta) < 0.05, "expected " .. rotationText(target) .. " read " .. rotationText(actual))
    end
    return actual
end

local function restoreShadow(reason)
    if not shadowTrack then return end
    shadowTrack.active = false
    local ok, err = pcall(function()
        if valid(shadowTrack.light) then
            local actual = setShadowRotation(shadowTrack.light, shadowTrack.original)
            log(shadowTrack.label .. " restored " .. rotationText(actual) .. " verified (" .. reason .. ", updates=" .. shadowTrack.updates .. ")")
        else
            log(shadowTrack.label .. " component unloaded (" .. reason .. ")")
        end
        shadowTrack = nil
    end)
    if not ok then log("Shadow tracking restore failed (" .. reason .. "): " .. tostring(err) .. "; H retries") end
end

local function enableShadow(sky)
    local light = sky:GetDirectionLightComponent()
    assert(valid(light) and light:IsA("/Script/Engine.DirectionalLightComponent"), "Sky light unavailable")
    local owner = light:GetOwner()
    assert(valid(owner) and owner:GetAddress() == sky:GetAddress(), "Unexpected light owner")
    assert(light.Mobility == 2, "Directional light must be movable")
    local original = worldRotation(light)
    local label = "Shadow tracking " .. light:GetFullName()
    shadowTrack = {active=true, light=light, skyAddress=sky:GetAddress(), original=original, label=label, updates=0}
    log(label .. " enabled; original " .. rotationText(original))
end

local function trackDirection(dir)
    if not shadowTrack or not shadowTrack.active then return end
    local ok, err = pcall(function()
        assert(valid(shadowTrack.light) and valid(discOrbit.sky)
            and discOrbit.sky:GetAddress() == shadowTrack.skyAddress, "Tracked sky changed")
        -- Light direction is the incoming ray, opposite the visible sky disc.
        local horizontal = math.sqrt(dir.R * dir.R + dir.G * dir.G)
        local target = {pitch=math.deg(math.atan(dir.B, horizontal)),
            Yaw=math.deg(math.atan(dir.G, dir.R)), Roll=shadowTrack.original.Roll}
        local actual = setShadowRotation(shadowTrack.light, target)
        shadowTrack.updates = shadowTrack.updates + 1
        if shadowTrack.phase ~= index then
            log(shadowTrack.label .. " " .. phases[index].name .. " aligned " .. rotationText(actual) .. " verified")
            shadowTrack.phase = index
        end
    end)
    if not ok then
        shadowsWanted = false
        log("Shadow tracking stopped: " .. tostring(err))
        restoreShadow("rollback")
    end
end

local function restoreOrbit(reason)
    if not discOrbit then return end
    if valid(discOrbit.material) then
        writeColor(discOrbit.material, "Light direction", discOrbit.native)
        log("Disc motion " .. reason .. ": restored native direction " .. vectorText(discOrbit.native) .. " verified")
    end
    discOrbit = nil
end

local function moveDisc(progress)
    if not discOrbit or directionTest or not valid(discOrbit.material) then return end
    -- Dawn + Day carry the sun; Twilight + Night carry the moon. Hand off
    -- below the horizon so the single material disc can return east unseen.
    progress = math.min(1, math.max(0, progress))
    local fraction
    if index == 1 then
        fraction = progress / 6
    elseif index == 2 then
        -- Match Dawn's ending speed, reach half the arc at noon, finish below the western horizon.
        fraction = 1/6 + progress/2 + progress*progress/3
    else
        -- Twilight spans the first third of the moon orbit's time. This curve
        -- reaches half the arc (its apex) at t=2/3, halfway through Night.
        local t = index == 3 and progress / 3 or (1 + 2 * progress) / 3
        fraction = t * (1 + 3 * t) / 4
    end
    local angle = math.rad(-18 + 216 * fraction)
    local peak = math.rad(discPeakDegrees)
    local lift = math.sin(angle)
    -- World map: +Y east, +X north. Light direction points toward the ground,
    -- opposite to the visible body, whose path bends through the southern sky.
    local length = discOrbit.length
    local dir = {R=length * math.cos(peak) * lift, G=-length * math.cos(angle),
        B=-length * math.sin(peak) * lift, A=discOrbit.native.A}
    writeColor(discOrbit.material, "Light direction", dir)
    trackDirection(dir)
end

local function startOrbit(sky, progress)
    if not moveSkyDiscs then return end
    local m = discMaterial(sky)
    local native = readColor(m, "Light direction")
    local length = math.sqrt(native.R^2 + native.G^2 + native.B^2)
    assert(length > 0.00001 and length < math.huge, "No usable native disc direction")
    discOrbit = {sky=sky, material=m, native=native, length=length}
    if shadowsWanted and not shadowTrack and not directionTest then
        local ok, err = pcall(enableShadow, sky)
        if not ok then
            shadowsWanted = false
            log("Shadow tracking unavailable: " .. tostring(err))
        end
    end
    moveDisc(progress or 0)
    log("Disc motion " .. phases[index].name .. ": native direction " .. vectorText(native))
end

local function restore(reason, preserveTracking)
    if not preserveTracking then restoreShadow(reason) end
    restoreDirection(reason)
    restoreOrbit(reason)
    finishFade()
    log("Restore requested: " .. reason)
    if session then
        undoVisuals()
        if valid(session.sky) then
            session.sky:StopCinematicNight({TagName = FName("None")})
            session.sky:DoZoneDetectionFunction(false)
            log("Released override to automatic zone lighting")
        else
            log("Previous sky has unloaded")
        end
    end
    session, index = nil, 0
end

local function explorationState()
    local world = viewportWorld()
    if not valid(world) then return end
    local state = world.GameState
    if not valid(state) or not state:IsA("/Script/Wrc.WrcGameplayGameState") then return end
    local system = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local gameplay = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if system:IsStandalone(state) and not gameplay:IsGamePaused(state)
        and state.CurrentPhase == 4 and not valid(state.Director) then
        return state, gameplay
    end
end

local function resolve(state, gameplay)
    if session and valid(session.sky) and valid(session.night) then
        local ownerState = gameplay:GetGameState(session.sky)
        if valid(ownerState) and ownerState:GetAddress() == state:GetAddress() then return session end
    end
    if session then restore("sky changed") end
    local found
    local prefix = "BP_DayNightSky_C /Game/Art/Maps/Gameplay/Sublevels/Art/L_Lights.L_Lights:PersistentLevel."
    for _, component in ipairs(FindAllOf("PostProcessComponent") or {}) do
        if valid(component) and component:GetFullName():sub(-18) == ".PostProcess-night" then
            local sky = component:GetOwner()
            if valid(sky) and sky:GetFullName():sub(1, #prefix) == prefix then
                local ownerState = gameplay:GetGameState(sky)
                if valid(ownerState) and ownerState:GetAddress() == state:GetAddress() then
                    assert(not found, "Multiple campaign skies")
                    found = {sky = sky, night = component}
                end
            end
        end
    end
    return found
end

-- Inspect only the actor already selected by the native preset transition.
local function skyProbe(sky, phase)
    local function report(message)
        log("Sky probe " .. phase .. ": " .. message)
    end
    local function field(name)
        local ok, value = pcall(function() return sky[name] end)
        if ok and valid(value) then return value end
        report(name .. " unavailable")
    end
    local inspected = {}
    local function colors(material)
        local address = material:GetAddress()
        if inspected[address] then return end
        inspected[address] = true
        if not material:IsA("/Script/Engine.MaterialInstanceDynamic") then
            report("Dynamic color getter unavailable on " .. material:GetFullName())
            return
        end
        for _, name in ipairs({"Horizon color", "Zenith Color"}) do
            local ok, result = pcall(function()
                local c = material:K2_GetVectorParameterValue(FName(name))
                return string.format("RGBA(%.6g, %.6g, %.6g, %.6g)", c.R, c.G, c.B, c.A)
            end)
            report(material:GetFullName() .. " " .. name .. "=" ..
                (ok and result or ("unreadable: " .. tostring(result))))
        end
    end
    local material = field("SkyMaterial")
    if material then
        report("SkyMaterial=" .. material:GetFullName())
        colors(material)
    end
    local mesh = field("SkySphereMesh")
    if not mesh then return end
    local count = mesh:GetNumMaterials()
    report("SkySphereMesh=" .. mesh:GetFullName() .. " slots=" .. count)
    for slot = 0, count - 1 do
        local assigned = mesh:GetMaterial(slot)
        if valid(assigned) then
            local match = "unknown"
            if material then match = tostring(assigned:GetAddress() == material:GetAddress()) end
            report("slot=" .. slot .. " material=" .. assigned:GetFullName() .. " sameObject=" .. match)
            colors(assigned)
        else
            report("slot=" .. slot .. " empty")
        end
    end
end

local function advance(state, gameplay, source, requestedIndex, progress)
    local target = resolve(state, gameplay)
    if not target then return false end
    restoreDirection("phase change")
    restoreOrbit("phase change")
    local before = sampleSky(target)
    finishFade()
    local wanted = requestedIndex or (index % #phases + 1)
    local phase = phases[wanted]
    log("Requested " .. phase.name .. " (" .. source .. ")")
    if phase.name == "Day" then
        restore("Day phase", true)
        index = wanted
        log("Day: automatic zone lighting")
        local ok, err = pcall(skyProbe, target.sky, phase.name)
        if not ok then log("Sky probe Day error: " .. tostring(err)) end
        beginFade(before, target, gameplay, state, phase.name)
        startOrbit(target.sky, progress)
        return true
    end
    if not session then
        session = target
        session.sky:OnStartCinematicNight()
    end
    undoVisuals()
    session.sky:ApplyStraight(phase.preset)
    local night = session.night
    if phase.weight then
        local enabled, weight = night.bEnabled, night.BlendWeight
        assert(type(enabled) == "boolean" and type(weight) == "number", "Cannot snapshot night blend")
        session.saved = {enabled = enabled, weight = weight}
        night.BlendWeight = phase.weight
        night.bEnabled = true
        assert(night.bEnabled and math.abs(night.BlendWeight - phase.weight) < 0.001, "Night blend readback failed")
        applyTint(phase.name)
    end
    if phase.name == "Night" then updateSunningSpots() end
    updateShafts(phase.name)
    tintSpots(phase.name)
    log(phase.name .. " preset=" .. phase.preset .. " nightEnabled=" .. tostring(night.bEnabled)
        .. " nightWeight=" .. tostring(night.BlendWeight))
    index = wanted
    if phase.weight == nil then
        local ok, err = pcall(skyProbe, session.sky, phase.name)
        if not ok then log("Sky probe " .. phase.name .. " error: " .. tostring(err)) end
    end
    beginFade(before, target, gameplay, state, phase.name)
    startOrbit(target.sky, progress)
    return true
end

local function safeRestore(reason)
    -- Release native zone lighting first, then verify the final light rotation.
    local ok, err = pcall(restore, reason, true)
    restoreShadow(reason)
    if not ok then log("Restore error: " .. tostring(err) .. "; retry the restore shortcut") end
end

local running = autoStart
local menuOff = false
local menuResume
local elapsed, lastSample, retryAt = 0, nil, nil
local timeUnit = type(cycleMinutes) == "number" and cycleMinutes * 60 / 24 or 0
local durations = {3 * timeUnit, 9 * timeUnit, 4 * timeUnit, 8 * timeUnit}

-- Guard the authored Prophecy openings and endings, including the closure epilogue.
local introPrefix = "LevelSequence /Game/Art/Cinematic/Narrative/ProphecyIntro/LS_Cinematic_ProphecyIntro"
local closurePrefix = "LevelSequence /Game/Art/Cinematic/Narrative/ProphecyClosure/"
local introHold

local function introName(actor, world)
    if not valid(world) or not valid(actor) or not actor:IsA("/Script/LevelSequence.LevelSequenceActor") then return end
    local aw = actor:GetWorld()
    if not valid(aw) then return end
    if aw:GetAddress() ~= world:GetAddress() then
        local gameplay = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        local state = gameplay:GetGameState(actor)
        if not valid(state) or not valid(world.GameState) or state:GetAddress() ~= world.GameState:GetAddress() then return end
    end
    local seq = actor:GetSequence()
    if valid(seq) then
        local name = seq:GetFullName()
        if name:sub(1, #introPrefix) == introPrefix or name:sub(1, #closurePrefix) == closurePrefix then return name end
    end
end

local function holdIntro(name)
    if introHold then return end
    local label = name:sub(1, #closurePrefix) == closurePrefix and "Prophecy closure" or "Prophecy intro"
    introHold = {phase=index, label=label}
    lastSample, retryAt = nil, nil
    log(label .. ": yielding lighting for " .. name)
    if directionTest or session or index ~= 0 then restore(label) end
end

local function guardIntro()
    local world = viewportWorld()
    if not valid(world) then return introHold ~= nil end
    for _, actor in ipairs(FindAllOf("LevelSequenceActor") or {}) do
        if valid(actor) then
            local player = actor:GetSequencePlayer()
            if valid(player) and (player:IsPlaying() or player:IsPaused()) then
                local name = introName(actor, world)
                if name then holdIntro(name); return true end
            end
        end
    end
    if introHold then
        local state, gameplay = explorationState()
        if not state then return true end
        if introHold.phase > 0 and not advance(state, gameplay, "resume after " .. introHold.label, introHold.phase, timeUnit > 0 and elapsed / durations[introHold.phase] or 0) then
            return true
        end
        log(introHold.label .. " ended: exploration lighting resumed")
        introHold, lastSample = nil, nil
    end
    return false
end

local motionState, motionGameplay
local function clockTick()
    if not running then return end
    local state, gameplay = explorationState()
    if not state then
        lastSample, retryAt = nil, nil
        return
    end
    motionState, motionGameplay = state, gameplay
    local now = gameplay:GetRealTimeSeconds(state)
    if menuResume then
        local saved = menuResume
        if advance(state, gameplay, "resume from Gameplay settings", saved.phase,
                saved.elapsed / durations[saved.phase]) then
            elapsed, lastSample, retryAt = saved.elapsed, now, nil
            log(string.format("Gameplay resumed %s at %.2fs", phases[saved.phase].name, elapsed))
            menuResume = nil
        end
        return
    end
    if lastSample then
        local delta = now - lastSample
        -- Ignore suspension and loading gaps between samples.
        if delta >= 0 and delta <= 10 then elapsed = elapsed + delta end
    end
    lastSample = now
    if index ~= 0 and elapsed < durations[index] then
        return
    end
    if retryAt and now < retryAt then return end
    local first = index == 0
    local nextIndex, remainder = 2, 0 -- Start a fresh clock at the beginning of Day.
    if not first then
        nextIndex = index % #phases + 1
        remainder = (elapsed - durations[index]) % (cycleMinutes * 60)
        while remainder >= durations[nextIndex] do
            remainder = remainder - durations[nextIndex]
            nextIndex = nextIndex % #phases + 1
        end
    end
    if advance(state, gameplay, "clock", nextIndex, remainder / durations[nextIndex]) then
        elapsed = remainder
        retryAt = nil
    else
        -- A newly loaded campaign can enter exploration before its sky streams in.
        retryAt = first and now or now + 10
    end
end

local function toggleShadow()
    if shadowTrack then
        shadowsWanted = false
        restoreShadow("shortcut")
        return
    end
    local state, gameplay = explorationState()
    assert(state and phases[index], "Requires an active forest phase")
    assert(not directionTest and discOrbit and valid(discOrbit.material), "Requires active disc orbit with nudge off")
    local sky = discOrbit.sky
    assert(valid(sky), "No tracked sky for the active phase")
    local skyState = gameplay:GetGameState(sky)
    assert(valid(skyState) and skyState:GetAddress() == state:GetAddress(), "Sky belongs to another world")
    local dir = readColor(discOrbit.material, "Light direction")
    enableShadow(sky)
    shadowsWanted = true
    trackDirection(dir)
end

local function clockFailure(err)
    running = false
    elapsed, lastSample, retryAt = 0, nil, nil
    log("Clock paused after error: " .. tostring(err))
    if session or discOrbit or directionTest then safeRestore("transition failed") end
end

-- Project from the last clock sample without advancing the phase or scanning objects.
local function motionTick()
    if menuOff or not running or introHold or not lastSample or not discOrbit or directionTest then return end
    if not valid(motionState) or not valid(motionGameplay) or not valid(engine) or not valid(engine.GameViewport) then return end
    local world = engine.GameViewport.World
    if not valid(world) or not valid(world.GameState) or world.GameState:GetAddress() ~= motionState:GetAddress() then return end
    if motionState.CurrentPhase ~= 4 or valid(motionState.Director) or motionGameplay:IsGamePaused(motionState) then return end
    local delta = motionGameplay:GetRealTimeSeconds(motionState) - lastSample
    if delta >= 0 and delta <= 10 then
        moveDisc((elapsed + delta) / durations[index])
    end
end

if config.nextKey == config.restoreKey or IsKeyBindRegistered(config.nextKey, modifiers)
    or IsKeyBindRegistered(config.restoreKey, modifiers) then
    log("Shortcut conflict; controls disabled")
elseif not (config.dawnWeight > 0 and config.dawnWeight < 1 and config.twilightWeight > 0 and config.twilightWeight < 1) then
    log("Invalid configuration: require both phase weights between 0 and 1")
else
    local clockValid = durations[1] >= 5 and durations[2] < math.huge
    if not clockValid then
        running = false
        log("Clock disabled: cycleMinutes must give at least five seconds per phase")
    elseif clockKey == config.nextKey or clockKey == config.restoreKey
        or clockKey == Key.F4 or IsKeyBindRegistered(clockKey, modifiers) then
        running = false
        log("Clock disabled: pause key is occupied")
    else
        RegisterKeyBind(clockKey, modifiers, function()
            ExecuteInGameThread(function()
                if menuOff then return end
                running = not running
                lastSample, retryAt = nil, nil
                log(running and "Clock running" or "Clock paused")
            end)
        end)
        log(string.format("Clock %s: %g minutes per cycle, Dawn %gs, Day %gs, Twilight %gs, Night %gs",
            running and "enabled" or "paused", cycleMinutes, table.unpack(durations)))
    end
    -- Catch explicit playback before its first frame; the existing slow tick
    -- also covers sequences started internally by the engine.
    local hooked, why = pcall(RegisterHook, "/Script/MovieScene.MovieSceneSequencePlayer:Play", function(context)
        local ok, err = pcall(function()
            if menuOff then return end
            local player = context:get()
            if not valid(player) or not player:IsA("/Script/LevelSequence.LevelSequencePlayer") then return end
            local name = introName(player:GetOuter(), viewportWorld())
            if name then holdIntro(name) end
        end)
        if not ok then log("Intro playback check: " .. tostring(err)) end
    end)
    if not hooked then log("Intro playback hook unavailable; using clock checks: " .. tostring(why)) end
    RegisterLoadMapPreHook(function()
        menuResume = nil
        introHold = nil
        elapsed, lastSample, retryAt = 0, nil, nil
        if shadowTrack or directionTest or session or index ~= 0 then safeRestore("map change") end
    end)
    RegisterKeyBind(config.restoreKey, modifiers, function()
        ExecuteInGameThread(function()
            running = false
            menuResume = nil
            elapsed, lastSample, retryAt = 0, nil, nil
            if introHold then introHold.phase = 0 end
            shadowsWanted = false
            safeRestore("shortcut")
            log("Clock paused")
        end)
    end)
    if IsKeyBindRegistered(Key.J, modifiers) or Key.J == config.nextKey or Key.J == clockKey then
        log("Disc test shortcut occupied; skipped")
    else
        RegisterKeyBind(Key.J, modifiers, function()
            ExecuteInGameThread(function()
                if menuOff then return end
                local ok, err = pcall(function()
                    if directionTest then restoreDirection("shortcut"); return end
                    if shadowTrack then log("Turn shadow tracking off before nudging the disc"); return end
                    if guardIntro() then log("Disc test deferred during Prophecy sequence"); return end
                    local state, gameplay = explorationState()
                    assert(state, "Requires unpaused offline exploration")
                    local target = assert(resolve(state, gameplay), "Campaign sky unavailable")
                    nudgeDirection(target.sky)
                end)
                if not ok then
                    log("Disc test error: " .. tostring(err))
                    local restored, why = pcall(restoreDirection, "rollback")
                    if not restored then log("Disc test restore failed: " .. tostring(why)) end
                end
            end)
        end)
        log("Disc test ready: Ctrl+Shift+J")
    end
    if IsKeyBindRegistered(Key.H, modifiers) or Key.H == config.nextKey or Key.H == config.restoreKey then
        log("Shadow tracking shortcut occupied; skipped")
    else
        RegisterKeyBind(Key.H, modifiers, function()
            ExecuteInGameThread(function()
                if menuOff then return end
                local ok, err = pcall(toggleShadow)
                if not ok then log("Shadow tracking unavailable: " .. tostring(err)) end
            end)
        end)
        log("Shadow tracking default " .. (shadowsOnByDefault and "on" or "off") .. ": Ctrl+Shift+H")
    end
    RegisterKeyBind(config.nextKey, modifiers, function()
        ExecuteInGameThread(function()
            if menuOff then return end
            local ok, err = pcall(function()
                local state, gameplay = explorationState()
                if guardIntro() then log("Manual advance deferred during Prophecy sequence"); return end
                if not state then log("Manual advance requires unpaused offline exploration"); return end
                if advance(state, gameplay, "shortcut") then
                    menuResume = nil
                    elapsed, lastSample, retryAt = 0, nil, nil
                else
                    log("Waiting for campaign sky")
                end
            end)
            if not ok then clockFailure(err) end
        end)
    end)
    LoopInGameThreadWithDelay(1500, function()
        local ok, err = pcall(motionTick)
        if not ok then clockFailure(err) end
    end)
    LoopInGameThreadWithDelay(2500, function()
        if menuOff then return end
        local checked, held = pcall(guardIntro)
        if not checked then
            log("Intro check failed: " .. tostring(held))
            if introHold then return end
        elseif held then return end
        local okClock, clockErr = pcall(clockTick)
        if not okClock then clockFailure(clockErr) end
        local phase = phases[index]
        if session and phase and spotColors[phase.name] then
            local ok, err = pcall(function()
                tintSpots(phase.name, true)
                if phase.name == "Night" then updateSunningSpots() end
            end)
            if not ok then
                log("Streamed spotlight error: " .. tostring(err))
                clockFailure(err)
            end
        end
    end)
    log("Manual phase and restore shortcuts ready")
end

-- One-shot inventory. A component's visibility flag does not establish that it is on camera.
local function probeShafts()
    local world = viewportWorld()
    local worldAddress = valid(world) and world:GetAddress() or nil
    log("Sunbeam probe begin: phase=" .. (phases[index] and phases[index].name or "automatic")
        .. " reference=viewport world=" .. (worldAddress and world:GetFullName() or "unavailable"))
    local effects, counts = {}, {total=0, valid=0, asset=0, exact=0, visible=0, world=0, same=0, color=0}
    local errors = 0
    local function row(name)
        if not effects[name] then effects[name] = {total=0, localCount=0, visible=0} end
        return effects[name]
    end
    for _, asset in ipairs(FindAllOf("NiagaraSystem") or {}) do
        if valid(asset) then row(asset:GetFullName()) end
    end
    local function inspect(c)
        if not valid(c) then return end
        counts.valid = counts.valid + 1
        local asset = c.Asset
        if not valid(asset) then return end
        counts.asset = counts.asset + 1
        local name = asset:GetFullName()
        local r = row(name)
        r.total = r.total + 1
        local exact = name == shaftAsset
        if exact then counts.exact = counts.exact + 1 end
        local visible = c.bVisible == true
        if exact and visible then counts.visible = counts.visible + 1 end
        local cw = c:GetWorld()
        if not valid(cw) then return end
        if exact and visible then counts.world = counts.world + 1 end
        if cw:GetAddress() ~= worldAddress then return end
        r.localCount = r.localCount + 1
        if not visible then return end
        r.visible = r.visible + 1
        if exact then
            counts.same = counts.same + 1
            local ok, color = pcall(shaftColor, c)
            if ok then
                counts.color = counts.color + 1
            elseif counts.same - counts.color == 1 then
                log("Sunbeam probe color read: " .. tostring(color))
            end
        end
    end
    for _, c in ipairs(FindAllOf("NiagaraComponent") or {}) do
        counts.total = counts.total + 1
        local ok, err = pcall(inspect, c)
        if not ok then
            errors = errors + 1
            if errors <= 3 then log("Sunbeam probe component error: " .. tostring(err)) end
        end
    end
    local names = {}
    for name in pairs(effects) do names[#names+1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local r = effects[name]
        log(string.format("Sunbeam effect: %s | components=%d inReferenceWorld=%d visibleFlagInWorld=%d",
            name, r.total, r.localCount, r.visible))
    end
    log(string.format("Sunbeam probe end: systems=%d components=%d valid=%d hasAsset=%d exactForestShaft=%d visible=%d hasWorld=%d sameWorld=%d readableColor=%d errors=%d",
        #names, counts.total, counts.valid, counts.asset, counts.exact, counts.visible, counts.world,
        counts.same, counts.color, errors))
end

local function probeHighlight()
    local world = viewportWorld()
    assert(valid(world), "No viewport world")
    local api = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local pawn = api:GetPlayerPawn(world, 0)
    assert(valid(pawn), "No player pawn")
    local p = pawn:K2_GetActorLocation()
    log(string.format("Highlight probe begin: cat=(%.0f,%.0f,%.0f)", p.X, p.Y, p.Z))
    local found, errors = 0, 0
    local function inspect(c)
        if not valid(c) or c.bVisible ~= true then return end
        local state = api:GetGameState(c)
        if not valid(state) or state:GetAddress() ~= world.GameState:GetAddress() then return end
        local detail = "global"
        if c:IsA("/Script/Engine.LocalLightComponent") then
            local pos = c:K2_GetComponentLocation()
            local x, y, z = p.X-pos.X, p.Y-pos.Y, p.Z-pos.Z
            local d = math.sqrt(x*x + y*y + z*z)
            if d > c.AttenuationRadius then return end
            detail = string.format("distance=%.0f radius=%.0f", d, c.AttenuationRadius)
            if d > 0 and c:IsA("/Script/Engine.SpotLightComponent") then
                local f = c:GetForwardVector()
                local cosAngle = (x*f.X + y*f.Y + z*f.Z)/d
                detail = detail .. " insideCone=" .. tostring(cosAngle >= math.cos(math.rad(c.OuterConeAngle)))
            end
        elseif not c:IsA("/Script/Engine.DirectionalLightComponent") then return end
        local col = c.LightColor
        log(string.format("Highlight light: %s %s RGB=(%d,%d,%d) intensity=%g useTemperature=%s kelvin=%g",
            c:GetFullName(), detail, col.R, col.G, col.B, c.Intensity, tostring(c.bUseTemperature), c.Temperature))
        found = found + 1
    end
    for _, c in ipairs(FindAllOf("LightComponent") or {}) do
        local ok, err = pcall(inspect, c)
        if not ok then
            errors = errors + 1
            if errors == 1 then log("Highlight light read error: " .. tostring(err)) end
        end
    end
    log(string.format("Highlight probe end: candidates=%d errors=%d", found, errors))
end

if IsKeyBindRegistered(Key.F4, modifiers) then
    log("Sunbeam probe shortcut occupied; skipped")
else
    RegisterKeyBind(Key.F4, modifiers, function()
        ExecuteInGameThread(function()
            if menuOff then return end
            local lit, why = pcall(probeHighlight)
            if not lit then log("Highlight probe failed: " .. tostring(why)) end
            local ok, err = pcall(probeShafts)
            if not ok then log("Sunbeam probe failed: " .. tostring(err)) end
        end)
    end)
    log("Sunbeam probe ready: Ctrl+Shift+F4")
end


local function mode()
    if not running then return "Off" end
    return shadowsWanted and "Detail" or "Basic"
end

local modes = {"Off", "Basic", "Detail"}
local function applyMode(wanted)
    if wanted == mode() then return end
    menuOff = wanted == "Off"
    running = not menuOff
    shadowsWanted = wanted == "Detail"
    if wanted == "Basic" then restoreShadow("Gameplay Basic") end
    lastSample, retryAt = nil, nil
    if menuOff then
        local phase = index ~= 0 and index or (introHold and introHold.phase)
        if phase and phase > 0 then
            menuResume = {phase=phase, elapsed=elapsed}
            log(string.format("Gameplay held %s at %.2fs", phases[phase].name, elapsed))
        end
        elapsed = 0
        if introHold then introHold.phase = 0 end
        safeRestore("Gameplay Off")
    elseif shadowsWanted and discOrbit and not shadowTrack and not directionTest then
        local ok, err = pcall(enableShadow, discOrbit.sky)
        if not ok then
            shadowsWanted = false
            log("Shadow tracking unavailable: " .. tostring(err))
        end
    end
    log("Gameplay mode " .. mode())
end

local menus = {}
local row, attempted, delay = nil, nil, 0
local function labelOption(option, value)
    for _, state in ipairs({"Normal", "Selected"}) do
        local title = option["mcGuiTextTitle" .. state]
        local choice = option["mcGuiTextOption" .. state]
        if valid(title) then title:SetText(FText("Night and day cycle")) end
        if valid(choice) then choice:SetText(FText(value)) end
    end
end

local function connectNavigation(panel, option)
    local scars = panel.mcGuiInjurySystem
    local connected
    for _, field in ipairs({"NavControls", "CurrentNav"}) do
        local nav = panel[field]
        local list = nav.ControlsNavigation
        local controls, anchor, existing = {}, nil, false
        list:ForEach(function(_, entry)
            local control = entry:get()
            assert(valid(control), "Invalid Gameplay navigation entry")
            controls[#controls + 1] = control
            if control:GetAddress() == scars:GetAddress() then anchor = #controls end
            if control:GetAddress() == option:GetAddress() then existing = true end
        end)
        if anchor then
            if not existing then
                -- Grow and verify the array before shifting any native entries.
                local count = #controls
                list[count + 1] = controls[count]
                assert(#list == count + 1, "Gameplay navigation array did not grow")
                for i = count, anchor + 2, -1 do list[i] = controls[i - 1] end
                list[anchor + 1] = option
                local checked = 0
                list:ForEach(function(_, entry)
                    checked = checked + 1
                    local expected = checked <= anchor and controls[checked]
                        or checked == anchor + 1 and option or controls[checked - 1]
                    assert(entry:get():GetAddress() == expected:GetAddress(), "Navigation order mismatch")
                end)
                log("Gameplay navigation " .. field .. " verified after Scars at index " .. (anchor + 1))
            end
            connected = nav
        end
    end
    assert(connected, "Scars missing from Gameplay navigation")
    return connected
end

local function updateMenu()
    local open = row and valid(row.option) and valid(row.popup) and row.popup:IsInViewport()
        and row.popup:IsVisible() and valid(row.panel) and row.panel:IsVisible()
    if row and row.pending and not open then
        local wanted = row.pending
        row.pending = nil
        applyMode(wanted)
    end
    if open then
        local selected = row.option.CanvasSelected:IsVisible()
        if row.nav and valid(row.nav.CurrentControl) and not selected then
            selected = row.nav.CurrentControl:GetAddress() == row.option:GetAddress()
        end
        if selected ~= row.selected then
            log("Gameplay selected=" .. tostring(selected))
            row.selected = selected
        end
        for _, input in ipairs(row.keys) do
            local held = row.player:IsInputKeyDown(input.key)
            local pressed = held or row.player:WasInputKeyJustPressed(input.key)
            if selected and pressed and not input.down then
                local current = row.pending or mode()
                local i = current == "Off" and 1 or current == "Basic" and 2 or 3
                row.pending = modes[(i - 1 + input.step) % 3 + 1]
            end
            input.down = pressed
        end
        local value = row.pending or mode()
        local title = row.option.mcGuiTextTitleNormal
        local choice = row.option.mcGuiTextOptionNormal
        if row.mode ~= value or title:GetText():ToString() ~= "Night and day cycle"
            or choice:GetText():ToString() ~= value then
            labelOption(row.option, value)
            row.mode = value
        end
        return
    end
    row = nil
    if delay > 0 then delay = delay - 1; return end
    delay = 6
    for address, cached in pairs(menus) do
        if not valid(cached.popup) then menus[address] = nil end
    end
    for _, popup in ipairs(FindAllOf("WBP_GuiPopupGameSettings_C") or {}) do
        if valid(popup) and popup:IsInViewport() then
            local cached = menus[popup:GetAddress()]
            if cached and valid(cached.option) then row = cached; return end
            local panel = popup.mcGuiPanelGameplay
            if valid(panel) and panel:IsVisible() and attempted ~= popup:GetAddress() then
                attempted = popup:GetAddress()
                local box = panel.mcGuiInjurySystem:GetParent()
                assert(box:IsA("/Script/UMG.VerticalBox"), "Unexpected Gameplay layout")
                local scars = panel.mcGuiInjurySystem
                local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
                local player = popup:GetOwningPlayer()
                assert(valid(player), "Settings player unavailable")
                local option = library:Create(player, scars:GetClass(), player)
                assert(valid(option) and valid(option.mcGuiTextTitleNormal)
                    and valid(option.mcGuiTextOptionNormal), "Native option labels unavailable")
                labelOption(option, mode())
                local slot = box:AddChildToVerticalBox(option)
                assert(valid(slot), "Gameplay row could not be added")
                row = {popup=popup, panel=panel, option=option, player=player, keys={}}
                menus[popup:GetAddress()] = row
                for _, name in ipairs({"Left", "Right", "Enter", "Gamepad_DPad_Left", "Gamepad_DPad_Right"}) do
                    table.insert(row.keys, {key={KeyName=FName(name)}, step=name:find("Left") and -1 or 1})
                end
                -- Construction can reset text when the widget joins the panel.
                labelOption(option, mode())
                local pad = scars.Slot.Padding
                slot:SetPadding({Left=pad.Left,Top=0,Right=pad.Right,Bottom=pad.Bottom})
                slot:SetHorizontalAlignment(scars.Slot.HorizontalAlignment)
                slot:SetVerticalAlignment(scars.Slot.VerticalAlignment)
                -- Preserve trailing widgets and their slot settings, including hidden spacers.
                local tail, pastScars = {}, false
                for i = 0, box:GetChildrenCount() - 2 do
                    local child = box:GetChildAt(i)
                    if pastScars then
                        local sl = child.Slot
                        local margin, size = sl.Padding, sl.Size
                        tail[#tail+1] = {child=child, h=sl.HorizontalAlignment, v=sl.VerticalAlignment,
                            pad={Left=margin.Left, Top=margin.Top, Right=margin.Right, Bottom=margin.Bottom},
                            size={Value=size.Value, SizeRule=size.SizeRule}}
                    end
                    if child:GetAddress() == scars:GetAddress() then pastScars = true end
                end
                for _, item in ipairs(tail) do
                    box:RemoveChild(item.child)
                    local sl = box:AddChildToVerticalBox(item.child)
                    sl:SetPadding(item.pad)
                    sl:SetSize(item.size)
                    sl:SetHorizontalAlignment(item.h)
                    sl:SetVerticalAlignment(item.v)
                end
                local ok, nav = pcall(connectNavigation, panel, option)
                if ok then row.nav = nav else log("Gameplay navigation error: " .. tostring(nav)) end
                local styled, why = pcall(function()
                    slot:SetSize({Value=1, SizeRule=0})
                    option:SetRenderTransformPivot(scars.RenderTransformPivot)
                    option:SetRenderTransform(scars.RenderTransform)
                end)
                if not styled then log("Gameplay layout copy: " .. tostring(why)) end
                log("Gameplay row added: " .. mode())
                return
            end
        end
    end
end

LoopInGameThreadWithDelay(16, function()
    local ok, err = pcall(updateMenu)
    if not ok then
        log("Gameplay row error: " .. tostring(err))
        row = nil
    end
end)
