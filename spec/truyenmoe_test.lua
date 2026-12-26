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
    local best
    for pattern in pairs(responses) do
        if url:find(pattern, 1, true) and (not best or #pattern > #best) then
            best = pattern
        end
    end
    if best then return responses[best] end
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
        htmlEntitiesToUtf8 = function(v)
            return (v:gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("&amp;", "&"))
        end,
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

-- Các fixture rút gọn từ phản hồi thật của truyen.moe.
assertEqual("truyenmoe", Source.id, "Source ID")
assertEqual("comic", Source.kind, "Source kind")
assertEqual(true, Source.browse_only, "Không tải được chương")
assertEqual(true, Source.reversed_chapters, "Mục lục của trang xếp mới nhất trước")

-- ─── Tìm kiếm JSON ───────────────────────────────────────────────────────────
responses["/search?q=naruto"] = [[{"ok":true,"query":"naruto","items":[
 {"id":2758,"contentType":"manga","slug":"2758-naruto","title":"Naruto",
  "cover":"https://cdn.example/a.webp#media-fallback=https%3A%2F%2Fu.truyen.moe%2Fa.webp","status":"Hoàn thành"},
 {"id":1156,"contentType":"manga","slug":"1156-renge","title":"Renge","cover":null,"status":"Còn tiếp"},
 {"id":9,"contentType":"novel","slug":"9-novel","title":"Novel","cover":null,"status":"Hoàn thành"}]}]]

local results = Source:search("naruto")
assertEqual(2, #results, "Tìm kiếm chỉ giữ truyện tranh")
assertEqual("https://truyen.moe/manga/2758-naruto", results[1].url, "URL truyện")
assertEqual(true, results[1].completed, "Hoàn thành")
assertEqual(false, results[2].completed, "Còn tiếp")
assertEqual("https://cdn.example/a.webp", results[1].cover_url, "Bỏ phần #media-fallback")
assertEqual("application/json", requests[#requests].headers.Accept, "API đòi Accept JSON")

-- ─── Danh mục HTML ───────────────────────────────────────────────────────────
local listing_html = [[<!DOCTYPE html><html><body>
<article class="manga-card manga-card--has-hover manga-card--list">
  <a href="/manga/1059-itoko"><div class="cover " >
    <img src="https://cdn.example/b.webp#media-fallback=x" srcset="x" alt="Bìa Itoko" />
    <span class="manga-badge is-ongoing">Còn tiếp</span>
    <span class="manga-chapter-label">Ch. 44</span>
  </div><div class="manga-body"><h3 title="Itoko no ko &amp; em">Itoko...</h3></div></a>
</article><article class="manga-card manga-card--list">
  <a href="/manga/7-done"><div class="cover"><span class="manga-badge is-done">Hoàn thành</span></div>
  <div class="manga-body"><h3 title="Done">Done</h3></div></a>
</article>
<a href="/manga?page=2" data-manga-catalog-page="2">2</a><a data-manga-catalog-page="115">115</a>
</body></html>]]
responses["truyen.moe/manga?"] = listing_html

local hot = Source:getHot(1)
assertEqual("https://truyen.moe/manga?sort=views_desc", requests[#requests].url, "Hot theo lượt xem")
assertEqual(2, #hot.stories, "Hot: 2 truyện")
assertEqual("Itoko no ko & em", hot.stories[1].title, "Tên đầy đủ, đã giải mã")
assertEqual("https://cdn.example/b.webp", hot.stories[1].cover_url, "Bìa trong danh mục")
assertEqual(44, hot.stories[1].latest_chapter, "Chương mới nhất")
assertEqual(false, hot.stories[1].completed, "Còn tiếp")
assertEqual(true, hot.stories[2].completed, "Hoàn thành")
assertEqual(115, hot.total_pages, "Tổng số trang")

Source:getCompleted(3)
assertEqual("https://truyen.moe/manga?status=Ho%C3%A0n%20th%C3%A0nh&page=3",
    requests[#requests].url, "Lọc hoàn thành, trang 3")
responses["truyen.moe/manga"] = listing_html
Source:getUpdating(1)
assertEqual("https://truyen.moe/manga", requests[#requests].url, "Mới cập nhật là danh mục mặc định")

-- ─── Mục lục HTML ────────────────────────────────────────────────────────────
responses["truyen.moe/manga/380-hxh"] = [[<!DOCTYPE html><meta property="og:image" content="https://cdn.example/c.webp#x" />
<a href="/manga/380-hxh/chapters/1">Đọc từ đầu</a>
<ul class="chapter-list">
<li class="chapter" data-chapter-id="1">
 <a class="chapter-link" href="/manga/380-hxh/chapters/133" data-chapter-number="133">
 <span class="chapter-title" title="Chương 133: Cách phòng thủ">x</span></a></li>
<li class="chapter" data-chapter-id="2">
 <a class="chapter-link" href="/manga/380-hxh/chapters/155" data-chapter-number="155">
 <span class="chapter-title" title="Thủ lĩnh &amp; ác quỷ">x</span>
 <span class="chapter-lock-icon" title="Chương có mật khẩu"></span></a></li>
<li class="chapter" data-chapter-id="3">
 <a class="chapter-link" href="/manga/380-hxh/chapters/10.5" data-chapter-number="10.5"></a></li>
</ul>
<a href="/manga/380-hxh?chapterPage=2">2</a><a href="/manga/380-hxh?chapterPage=6">6</a>]]

local story = { source_id = "truyenmoe", url = "https://truyen.moe/manga/380-hxh", title = "HxH" }
local page = Source:getStoryPage(story, 1)
assertEqual(story, page.story, "Plugin cần page_data.story")
assertEqual(3, #page.chapters, "3 chương, bỏ nút Đọc từ đầu")
assertEqual(155, page.chapters[1].number, "Mới nhất đứng đầu")
assertEqual("[Khoá] Chương 155 — Thủ lĩnh & ác quỷ", page.chapters[1].title, "Chương khoá")
assertEqual("Chương 133 — Cách phòng thủ", page.chapters[2].title, "Không lặp số chương")
assertEqual("Chương 10.5", page.chapters[3].title, "Chương lẻ không tên")
assertEqual("https://truyen.moe/manga/380-hxh/chapters/10.5", page.chapters[3].url, "URL chương")
assertEqual(6, page.total_pages, "Số trang mục lục")
assertEqual("https://cdn.example/c.webp", story.cover_url, "Lấy bìa từ trang truyện")
Source:getStoryPage(story, 2)
assertEqual("https://truyen.moe/manga/380-hxh?chapterPage=2", requests[#requests].url, "Trang mục lục 2")

local empty, empty_err = Source:getStoryPage({ url = "https://truyen.moe/manga/khong-co" }, 1)
assertEqual(nil, empty, "Lỗi mạng trả nil")
assertNotNil(empty_err, "Có thông báo lỗi")

-- ─── Chi tiết Markdown ───────────────────────────────────────────────────────
responses["/api/markdown/manga/380-hxh"] = [[
# Hunter x Hunter

[Trang gốc](https://truyen.moe/manga/380-hxh)

Hunter là những người đi chu du thế giới.

## Thông tin

- Tác giả — Togashi Yoshihiro
- Thể loại — Action, Adventure
- Tình trạng — Hoàn thành

## Chương

- [Chương 155 — Thủ lĩnh](https://truyen.moe/manga/380-hxh/chapters/155) — Hunter x Hunter
- [Chương 154.5](https://truyen.moe/manga/380-hxh/chapters/154.5) — Hunter x Hunter
]]

local details = Source:getStoryDetails(story)
assertEqual("Togashi Yoshihiro", details.author, "Tác giả")
assertEqual(2, #details.genres, "Thể loại")
assertEqual("Hoàn thành", details.status, "Tình trạng")
assertEqual("Hunter là những người đi chu du thế giới.", details.description, "Mô tả không kèm link")

local meta = Source:fetchSearchMeta({ url = story.url })
assertEqual(155, meta.latest_chapter, "Chương mới nhất từ Markdown")
assertEqual(true, meta.completed, "Trạng thái từ Markdown")

-- ─── Đọc chương: trang khoá ảnh, chỉ báo lỗi kèm đường dẫn ───────────────────
local result, err = Source:getChapter({ url = story.url .. "/chapters/1" })
assertEqual(nil, result, "Không có nội dung")
assertContains(err, "khoá ảnh chương", "Nói rõ lý do")
assertContains(err, story.url .. "/chapters/1", "Kèm đường dẫn")
local _, locked_err = Source:getChapter({ url = story.url, is_locked = true })
assertContains(locked_err, "mật khẩu", "Chương khoá")

-- ─── Report ──────────────────────────────────────────────────────────────────
if tests_failed > 0 then
    io.stderr:write(string.format("\ntruyenmoe_test: %d/%d FAILED\n", tests_failed, tests_run))
    os.exit(1)
else
    io.write(string.format("truyenmoe_test: %d tests passed\n", tests_run))
end
