if type(assert) == "function" or not assert.are then
    local baseAssert = assert

    local function deepEqual(a, b, visited)
        if a == b then
            return true
        end

        if type(a) ~= type(b) then
            return false
        end

        if type(a) ~= "table" then
            return false
        end

        visited = visited or {}
        if visited[a] and visited[a][b] then
            return true
        end

        visited[a] = visited[a] or {}
        visited[a][b] = true

        local countA = 0
        for key, value in pairs(a) do
            countA = countA + 1
            if not deepEqual(value, b[key], visited) then
                return false
            end
        end

        local countB = 0
        for _ in pairs(b) do
            countB = countB + 1
        end

        return countA == countB
    end

    local fallbackAssert = function(condition, message, ...)
        return baseAssert(condition, message, ...)
    end

    fallbackAssert.are = {
        equal = function(actual, expected, message)
            return baseAssert(
                actual == expected,
                message or string.format("Expected %s but got %s", tostring(expected), tostring(actual))
            )
        end,
        same = function(actual, expected, message)
            return baseAssert(
                deepEqual(actual, expected),
                message or "Tables are not the same"
            )
        end,
    }

    fallbackAssert.is_true = function(value, message)
        return baseAssert(value ~= nil and value ~= false, message or "Expected truthy value")
    end

    fallbackAssert.is_not_nil = function(value, message)
        return baseAssert(value ~= nil, message or "Expected value to be non-nil")
    end

    assert = fallbackAssert
end

if not _G.describe then
    local afterEach

    function describe(_, suite)
        suite()
    end

    function it(name, spec)
        local ok, err = pcall(spec)
        if not ok then
            error(string.format("Test '%s' failed: %s", name, err))
        end
        if afterEach then
            afterEach()
        end
    end

    function after_each(callback)
        afterEach = callback
    end
end

