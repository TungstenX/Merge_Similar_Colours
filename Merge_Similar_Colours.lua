-- ==============================================================================
-- Aseprite Script: Merge Similar Colors
-- Description: Iteratively merges colors in an image's palette and pixels that
--              are within a user-specified similarity percentage using either
--              RGB Distance or CIE Lab Color space.
-- Author: Dwarven Forge Helper / Ragoth
-- Installation: Aseprite -> File -> Scripts -> Open Scripts Folder -> Paste this file
-- Requires: Aseprite 1.3 or newer (uses Image.bytes)
-- ==============================================================================

local sprite = app.activeSprite
if (not sprite) then
    app.alert("No active sprite found. Please open an image in Aseprite first!")
    return
end

-- ------------------------------------------------------------------------------
-- Color Space Helper Functions
-- ------------------------------------------------------------------------------

local function linearize(v)
    v = v / 255.0
    if (v > 0.04045) then
        return ((v + 0.055) / 1.055) ^ 2.4
    end
    return v / 12.92
end

local function labF(t)
    if (t > 0.008856) then
        return t ^ (1.0 / 3.0)
    end
    return 7.787 * t + 16.0 / 116.0
end

-- Convert sRGB (0-255) to CIELAB, returned as three numbers (no table needed)
local function rgbToLab(red, green, blue)
    local r = linearize(red)
    local g = linearize(green)
    local b = linearize(blue)

    local fx = labF((r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047)
    local fy = labF((r * 0.2126729 + g * 0.7151522 + b * 0.0721750) / 1.00000)
    local fz = labF((r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883)

    return 116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz)
end

-- ------------------------------------------------------------------------------
-- Merging
-- ------------------------------------------------------------------------------

-- Repeatedly merges the closest pair of nodes until no pair is within range.
-- Instead of rescanning every pair after each merge, each node remembers its
-- nearest neighbour further down the list, and only stale entries are redone.
local function mergeNodes(nodes, useLab, maxDistAllowed)
    local n = #nodes
    local scale = useLab and 100.0 or 441.67295593
    local cap = useLab and 10000.0 or math.huge -- Lab distance is clamped to 1.0

    local X, Y, Z = {}, {}, {}             -- cached coordinates
    local nextNode, prevNode = {}, {}      -- linked list of surviving nodes
    local nearest, nearestDist = {}, {}    -- squared distances (no sqrt needed)

    local function setCoords(i)
        local node = nodes[i]
        if (useLab) then
            X[i], Y[i], Z[i] = rgbToLab(node.r, node.g, node.b)
        else
            X[i], Y[i], Z[i] = node.r, node.g, node.b
        end
    end

    local function distance(i, j)
        local dx, dy, dz = X[i] - X[j], Y[i] - Y[j], Z[i] - Z[j]
        local d = dx * dx + dy * dy + dz * dz
        if (d > cap) then
            return cap
        end
        return d
    end

    local function findNearest(i)
        local x, y, z = X[i], Y[i], Z[i]
        local best, bestJ = math.huge, nil
        local j = nextNode[i]
        while (j) do
            local dx, dy, dz = x - X[j], y - Y[j], z - Z[j]
            local d = dx * dx + dy * dy + dz * dz
            if (d > cap) then
                d = cap
            end
            if (d < best) then
                best, bestJ = d, j
            end
            j = nextNode[j]
        end
        nearest[i], nearestDist[i] = bestJ, best
    end

    for i = 1, n do
        setCoords(i)
        if (i < n) then
            nextNode[i] = i + 1
        end
        if (i > 1) then
            prevNode[i] = i - 1
        end
    end
    for i = 1, n do
        findNearest(i)
    end

    while (n > 1) do
        -- Closest pair overall
        local best, i = math.huge, nil
        local k = 1
        while (k) do
            if (nearestDist[k] < best) then
                best, i = nearestDist[k], k
            end
            k = nextNode[k]
        end

        if (not i or math.sqrt(best) / scale > maxDistAllowed) then
            break
        end

        -- Merge node j into node i with a weighted average
        local j = nearest[i]
        local a, b = nodes[i], nodes[j]
        local total = a.weight + b.weight
        for _, channel in ipairs({ "r", "g", "b", "a" }) do
            a[channel] = math.floor((a[channel] * a.weight + b[channel] * b.weight) / total + 0.5)
        end
        a.weight = total
        for _, idx in ipairs(b.indices) do
            table.insert(a.indices, idx)
        end
        setCoords(i)

        -- Remove node j (j > i, so it is never the head of the list)
        nodes[j] = false
        nextNode[prevNode[j]] = nextNode[j]
        if (nextNode[j]) then
            prevNode[nextNode[j]] = prevNode[j]
        end

        -- Repair only the nearest-neighbour entries affected by this merge
        k = 1
        while (k) do
            if (k == i) then
                findNearest(k)
            elseif (k < i) then
                if (nearest[k] == i or nearest[k] == j) then
                    findNearest(k)
                else
                    local d = distance(k, i)
                    if (d < nearestDist[k] or (d == nearestDist[k] and i < nearest[k])) then
                        nearest[k], nearestDist[k] = i, d
                    end
                end
            elseif (k < j and nearest[k] == j) then
                findNearest(k)
            end
            k = nextNode[k]
        end
    end

    local merged = {}
    for i = 1, n do
        if (nodes[i]) then
            table.insert(merged, nodes[i])
        end
    end
    return merged
end

-- ------------------------------------------------------------------------------
-- Main Logic
-- ------------------------------------------------------------------------------

local function mergePaletteColors(metricChoice, similarityThreshold)
    local maxDistAllowed = 1.0 - (similarityThreshold / 100.0)
    local useLab = (metricChoice == "CIE Lab Color")
    local isIndexed = (sprite.colorMode == ColorMode.INDEXED)
    local isGray = (sprite.colorMode == ColorMode.GRAY)

    -- Tilemap cels hold tile numbers, not colors, so they can't be remapped here
    for _, cel in ipairs(sprite.cels) do
        if (cel.layer.isTilemap) then
            app.alert("Tilemap layers aren't supported. Convert them to normal layers first.")
            return
        end
    end

    local initialPalette = sprite.palettes[1]
    local numColors = #initialPalette
    if (numColors <= 1) then
        app.alert("Palette has 1 or fewer colors. Nothing to merge!")
        return
    end

    -- Copy the palette now: the Palette object changes when the sprite's does
    local transparentIndex = isIndexed and sprite.transparentColor or -1
    local original = {}
    local nodes = {}
    for i = 0, numColors - 1 do
        local col = initialPalette:getColor(i)
        local c = { r = col.red, g = col.green, b = col.blue, a = col.alpha }
        original[i] = c
        if (c.a > 0) then
            table.insert(nodes, { r = c.r, g = c.g, b = c.b, a = c.a, weight = 1, indices = { i } })
        end
    end

    nodes = mergeNodes(nodes, useLab, maxDistAllowed)
    if (isIndexed and #nodes > 255) then
        app.alert("Indexed sprites can't hold more than 255 colors plus transparency. Try a lower threshold.")
        return
    end

    -- Build lookup tables: old pixel bytes -> new pixel bytes
    local function packColor(c)
        if (isGray) then
            return string.char(c.r, c.a)
        end
        return string.char(c.r, c.g, c.b, c.a)
    end

    local pixelMap, backgroundMap = {}, {}
    local pattern = isGray and ".." or "...."

    if (isIndexed) then
        pattern = "."
        for i = 0, 255 do
            pixelMap[string.char(i)] = string.char(0)
        end
        for newIdx, node in ipairs(nodes) do
            for _, oldIdx in ipairs(node.indices) do
                if (oldIdx <= 255) then
                    pixelMap[string.char(oldIdx)] = string.char(newIdx)
                end
            end
        end
        for key, value in pairs(pixelMap) do
            backgroundMap[key] = value
        end
        -- Transparent pixels stay transparent (except on a Background layer)
        if (transparentIndex >= 0) then
            pixelMap[string.char(transparentIndex)] = string.char(0)
        end
    else
        for _, node in ipairs(nodes) do
            local target = packColor(node)
            for _, oldIdx in ipairs(node.indices) do
                pixelMap[packColor(original[oldIdx])] = target
            end
        end
        backgroundMap = pixelMap
    end

    -- Wrap all image edits and palette updates into a single Undo Transaction
    app.transaction("Merge Similar Colors", function()
        -- 1. Remap pixels in bulk. Assigning cel.image makes the change undoable.
        local done = {} -- linked cels share one image; only remap it once
        for _, cel in ipairs(sprite.cels) do
            if (not done[cel.image.id]) then
                local oldBytes = cel.image.bytes
                local map = cel.layer.isBackground and backgroundMap or pixelMap
                local newBytes = oldBytes:gsub(pattern, map) -- unmatched pixels stay as they are
                if (newBytes ~= oldBytes) then
                    local img = cel.image:clone()
                    img.bytes = newBytes
                    cel.image = img
                end
                done[cel.image.id] = true
            end
        end

        -- 2. Update the palette in one step
        local pal = Palette(#nodes + 1)
        pal:setColor(0, Color{ r = 0, g = 0, b = 0, a = 0 })
        for idx, node in ipairs(nodes) do
            pal:setColor(idx, Color{ r = node.r, g = node.g, b = node.b, a = node.a })
        end
        sprite:setPalette(pal)

        if (isIndexed) then
            sprite.transparentColor = 0
        end
    end)

    app.refresh()
    app.alert(string.format("Success! Palette reduced from %d to %d colors.", numColors, #nodes + 1))
end

-- ------------------------------------------------------------------------------
-- User Interface Dialog
-- ------------------------------------------------------------------------------

local dlg = Dialog("Merge Similar Colors")

dlg:combobox{
    id = "metric",
    label = "Distance Metric:",
    option = "RGB Distance",
    options = { "RGB Distance", "CIE Lab Color" }
}

dlg:number{
    id = "threshold",
    label = "Similarity Threshold (%):",
    text = "95.0",
    decimals = 2
}

dlg:separator()

dlg:button{
    id = "merge",
    text = "Merge",
    onclick = function()
        local data = dlg.data
        local metric = data.metric
        local threshold = tonumber(data.threshold) or 95.0

        if (threshold < 0 or threshold > 100) then
            app.alert("Please enter a valid percentage threshold between 0 and 100.")
            return
        end

        dlg:close()
        mergePaletteColors(metric, threshold)
    end
}

dlg:button{
    id = "cancel",
    text = "Cancel",
    onclick = function()
        dlg:close()
    end
}

dlg:show()
