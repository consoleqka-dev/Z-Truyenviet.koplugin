local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    root .. "/spec/support/?.lua",
    package.path,
}, ";")

local responses, requests = {}, {}
local Http = {}

function Http:get(url, headers)
    requests[#requests + 1] = { url = url, headers = headers }
    for pattern, body in pairs(responses) do
        if url:find(pattern, 1, true) then return body end
    end
    return nil, "missing fixture " .. url
end

package.preload["truyenviet/http_client"] = function() return Http end
package.preload["json"] = function() return require("mini_json") end
package.preload["socket.url"] = function()
    return { absolute = function(base, href) return base .. href end }
end
package.preload["util"] = function()
    return {
        htmlEntitiesToUtf8 = function(value)
            return (value:gsub("&quot;", '"'):gsub("&amp;", "&"))
        end,
        stringLower = string.lower,
        urlEncode = function(value)
            return (value:gsub("[^%w%-_%.~]", function(char)
                return string.format("%%%02X", char:byte())
            end))
        end,
    }
end

local Source = require("truyenviet/sources/xtruyen")

local function assertEqual(expected, actual, message)
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)), 2)
    end
end

-- Danh sách và tìm kiếm dùng cùng khung "xt-archive-item".
local function archiveItem(slug, title, chapter, full)
    return [[<article class="xt-archive-item">
<a class="xt-archive-thumb" href="/truyen/]] .. slug .. [[/" title="]] .. title .. [[">
<img src="https://thumb.xtruyen.vn/]] .. slug .. [[.webp" alt="" width="60" height="85">]]
        .. (full and [[<span class="xt-badge-full">FULL</span>]] or "") .. [[</a>
<div class="xt-archive-info"><h3 class="xt-archive-title"><a href="/truyen/]] .. slug .. [[/">]] .. title .. [[ (MP3)</a></h3>
<div class="xt-archive-chap"> <a href="/truyen/]] .. slug .. [[/chuong-]] .. chapter .. [[/">chương</a></div></div></article>]]
end

responses["m_orderby=trending&status=end&page=2"] = archiveItem("tien-nghich", "Tiên Nghịch", 1976, true)
    .. archiveItem("de-ba", "Đế Bá &amp; Ta", 7196, false)
    .. [[<a href="/truyen/?m_orderby=trending&status=end&page=2324">cuối</a>]]
local completed = Source:getCompleted(2)
assertEqual(2, #completed.stories, "Reads every story")
local first = completed.stories[1]
assertEqual("Tiên Nghịch", first.title, "Clean title, no MP3 suffix")
assertEqual("https://xtruyen.vn/truyen/tien-nghich/", first.url, "Story URL")
assertEqual("https://img.xtruyen.vn/tien-nghich.webp", first.cover_url, "Large cover")
assertEqual(1976, first.latest_chapter, "Latest chapter number")
assertEqual(true, first.completed, "FULL badge")
assertEqual("Đế Bá & Ta", completed.stories[2].title, "Entities decoded")
assertEqual(false, completed.stories[2].completed, "No badge")
assertEqual(2324, completed.total_pages, "Last page from pager")

responses["/?s=ti%C3%AAn+ngh%E1%BB%8Bch&post_type=wp-manga"] = archiveItem("tien-nghich", "Tiên Nghịch", 1976, true)
assertEqual(1, #Source:search("tiên nghịch"), "Search results")

-- Trang truyện và mục lục theo nhóm.
local story = { url = "https://xtruyen.vn/truyen/tien-nghich/", title = "Tiên Nghịch" }
responses["/truyen/tien-nghich/"] = [[
<div class="xt-meta-row"> <span class="xt-meta-label">Tác giả</span> <div class="xt-meta-val xt-meta-clamp"> <a href="/tacgia/Nhi-Can/">Nhĩ Căn</a> </div> </div>
<div class="xt-meta-row"><span class="xt-meta-label">Thể loại</span><div class="xt-meta-val"><a href="/theloai/kiem-hiep/">Kiếm Hiệp</a>, <a href="/theloai/tien-hiep/">Tiên Hiệp</a></div></div>
<div class="xt-meta-row"><span class="xt-meta-label">Trạng thái</span><div class="xt-meta-val"><span class="badge badge-full">Hoàn thành</span></div></div>
<div class="xt-synopsis-body is-collapsed" id="xtSynopsisBody"> Vương Lâm có một &quot;hạt châu&quot;.<br /> Hết. </div> <button type="button">Xem thêm</button>
<section class="widget" id="chapterListSection" data-post-id="2261255" data-slug="tien-nghich">
<details class="chap-group xt-chap-group" open data-loaded="1" data-volume-id="-1" data-offset="0" data-limit="100"><summary>Chương 1 - 100</summary></details>
<details class="chap-group xt-chap-group"  data-volume-id="-1" data-offset="100" data-limit="100"><summary>Chương 101 - 200</summary></details>
</section>]]
responses["offset=0&limit=100"] = [[{"ok":true,"items":[
 {"id":1,"slug":"chuong-1","title":"chương 1: Ly hương","url":"/truyen/tien-nghich/chuong-1/"},
 {"id":2,"slug":"chuong-2","title":"","url":"/truyen/tien-nghich/chuong-2/"}]}]]
responses["offset=100&limit=100"] = [[{"ok":true,"items":[
 {"id":101,"slug":"chuong-101","title":"chương 101: Đi","url":"/truyen/tien-nghich/chuong-101/"}]}]]

local page = Source:getStoryPage(story, 1)
assertEqual(2, page.total_pages, "One page per chapter group")
assertEqual(2, #page.chapters, "Chapters of the first group")
assertEqual("Chương 1: Ly hương", page.chapters[1].title, "Capitalised title")
assertEqual("chuong-2", page.chapters[2].title, "Slug when title is empty")
assertEqual("https://xtruyen.vn/truyen/tien-nghich/chuong-1/", page.chapters[1].url, "Chapter URL")
assertEqual("Nhĩ Căn", page.story.details.author, "Author")
assertEqual("Hoàn thành", page.story.details.status, "Status")
assertEqual("Tiên Hiệp", page.story.details.genres[2], "Genres")
assertEqual('Vương Lâm có một "hạt châu".\nHết.', page.story.details.description, "Synopsis")
assertEqual(true, requests[#requests].url:find("post_id=2261255&order=asc&slug=tien-nghich", 1, true) ~= nil,
    "Chapter API query")
assertEqual(nil, requests[#requests].url:find("volume_id", 1, true), "No volume filter for -1")

local before = #requests
local second = Source:getStoryPage(story, 2)
assertEqual("Chương 101: Đi", second.chapters[1].title, "Second group")
assertEqual(before + 1, #requests, "Page 2 reuses the cached index")

responses["offset=0&limit=100"] = "<html>challenge</html>"
local failed, reason = Source:getStoryPage(story, 1)
assertEqual(nil, failed, "Unreadable chapter list is an error")
assertEqual("XTruyen trả mục lục không đọc được", reason, "Readable reason")

-- Nội dung bị mã hoá: không tải, chỉ đưa đường dẫn.
local chapter = { url = "https://xtruyen.vn/truyen/tien-nghich/chuong-1/" }
local payload, message = Source:getChapter(chapter)
assertEqual(nil, payload, "No truncated preview as content")
assertEqual(true, message:find(chapter.url, 1, true) ~= nil, "Link in message")
assertEqual(true, Source.browse_only, "No download buttons")

io.write("xtruyen_test: passed\n")
