package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local requested = {}
local listing_html = [[
<ul class="list_grid grid"><li>
  <div class="book_avatar"><a href="/truyen-tranh/mot-1"><img src="https://cdn.test/mot.jpg"></a></div>
  <div class="book_name qtip"><h3><a title="Truyện Một" href="/truyen-tranh/mot-1">Truyện Một</a></h3></div>
</li></ul>
<div class="page_redirect"><a href="/truyen-hoan-thanh/trang-2?status=2">2</a>
<a href="/truyen-hoan-thanh/trang-12?status=2">12</a></div>
]]

package.loaded["truyenviet/http_client"] = {
    get = function(_, url, headers)
        table.insert(requested, { url = url, referer = headers and headers["Referer"] })
        return listing_html
    end,
}
package.loaded["util"] = {
    htmlEntitiesToUtf8 = function(value) return value end,
    urlEncode = function(value) return value end,
}
package.loaded["socket.url"] = {
    absolute = function(base, href)
        if href:match("^https?://") then
            return href
        end
        return base:match("^(https?://[^/]+)") .. href
    end,
}

local TruyenQQ = require("truyenviet/sources/truyenqq")
local Source = require("truyenviet/sources/truyenqqko")
local base = "https://truyenqqko.com"

local function last()
    return requested[#requested]
end

assert(Source.id == "truyenqqko" and Source.name == "TruyenQQKo")
assert(Source.name ~= TruyenQQ.name and Source.base_url ~= TruyenQQ.base_url)

local result = assert(Source:getCompleted(1))
assert(last().url == base .. "/truyen-hoan-thanh", last().url)
assert(last().referer == base .. "/", last().referer)
assert(result.total_pages == 12, tostring(result.total_pages))
assert(result.stories[1].source_id == "truyenqqko")
assert(result.stories[1].url == base .. "/truyen-tranh/mot-1")

assert(Source:getCompleted(2))
assert(last().url == base .. "/truyen-hoan-thanh/trang-2?status=2", last().url)
assert(Source:getHot(1))
assert(last().url == base .. "/top-tuan", last().url)
assert(Source:getUpdating(3))
assert(last().url == base .. "/truyen-moi-cap-nhat/trang-3", last().url)
assert(Source:getGenre({ name = "Action", url = base .. "/the-loai/action-26" }, 2))
assert(last().url == base .. "/the-loai/action-26/trang-2", last().url)
assert(Source:getCoverHeaders()["Referer"] == base .. "/")

local chapter = assert(Source:parseChapter(
    '<h1 class="detail-title">Truyện Một -\n  Chapter 2</h1>'
        .. '<div id="page_1" class="page-chapter"><img src="/a.jpg"></div>',
    { title = "Chapter 2", url = base .. "/truyen-tranh/mot-1-chap-2" }
))
assert(chapter.referer == base .. "/" and chapter.images[1].urls[1] == base .. "/a.jpg")
assert(chapter.title == "Truyện Một - Chapter 2", chapter.title)

-- Nguồn TruyenQQ cũ vẫn dùng tên miền và đường dẫn của nó.
assert(TruyenQQ:getCompleted(2))
assert(last().url == TruyenQQ.base_url .. "/truyen-full?page=2", last().url)
assert(last().referer == TruyenQQ.base_url .. "/", last().referer)

print("truyenqqko_test: passed")
