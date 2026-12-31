package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local requested = {}
local responses = {}
local function respond(_, url)
    table.insert(requested, url)
    if responses[url] then
        return responses[url]
    end
    return nil, "HTTP 500"
end
package.loaded["truyenviet/http_client"] = { get = respond }
package.loaded["truyenviet/debugger"] = { write = function() end }
package.loaded["util"] = {
    htmlEntitiesToUtf8 = function(value) return value end,
    urlEncode = function(value) return value end,
    stringLower = string.lower,
}
package.loaded["socket.url"] = {
    absolute = function(base, href)
        if href:match("^https?://") then
            return href
        end
        return base:match("^(https?://[^/]+)") .. href
    end,
}

local Haccbl = require("truyenviet/sources/haccbl")

local assertions = 0
local function assertEqual(expected, actual, message)
    assertions = assertions + 1
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)))
    end
end

local story_url = "https://haccbl.xyz/manga/demo/"
local page2_url = story_url .. "chapter/page/2/"

local function page(numbers, last_page)
    local parts = {}
    for _, number in ipairs(numbers) do
        table.insert(parts, string.format(
            '<div class="chapter-item"><a href="%schapter-%d/"><h3>Chapter %d</h3></a></div>',
            story_url, number, number))
    end
    for index = 1, last_page do
        table.insert(parts, string.format(
            '<a href="%schapter/page/%d/#chapter-list">%d</a>', story_url, index, index))
    end
    return table.concat(parts)
end

responses[story_url] = page({ 4, 3 }, 2)
responses[page2_url] = page({ 2, 1 }, 2)
local result = Haccbl:getStoryPage({ url = story_url, title = "Demo" }, 1)
assertEqual(4, #result.chapters, "gộp chương của mọi trang mục lục")
assertEqual("Chapter 4", result.chapters[1].title, "giữ thứ tự mới nhất trước")
assertEqual("Chapter 1", result.chapters[4].title, "chương cũ nhất ở cuối")
assertEqual(1, result.total_pages, "đã gộp thì chỉ còn một trang")

responses[page2_url] = nil
result = Haccbl:getStoryPage({ url = story_url, title = "Demo" }, 1)
assertEqual(2, #result.chapters, "thiếu một trang thì giữ trang đầu")
assertEqual(2, result.total_pages, "thiếu một trang thì giữ phân trang")

responses[story_url] = page({ 9 }, 21)
requested = {}
result = Haccbl:getStoryPage({ url = story_url, title = "Demo" }, 1)
assertEqual(1, #requested, "quá nhiều trang thì không tải gộp")
assertEqual(21, result.total_pages, "giữ phân trang cho truyện rất dài")

responses[story_url] = '<a href="' .. story_url .. 'chapter/page/1/">1</a>'
result = Haccbl:getStoryPage({ url = story_url, title = "Demo" }, 1)
assertEqual(0, #result.chapters, "liên kết phân trang không bị tính là chương")

print(string.format("haccbl_toc_test: %d assertions passed", assertions))
