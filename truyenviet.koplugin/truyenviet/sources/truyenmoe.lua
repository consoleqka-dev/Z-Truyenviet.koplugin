local Http = require("truyenviet/http_client")
local Util = require("truyenviet/helpers")

-- Mòe Truyện (truyen.moe): duyệt, tìm kiếm và xem mục lục.
--
--   Tìm kiếm    GET /search?q=...            JSON (bắt buộc Accept: application/json)
--   Danh mục    GET /manga?sort=&status=&page=N            HTML
--   Mục lục     GET /manga/{slug}?chapterPage=N            HTML, mới nhất trước
--   Chi tiết    GET /api/markdown/manga/{slug}             Markdown
--
-- Bản Markdown chỉ có trang đầu (thêm page/chapterPage là 404) nên danh mục và
-- mục lục đọc HTML.
--
-- Ảnh chương được trang chủ động bảo vệ (trình đọc IMGX vẽ lên canvas bằng
-- token ký), HTML không có ảnh trang truyện. Plugin không tìm cách vượt lớp
-- này: getChapter() chỉ trả thông báo kèm đường dẫn để mở bằng trình duyệt.

local Source = {
    id                = "truyenmoe",
    name              = "Mòe Truyện",
    kind              = "comic",
    base_url          = "https://truyen.moe",
    reversed_chapters = true,
    -- Mục lục không có nút tải.
    browse_only       = true,
}

local function headers(base_url, accept)
    return {
        ["User-Agent"] = "Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/107.0.0.0 Mobile Safari/537.36",
        ["Referer"] = base_url .. "/",
        ["Accept"] = accept,
        ["Accept-Language"] = "vi-VN,vi;q=0.9,en;q=0.7",
    }
end

local function slugOf(url)
    return tostring(url or ""):match("/manga/([^/?#]+)")
end

local function text(value)
    return Util.trim(Util.decodeHtml(value or ""))
end

-- Bìa có kèm "#media-fallback=..." dành cho trình duyệt.
local function coverUrl(value)
    if type(value) ~= "string" or value == "" then return nil end
    return (Util.decodeHtml(value):gsub("#.*$", ""))
end

local function completedFrom(status)
    status = tostring(status or "")
    if status:find("Hoàn thành", 1, true) then return true end
    if status:find("Còn tiếp", 1, true) then return false end
    return nil
end

local function highest(html, pattern, floor)
    local result = floor
    for number in html:gmatch(pattern) do
        result = math.max(result, tonumber(number) or floor)
    end
    return result
end

local function parseListing(html, source)
    local stories, seen = {}, {}
    for card in html:gmatch('<article class="manga%-card.-</article>') do
        local path = card:match('<a href="(/manga/[^"/?#]+)"')
        local title = card:match('<h3 title="([^"]*)"') or card:match('alt="Bìa ([^"]*)"')
        if path and title and not seen[path] then
            seen[path] = true
            local completed
            for badge in card:gmatch('<span class="manga%-badge[^"]*">(.-)</span>') do
                if completed == nil then completed = completedFrom(badge) end
            end
            table.insert(stories, {
                source_id = source.id,
                title = text(title),
                url = source.base_url .. path,
                cover_url = coverUrl(card:match('<img src="([^"]+)"')),
                kind = "comic",
                completed = completed,
                latest_chapter = tonumber(
                    card:match('<span class="manga%-chapter%-label">%s*Ch%.%s*([%d%.]+)')),
            })
        end
    end
    return stories
end

local function chapterTitle(number, name)
    local label = "Chương " .. number
    name = text(name)
    -- Nhiều chương đặt tên lại cả số chương ("Chương 133: ...").
    local escaped = number:gsub("%.", "%%.")
    for _, prefix in ipairs({ "Chương", "Chapter", "Chap" }) do
        local rest = name:match("^" .. prefix .. "%s*" .. escaped .. "(.*)$")
        if rest and not rest:match("^[%.%d]") then
            name = Util.trim((rest:gsub("^%s*[:%-]", "")))
            break
        end
    end
    if name == "" then return label end
    return label .. " — " .. name
end

local function parseChapterList(html, source, story)
    local chapters, seen = {}, {}
    for item in html:gmatch('<li class="chapter[" ].-</li>') do
        local path = item:match('href="(/manga/[^"]+/chapters/[^"?#]+)"')
        local number = item:match('data%-chapter%-number="([%d%.]+)"')
        if path and number and not seen[path] then
            seen[path] = true
            local locked = item:find("chapter-lock-icon", 1, true) ~= nil
            local title = chapterTitle(number,
                item:match('<span class="chapter%-title" title="([^"]*)"'))
            table.insert(chapters, {
                source_id = source.id,
                title = locked and "[Khoá] " .. title or title,
                url = source.base_url .. path,
                number = tonumber(number) or 0,
                is_locked = locked,
                story_url = story.url,
            })
        end
    end
    table.sort(chapters, function(a, b) return a.number > b.number end)
    return chapters
end

function Source:getHtml(path)
    return Http:get(self.base_url .. path, headers(self.base_url, "text/html"))
end

function Source:getMarkdown(path)
    local body, err = Http:get(self.base_url .. path,
        headers(self.base_url, "text/markdown"))
    if not body then return nil, err end
    if body:find("<!DOCTYPE", 1, true) or body:find("<html", 1, true) then
        return nil, "truyen.moe trả trang web thay vì dữ liệu (có thể bị Cloudflare chặn)"
    end
    return body