local function buildHs(state)
    local hs = {}

    hs.application = {
        frontmostApplication = function()
            local app = {}
            function app:activate()
                state.frontmostActivated = true
            end
            return app
        end,
    }

    hs.fnutils = {
        imap = function(list, fn)
            local results = {}
            for index, value in ipairs(list) do
                results[index] = fn(value)
            end
            return results
        end,
    }

    hs.json = {
        decode = function(data)
            return data
        end,
    }

    hs.eventtap = {
        keyStrokes = function(text)
            state.keystrokes = text
        end,
    }

    hs.pasteboard = {
        setContents = function(text)
            state.clipboard = text
        end,
    }

    hs.alert = {
        show = function(message)
            state.alertMessage = message
        end,
    }

    hs.http = {
        encodeForQuery = function(query)
            state.lastEncodedQuery = query
            return (query:gsub(" ", "+"))
        end,
        asyncGet = function(url, _, callback)
            state.httpRequests[#state.httpRequests + 1] = url
            local response = table.remove(state.httpResponses, 1)
            if response then
                callback(response.status, response.data)
            else
                callback(nil, nil)
            end
        end,
    }

    local function resolveHotkeyId(mods, key)
        if type(mods) == "table" then
            return table.concat(mods, "+") .. ":" .. key
        end
        if mods == '' or mods == nil then
            return ":" .. key
        end
        return tostring(mods) .. ":" .. key
    end

    hs.hotkey = {
        bind = function(mods, key, callback)
            local binding = {
                mods = mods,
                key = key,
                callback = callback,
            }
            function binding:delete()
                self.deleted = true
            end
            local id = resolveHotkeyId(mods, key)
            state.hotkeys[id] = binding
            return binding
        end,
    }

    hs.chooser = {
        new = function(callback)
            local chooser = {
                _choices = {},
                _choicesHistory = {},
                _query = "",
                _selectedRow = nil,
            }

            function chooser:choices(list)
                if list ~= nil then
                    self._choices = list
                    table.insert(self._choicesHistory, list)
                end
                return self._choices
            end

            function chooser:query(value)
                if value ~= nil then
                    self._query = value
                end
                return self._query
            end

            function chooser:queryChangedCallback(cb)
                self._queryChangedCallback = cb
            end

            function chooser:searchSubText(_)
            end

            function chooser:show()
                state.chooserShowCount = (state.chooserShowCount or 0) + 1
            end

            function chooser:hide()
                state.chooserHidden = true
            end

            function chooser:selectedRow()
                return self._selectedRow
            end

            function chooser:setSelectedRow(row)
                self._selectedRow = row
            end

            state.lastChooser = chooser
            state.chooserCallback = callback
            return chooser
        end,
    }

    return hs
end

local function setupAnycomplete()
    local state = {
        httpResponses = {},
        httpRequests = {},
        hotkeys = {},
    }

    _G.hs = buildHs(state)
    local anycomplete = dofile("init.lua")

    return anycomplete, state
end

local function enqueueResponse(state, response)
    state.httpResponses[#state.httpResponses + 1] = response
end

local function googleResponse(...)
    return {
        status = 200,
        data = {
            {},
            { ... },
        },
    }
end

local function duckDuckGoResponse(...)
    local phrases = {}
    for index, phrase in ipairs({ ... }) do
        phrases[index] = { phrase = phrase }
    end
    return {
        status = 200,
        data = phrases,
    }
end

describe("Anycomplete functional behavior", function()
    after_each(function()
        _G.hs = nil
    end)

    it("fetches Google suggestions and types the chosen result", function()
        local anycomplete, state = setupAnycomplete()
        enqueueResponse(state, googleResponse("first", "second"))

        anycomplete:anycomplete()
        local chooser = state.lastChooser
        assert.is_not_nil(chooser)
        chooser:query("ham")
        chooser._queryChangedCallback()

        assert.are.equal(
            "https://suggestqueries.google.com/complete/search?client=firefox&q=ham",
            state.httpRequests[1]
        )

        assert.are.same({ { text = "first" }, { text = "second" } }, chooser._choices)

        chooser:setSelectedRow(2)
        state.chooserCallback(chooser._choices[2])

        assert.are.equal("second", state.keystrokes)
        assert.is_true(state.frontmostActivated)
        assert.is_true(state.hotkeys[":tab"].deleted)
        assert.is_true(state.hotkeys["cmd:c"].deleted)
    end)

    it("uses the tab hotkey to seed the query with the selected suggestion", function()
        local anycomplete, state = setupAnycomplete()
        enqueueResponse(state, googleResponse("alpha"))
        enqueueResponse(state, googleResponse("beta"))

        anycomplete:anycomplete()
        local chooser = state.lastChooser
        chooser:query("a")
        chooser._queryChangedCallback()
        chooser:setSelectedRow(1)

        state.hotkeys[":tab"].callback()

        assert.are.equal("alpha", chooser:query())
        assert.are.same({}, chooser._choicesHistory[#chooser._choicesHistory - 1])
        assert.are.same({ { text = "beta" } }, chooser._choices)
        assert.are.equal(2, #state.httpRequests)
    end)

    it("copies the selected suggestion with the copy hotkey", function()
        local anycomplete, state = setupAnycomplete()
        enqueueResponse(state, googleResponse("copy me"))

        anycomplete:anycomplete()
        local chooser = state.lastChooser
        chooser:query("co")
        chooser._queryChangedCallback()
        chooser:setSelectedRow(1)

        state.hotkeys["cmd:c"].callback()

        assert.is_true(state.chooserHidden)
        assert.are.equal("copy me", state.clipboard)
        assert.are.equal("Copied to clipboard", state.alertMessage)
    end)

    it("translates DuckDuckGo results into chooser choices", function()
        local anycomplete, state = setupAnycomplete()
        anycomplete.engine = "duckduckgo"
        enqueueResponse(state, duckDuckGoResponse("duck", "goose"))

        anycomplete:anycomplete()
        local chooser = state.lastChooser
        chooser:query("duck")
        chooser._queryChangedCallback()

        assert.are.equal("https://duckduckgo.com/ac/?q=duck", state.httpRequests[1])
        assert.are.same({ { text = "duck" }, { text = "goose" } }, chooser._choices)
    end)
end)
