package.path = "./truyenviet.koplugin/?.lua;" .. package.path

-- Mỗi khóa là một "chuỗi JSON" giả ứng với bảng đã giải mã.
local documents = {
    search = { data = { { slug = "mot", title = "Truyện Một", cover_url = "https://cdn.test/1.webp", latest_chapter = "8-3" } } },
    story = {
        slug = "mot", status = "Full", genres = { "Manga", { genre = "Drama" } },
        description = "<p>Mô tả</p>",
        chapters = {
            { chapter_slug = "8-3", title = "Chapter 8.3\n     8 phút trước" },
            { chapter_slug = "2", title = "Chapter 2", locked = true },
            { chapter_slug = "1", title = "" },
        },
    },
    images = {
        { page_index = 2, image_url = "https://cdn.test/b.webp" },
        { page_index = 1, image_url = "https://cdn.test/a.webp", src = "/img/a.webp" },
    },
    empty = {},
    genres = { { genre = "Manga" } },
    listing = { page = 2, pages = 106, data = { { slug = "mot", title = "Truyện Một" } } },
}

local requested = {}
local responses = {}
local http_error
local function respond(_, url)
    table.insert(requested, url)
    local body = responses[url]
    if body then
        return body
    end
    return nil, http_error or "HTTP 404"
end
package.loaded["truyenviet/http_client"] = { get = respond, getJson = respond }
package.loaded["util"] = {
    htmlEntitiesToUtf8 = function(value) return value end,
    urlEncode = function(value) return value end,
    stringLower = string.lower,
    jsonDecode = function(value) return documents[value] end,
}
package.loaded["socket.url"] = {
    absolute = function(base, href)
        if href:match("^https?://") then
            return href
        end
        return base:match("^(https?://[^/]+)") .. href
    end,
}

local Source = require("truyenviet/sources/dualeo")
local base = Source.base_url

responses[base .. "/api/comics/search?q=mot&limit=20"] = "search"
local stories = assert(Source:search("mot"))
assert(stories[1].url == base .. "/truyen-tranh/mot")
assert(stories[1].latest_chapter == 8.3, tostring(stories[1].latest_chapter))

-- Truyện lưu từ tên miền cũ vẫn mở được qua API theo slug.
local old = { title = "Truyện Một", url = "https://dualeotruyenhn.com/truyen-tranh/mot" }
responses[base .. "/api/comics/mot"] = "story"
local page = assert(Source:getStoryPage(old))
assert(#page.chapters == 2, "bỏ chương khóa: " .. #page.chapters)
assert(page.chapters[1].title == "Chapter 8.3", page.chapters[1].title)
assert(page.chapters[1].url == base .. "/truyen-tranh/mot/chapter-8-3")
assert(page.chapters[2].title == "Chapter 1")
assert(page.story.details.status == "Full" and #page.story.details.genres == 2)
assert(Source:fetchSearchMeta(old).completed == true)

responses[base .. "/api/images/mot/8-3"] = "images"
local chapter = assert(Source:getChapter(page.chapters[1]))
assert(#chapter.images == 2 and chapter.images[1].urls[1] == "https://cdn.test/a.webp")
assert(chapter.images[1].urls[2] == base .. "/img/a.webp")
assert(chapter.referer == base .. "/")

responses[base .. "/api/images/mot/1"] = "empty"
local none, empty_err = Source:getChapter(page.chapters[2])
assert(none == nil and empty_err == "Chương này hiện chưa có ảnh", tostring(empty_err))

responses[base .. "/api/comics/latest?page=2&limit=20&status=Full"] = "listing"
responses[base .. "/api/genres"] = "genres"
local listing = assert(Source:getCompleted(2))
assert(listing.total_pages == 106 and listing.genres[1].genre_key == "Manga")

-- Cloudflare chặn thì báo lỗi đó, không chuyển sang đọc HTML.
http_error = "Bị chặn bởi Cloudflare"
local count = #requested
local blocked, blocked_err = Source:getStoryPage({ url = base .. "/truyen-tranh/khac" })
assert(blocked == nil and blocked_err == http_error and #requested == count + 1)

-- Tên miền không có API: đọc HTML như trước.
http_error = nil
responses[base .. "/truyen-tranh/html"] =
    '<div class="list-chapters"><a href="/truyen-tranh/html/chapter-1">Chapter 1</a></div>'
local html_page = assert(Source:getStoryPage({ url = "https://dualeotruyenbg.com/truyen-tranh/html" }))
assert(#html_page.chapters == 1, "đọc được mục lục HTML")

print("dualeo_api_test: passed")