end

function Source:search(query)
    if not query or Util.trim(query) == "" then return {} end
    local url = self.base_url .. "/search?q=" .. Util.urlEncode(query) .. "&limit=20"
    local body, err = Http:get(url, headers(self.base_url, "application/json"))
    if not body then return nil, err end

    local data = Util.parseJson(body)
    if type(data) ~= "table" or type(data.items) ~= "table" then
        return nil, "truyen.moe: phản hồi tìm kiếm không hợp lệ"
    end

    local stories, seen = {}, {}
    for _, item in ipairs(data.items) do
        if type(item) == "table" and type(item.slug) == "string"
                and (item.contentType or "manga") == "manga"
                and not seen[item.slug] then
            seen[item.slug] = true
            table.insert(stories, {
                source_id = self.id,
                title = text(type(item.title) == "string" and item.title or item.slug),
                url = self.base_url .. "/manga/" .. item.slug,
                cover_url = coverUrl(item.cover),
                kind = "comic",
                completed = completedFrom(item.status),
            })
        end
    end
    return stories
end

function Source:fetchListing(query, page, title)
    page = page or 1
    local parts = {}
    if query then table.insert(parts, query) end
    if page > 1 then table.insert(parts, "page=" .. page) end
    local path = "/manga"
    if #parts > 0 then path = path .. "?" .. table.concat(parts, "&") end

    local html, err = self:getHtml(path)
    if not html then return nil, err end
    local stories = parseListing(html, self)
    if #stories == 0 and not html:find("manga-card", 1, true) then
        return nil, "truyen.moe: không đọc được danh mục truyện"
    end
    return {
        stories = stories,
        page = page,
        total_pages = highest(html, 'data%-manga%-catalog%-page="(%d+)"', page),
        title = title,
    }
end

function Source:getHot(page)
    return self:fetchListing("sort=views_desc", page, "Truyện Hot")
end

function Source:getUpdating(page)
    return self:fetchListing(nil, page, "Truyện mới cập nhật")
end

function Source:getCompleted(page)
    return self:fetchListing("status=" .. Util.urlEncode("Hoàn thành"), page,
        "Truyện đã hoàn thành")
end

function Source:getStoryDetails(story)
    local slug = slugOf(story.url)
    if not slug then return nil, "Đường dẫn truyện không hợp lệ: " .. tostring(story.url) end
    local md, err = self:getMarkdown("/api/markdown/manga/" .. slug)
    if not md then return nil, err end

    local info = md:match("\n## Thông tin(.-)\n## ") or md:match("\n## Thông tin(.*)$") or ""
    local function field(label)
        local value = info:match("\n%- " .. label .. " — ([^\n]+)")
        return value and Util.trim(value) or nil
    end

    local genres = {}
    for genre in (field("Thể loại") or ""):gmatch("[^,]+") do
        table.insert(genres, Util.trim(genre))
    end

    -- Mô tả nằm giữa tiêu đề và "## Thông tin", sau dòng "[Trang gốc](...)".
    local lines = {}
    for line in (md:match("^# [^\n]*\n(.-)\n## ") or ""):gmatch("[^\n]+") do
        if not line:match("^%[.-%]%(https?://[^%)]*%)%s*$") then
            table.insert(lines, Util.trim(line))
        end
    end

    local status = field("Tình trạng")
    return {
        author = field("Tác giả"),
        genres = genres,
        status = status,
        completed = completedFrom(status),
        description = table.concat(lines, "\n"),
    }
end

function Source:getStoryPage(story, page)
    page = page or 1
    local slug = slugOf(story.url)
    if not slug then return nil, "Đường dẫn truyện không hợp lệ: " .. tostring(story.url) end
    local path = "/manga/" .. slug
    if page > 1 then path = path .. "?chapterPage=" .. page end

    local html, err = self:getHtml(path)
    if not html then return nil, err end
    local chapters = parseChapterList(html, self, story)
    if #chapters == 0 then
        return nil, "truyen.moe: không đọc được mục lục chương"
    end
    if not story.cover_url then
        story.cover_url = coverUrl(html:match('property="og:image" content="([^"]+)"'))
    end
    return {
        story = story,
        chapters = chapters,
        page = page,
        total_pages = highest(html, "chapterPage=(%d+)", page),
    }
end

-- Chương mới nhất và trạng thái, cho kết quả tìm kiếm và Tủ truyện.
function Source:fetchSearchMeta(story)
    local slug = slugOf(story.url)
    if not slug then return story end
    local md = self:getMarkdown("/api/markdown/manga/" .. slug)
    if not md then return story end

    local completed = completedFrom(md:match("\n%- Tình trạng — ([^\n]+)"))
    if completed ~= nil then story.completed = completed end

    local latest = 0
    for number in md:gmatch("\n%- %[Ch%S*%s+([%d%.]+)") do
        latest = math.max(latest, tonumber(number) or 0)
    end
    if latest > 0 then story.latest_chapter = latest end
    return story
end

function Source:getChapter(chapter)
    local reason = chapter.is_locked
        and "Chương này có mật khẩu trên truyen.moe."
        or "truyen.moe khoá ảnh chương nên plugin không tải và đọc được."
    return nil, reason .. "\nHãy mở bằng trình duyệt:\n" .. tostring(chapter.url or "")
end

function Source:getCoverHeaders()
    return headers(self.base_url, "image/webp,image/*,*/*;q=0.8")
end

return Source
