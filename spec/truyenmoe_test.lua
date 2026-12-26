-- spec/truyenmoe_test.lua
-- Unit tests cho nguồn Mòe Truyện (truyen.moe)
-- Mock http_client bằng package.preload theo pattern mangadex_test.lua

local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    root .. "/spec/support/?.lua",
    package.path,
}, ";")

-- ─── Mock HTTP client ────────────────────────────────────────────────────────
local responses, requests = {}, {}
local Http = {}

function Http:get(url, headers)
    requests[#requests + 1] = { url = url, headers = headers }
    for pattern, body in pairs(responses) do
        if url:find(pattern, 1, true) then return body end
    end
    return nil, "missing fixture: " .. tostring(url)
end

function Http:postForm(url, data, headers)
    return nil, "not implemented in mock"
end

package.preload["truyenviet/http_client"] = function() return Http end
package.preload["json"]       = function() return require("mini_json") end
package.preload["socket.url"] = function()
    return { absolute = function(_, href) return href end }
end
package.preload["util"] = function()
    return {
        htmlEntitiesToUtf8 = function(v) return v end,
        stringLower = string.lower,
        urlEncode = function(s)
            return (s:gsub("[^%w%-_%.~]", function(c)
                return string.format("%%%02X", string.byte(c))
            end))
        end,
    }
end

-- ─── Load source ─────────────────────────────────────────────────────────────
local Source = require("truyenviet/sources/truyenmoe")
local tests_run = 0
local tests_failed = 0

local function assertEqual(expected, actual, message)
    tests_run = tests_run + 1
    if expected ~= actual then
        tests_failed = tests_failed + 1
        io.stderr:write(string.format("FAIL [%s]: expected %s, got %s\n",
            message, tostring(expected), tostring(actual)))
    end
end

local function assertNotNil(actual, message)
    tests_run = tests_run + 1
    if actual == nil then
        tests_failed = tests_failed + 1
        io.stderr:write(string.format("FAIL [%s]: expected non-nil, got nil\n", message))
    end
end

local function assertContains(str, substr, message)
    tests_run = tests_run + 1
    if type(str) ~= "string" or not str:find(substr, 1, true) then
        tests_failed = tests_failed + 1
        io.stderr:write(string.format("FAIL [%s]: '%s' not found in '%s'\n",
            message, tostring(substr), tostring(str)))
    end
end

-- ─── Fixture: source metadata ────────────────────────────────────────────────
assertEqual("truyenmoe", Source.id,   "Source ID")
assertEqual("comic",     Source.kind, "Source kind")
assertContains(Source.base_url, "truyen.moe", "Base URL")

-- ─── Fixture: search JSON ────────────────────────────────────────────────────
-- Mẫu thực tế từ GET https://truyen.moe/search?q=naruto&limit=20
responses["/search?q=naruto"] = [[{
    "ok": true,
    "query": "naruto",
    "items": [
        {
            "id": 2758,
            "contentType": "manga",
            "slug": "2758-naruto",
            "title": "Naruto",
            "cover": "https://p21-lp-sg.ibyteimg.com/tos-alisg-i-375lmtcpo0-sg/4b44d6fd6c0143f1b9010348524f58cc~tplv-375lmtcpo0-resize:262:417.webp",
            "coverUpdatedAt": 1794036131932,
            "status": "Hoàn thành",
            "isAdult": false
        },
        {
            "id": 3001,
            "contentType": "manga",
            "slug": "3001-naruto-gaiden",
            "title": "Naruto Gaiden",
            "cover": null,
            "coverUpdatedAt": null,
            "status": "Hoàn thành",
            "isAdult": false
        },
        {
            "id": 9999,
            "contentType": "novel",
            "slug": "9999-naruto-novel",
            "title": "Naruto Light Novel",
            "cover": null,
            "coverUpdatedAt": null,
            "status": "Hoàn thành",
            "isAdult": false
        }
    ]
}]]

local search_results = Source:search("naruto")
assertNotNil(search_results, "Search returns non-nil")
-- Chỉ manga (không phải novel) → 2 kết quả
assertEqual(2, #search_results, "Search: chỉ trả manga (bỏ novel)")
assertEqual("Naruto", search_results[1].title, "Search: title đúng")
assertContains(search_results[1].url, "2758-naruto", "Search: URL chứa slug")
assertEqual(true, search_results[1].completed, "Search: trạng thái hoàn thành")
assertEqual("comic", search_results[1].kind, "Search: kind = comic")
assertNotNil(search_results[1].cover_url, "Search: có cover_url")
assertEqual(nil, search_results[2].cover_url, "Search: null cover → nil")

-- ─── Fixture: hot listing Markdown ──────────────────────────────────────────
-- Mẫu thực tế từ GET https://truyen.moe/api/markdown/manga
responses["/api/markdown/manga"] = [[
# Danh sách truyện tranh

## Truyện nổi bật

- [Naruto](https://truyen.moe/manga/2758-naruto) — Ninja huyền thoại
- [One Piece](https://truyen.moe/manga/100-one-piece) — Vua Hải Tặc
- [Dragon Ball](https://truyen.moe/manga/50-dragon-ball) — Bảy Viên Ngọc Rồng

## Phân trang

[Trang sau](?page=2)
]]

local hot = Source:getHot(1)
assertNotNil(hot, "getHot returns non-nil")
assertEqual(3, #hot.stories, "getHot: 3 truyện")
assertEqual("Naruto", hot.stories[1].title, "getHot: tiêu đề đúng")
assertContains(hot.stories[1].url, "manga/2758-naruto", "getHot: URL manga")
assertEqual("comic", hot.stories[1].kind, "getHot: kind comic")
assertEqual(2, hot.total_pages, "getHot: có trang sau → total_pages=2")
assertEqual(1, hot.page, "getHot: trang 1")

-- ─── Fixture: chi tiết truyện Markdown ──────────────────────────────────────
-- Mẫu thực tế từ GET https://truyen.moe/api/markdown/manga/2758-naruto
responses["/api/markdown/manga/2758-naruto"] = [[
# Naruto

Naruto Uzumaki là cậu bé ước mơ trở thành Hokage — vị trí lãnh đạo cao nhất của làng Lá.
Dù bị bạn bè xa lánh vì mang trong người cáo chín đuôi, cậu không bao giờ từ bỏ ước mơ của mình.

## Thông tin

- Tên khác — Naruto Shippuden
- Tác giả — Masashi Kishimoto
- Thể loại — Action, Adventure, Fantasy, Shounen
- Tình trạng — Hoàn thành

## Chương

- [Chương 700](https://truyen.moe/manga/2758-naruto/chapters/700) — Naruto Uzumaki!!
- [Chương 2](https://truyen.moe/manga/2758-naruto/chapters/2) — Konohamaru!
- [Chương 1](https://truyen.moe/manga/2758-naruto/chapters/1) — Uzumaki Naruto!!

## Danh sách chương

[Đọc tiếp danh sách chương](?chapterPage=2)
]]

local story = {
    source_id = "truyenmoe",
    url       = "https://truyen.moe/manga/2758-naruto",
    title     = "Naruto",
}

-- getStoryDetails
local details = Source:getStoryDetails(story)
assertNotNil(details, "getStoryDetails non-nil")
assertEqual("Naruto", details.title, "Details: title")
assertEqual("Masashi Kishimoto", details.author, "Details: author")
assertEqual(true, details.completed, "Details: completed")
assertEqual(4, #details.genres, "Details: 4 genres")
assertEqual("Action", details.genres[1], "Details: genre[1]")
assertNotNil(details.summary, "Details: summary non-nil")
assertContains(details.summary, "Hokage", "Details: summary nội dung")

-- getStoryPage: danh sách chương
local page_result = Source:getStoryPage(story, 1)
assertNotNil(page_result, "getStoryPage non-nil")
assertNotNil(page_result.chapters, "getStoryPage: có chapters")
assertEqual(3, #page_result.chapters, "getStoryPage: 3 chương")
-- Sắp xếp tăng dần → chương 1 đầu tiên
assertEqual(1, page_result.chapters[1].number, "getStoryPage: chương 1 đầu")
assertEqual(700, page_result.chapters[3].number, "getStoryPage: chương 700 cuối")
assertEqual(2, page_result.total_pages, "getStoryPage: total_pages=2 (có trang sau)")
-- URL chương hợp lệ
assertContains(page_result.chapters[1].url, "/chapters/1", "Chapter URL chứa /chapters/1")

-- ─── Fixture: chương VIP ─────────────────────────────────────────────────────
responses["/api/markdown/manga/vip-test"] = [[
# VIP Test

## Thông tin
- Tác giả — Test Author
- Tình trạng — Còn tiếp

## Chương

- [Chương 1 🔒](https://truyen.moe/manga/vip-test/chapters/1) — Chương VIP
- [Chương 2](https://truyen.moe/manga/vip-test/chapters/2) — Chương thường
]]

local vip_story = { source_id = "truyenmoe", url = "https://truyen.moe/manga/vip-test" }
local vip_page = Source:getStoryPage(vip_story, 1)
assertNotNil(vip_page, "VIP story page non-nil")
assertEqual(2, #vip_page.chapters, "VIP story: 2 chương")
assertEqual(true, vip_page.chapters[1].is_locked, "Chương 1: is_locked=true (🔒)")
assertEqual(nil, vip_page.chapters[2].is_locked or nil, "Chương 2: không bị khóa")
-- Title chương VIP có "[VIP]"
assertContains(vip_page.chapters[1].title, "[VIP]", "Chương VIP có nhãn [VIP] trong title")

-- ─── getChapter: trả nil + thông báo DRM ────────────────────────────────────
local free_chapter = {
    source_id = "truyenmoe",
    url       = "https://truyen.moe/manga/2758-naruto/chapters/1",
    title     = "Chương 1",
    is_locked = false,
}
local result, err = Source:getChapter(free_chapter)
assertEqual(nil, result, "getChapter: result là nil (DRM)")
assertNotNil(err, "getChapter: err non-nil")
assertContains(err, "IMGX", "getChapter: err đề cập IMGX")
assertContains(err, "truyen.moe/manga/2758-naruto/chapters/1", "getChapter: err chứa URL")

-- getChapter chương VIP
local vip_chapter = {
    source_id = "truyenmoe",
    url       = "https://truyen.moe/manga/vip-test/chapters/1",
    title     = "Chương 1 VIP",
    is_locked = true,
}
local vip_result, vip_err = Source:getChapter(vip_chapter)
assertEqual(nil, vip_result, "getChapter VIP: result nil")
assertContains(vip_err, "VIP", "getChapter VIP: err đề cập VIP")

-- ─── fetchSearchMeta ─────────────────────────────────────────────────────────
local meta_story = { source_id = "truyenmoe", url = "https://truyen.moe/manga/2758-naruto" }
local meta = Source:fetchSearchMeta(meta_story)
assertEqual(true, meta.completed, "fetchSearchMeta: completed")
assertEqual(700, meta.latest_chapter, "fetchSearchMeta: latest_chapter=700")

-- ─── Report ──────────────────────────────────────────────────────────────────
if tests_failed > 0 then
    io.stderr:write(string.format("\ntruyenmoe_test: %d/%d FAILED\n", tests_failed, tests_run))
    os.exit(1)
else
    io.write(string.format("truyenmoe_test: %d tests passed\n", tests_run))
end
