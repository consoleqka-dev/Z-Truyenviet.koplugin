package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local requested = {}
local listing_html = [[
<div class="slide"><div class="item"><a href="/truyen-noi-bat"><h3>Ô quảng bá</h3></a></div></div>
<div class="listing"><div class="inner">
  <div class="item"><div class="cover"><a href="/truyen-mot"><img src="/media/book/mot.jpg"></a></div>
    <div class="info"><h3><a href="/truyen-mot" title="Truyện Một">Truyện Một</a></h3>
    <p class="line"><span>Số chương</span>: 93</p></div></div>
  <div class="item"><div class="cover"><a href="/truyen-hai"><img src="/media/book/hai.jpg"></a></div>
    <div class="info"><h3><a href="/truyen-hai" title="Truyện Hai">Truyện Hai</a></h3></div></div>
</div></div>
<div class="pagination"><a href="/truyen-full?page=2">2</a><a href="/truyen-full?page=4">4</a></div>
]]

package.loaded["truyenviet/http_client"] = {
    get = function(_, url)
        table.insert(requested, url)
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
local base = TruyenQQ.base_url

local result = assert(TruyenQQ:getCompleted(1))
assert(requested[#requested] == base .. "/truyen-full", requested[#requested])
assert(#result.stories == 2, "chỉ lấy truyện trong khung listing: " .. #result.stories)
assert(result.stories[1].title == "Truyện Một")
assert(result.stories[1].url == base .. "/truyen-mot")
assert(result.stories[1].cover_url == base .. "/media/book/mot.jpg")
assert(result.stories[1].chapter_count == 93)
assert(result.total_pages == 4, tostring(result.total_pages))

assert(TruyenQQ:getCompleted(3))
assert(requested[#requested] == base .. "/truyen-full?page=3", requested[#requested])
assert(TruyenQQ:getHot(1))
assert(requested[#requested] == base .. "/truyen-hot", requested[#requested])
assert(TruyenQQ:getUpdating(2))
assert(requested[#requested] == base .. "/truyen-moi?page=2", requested[#requested])

local genre = assert(TruyenQQ:getGenre({ name = "Action", url = base .. "/the-loai/action" }, 2))
assert(requested[#requested] == base .. "/the-loai/action?page=2", requested[#requested])
assert(genre.title == "Action" and #genre.stories == 2)

print("truyenqq_listing_test: passed")
