local Http = require("truyenviet/http_client")
local Util = require("truyenviet/helpers")

-- MòeTruyện — truyen.moe
-- Nền tảng manga/manhwa Việt Nam với Cloudflare CDN.
--
-- Những gì hoạt động:
--   • Tìm kiếm JSON  GET /search?q=...&limit=20
--   • Danh sách hot  GET /api/markdown/manga?page=N  (Markdown)
--   • Chi tiết + mục lục chương  GET /api/markdown/manga/{slug}?chapterPage=N  (Markdown)
--
-- Giới hạn kỹ thuật:
--   Ảnh chương bảo vệ bởi IMGX DRM (canvas + web-worker + signed token).
--   Không có <img src> thật trong HTML. Không thể tải ảnh từ KOReader.
--   getChapter() trả nil + thông báo lỗi có URL để mở trình duyệt ngoài.
--   Chương VIP (nếu có trên truyện khác Naruto) được đánh dấu is_locked=true
--   trong danh sách chương; getChapter() cũng trả thông báo riêng cho trường hợp đó.

local Source = {
    id             = "truyenmoe",
    name           = "Mòe Truyện",
    kind           = "comic",
    base_url       = "https://truyen.moe",
    reversed_chapters = false,  -- danh sách trả về mới nhất trước; ta sắp lại tăng dần
}

-- ─── Headers ────────────────────────────────────────────────────────────────

local function stdHeaders(base_url)
    return {
        ["User-Agent"] = "Mozilla/5.0 (Linux; Android 10; Boox Poke3 Build/QP1A.190711.020) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/107.0.0.0 Mobile Safari/537.36",
        ["Referer"]    = (base_url or "https://truyen.moe") .. "/",
        ["Accept-Language"] = "vi-VN,vi;q=0.9,en;q=0.7",
    }
end

local function jsonHeaders(base_url)
    local h = stdHeaders(base_url)
    h["Accept"] = "application/json"
    return h
end

-- ─── Helpers ─────────────────────────────────────────────────────────────────

-- Trích slug từ URL: https://truyen.moe/manga/2758-naruto → "2758-naruto"
local function slugOf(url)
    return tostring(url or ""):match("/manga/([^/?#]+)") or
           tostring(url or ""):match("/novel/([^/?#]+)")
end

-- Phát hiện loại truyện từ URL
local function typeOf(url)
    return tostring(url or ""):find("/novel/") and "novel" or "manga"
end

-- Parse dòng chương Markdown:
--   - [Chương 1](https://truyen.moe/manga/2758-naruto/chapters/1) — Uzumaki Naruto
--   - [Chương 1 🔒](https://truyen.moe/manga/abc/chapters/1) — VIP Chapter
-- Trả về { title, url, number, is_locked }
local function parseChapterLine(line)
    local raw_title, url = line:match("^%- %[(.-)%]%(https?://truyen%.moe/[^/]+/[^/]+/chapters/([^%)]+)%)")
    if not raw_title or not url then return nil end

    -- URL đầy đủ
    local full_url = "https://truyen.moe/" ..
        (line:match("%(https?://truyen%.moe/([^%)]+)%)") or ("manga/unknown/chapters/" .. url))

    -- Phát hiện khoá (🔒 hoặc "VIP" trong tên chương)
    local is_locked = raw_title:find("🔒") ~= nil or
                      raw_title:find("[Vv][Ii][Pp]") ~= nil or
                      raw_title:find("khoá") ~= nil or
                      raw_title:find("khoa") ~= nil

    -- Tên chương sạch
    local clean_title = raw_title:gsub("🔒", ""):gsub("%s+", " ")
    clean_title = Util.trim(clean_title)

    -- Số chương: "Chương 10", "Chương 10.5", "Chương 700"
    local num_str = clean_title:match("[Cc]h%u*%l+%s+([%d%.]+)") or
                    clean_title:match("[Cc]hapter%s+([%d%.]+)")
    local number = tonumber(num_str) or 0

    -- Tên phụ sau " — "
    local subtitle = line:match("%)%s+%-%-%s+(.+)$")
    local display = clean_title
    if subtitle and subtitle ~= "" then
        display = clean_title .. " — " .. Util.trim(subtitle)
    end
    if is_locked then
        display = "[VIP] " .. display
    end

    return {
        title     = display,
        url       = full_url,
        number    = number,
        is_locked = is_locked,
    }
end

-- Parse Markdown listing truyện:
--   - [Tiêu đề](https://truyen.moe/manga/slug) — mô tả ngắn
-- Trả về mảng story
local function parseStoryList(md, source_id)
    local stories = {}
    local seen    = {}
    for line in md:gmatch("[^\n]+") do
        local title, path = line:match("^%- %[(.-)%]%(https?://truyen%.moe/([^%)]+)%)")
        if title and path then
            local kind_seg = path:match("^(manga)") or path:match("^(novel)")
            if kind_seg then
                local full_url = "https://truyen.moe/" .. path:gsub("%?.*$", "")
                if not seen[full_url] then
                    seen[full_url] = true
                    local subtitle = line:match("%)%s+%-%-%s+(.+)$")
                    table.insert(stories, {
                        source_id = source_id,
                        title     = Util.decodeHtml(title),
                        url       = full_url,
                        kind      = "comic",
                        summary   = subtitle and Util.trim(subtitle) or nil,
                    })
                end
            end
        end
    end
    return stories
end

-- Trích số trang tiếp theo từ Markdown phân trang:
--   [Trang sau](?page=3)  →  3
local function parseNextPage(md, current_page)
    local n = md:match("%[Trang sau%]%(%?page=(%d+)%)")
    if n then return tonumber(n) end
    -- Nếu Markdown có nội dung và không có "Trang sau" → đây là trang cuối
    return nil
end

-- ─── Phân tích chi tiết truyện từ Markdown ──────────────────────────────────

-- Mẫu Markdown /api/markdown/manga/{slug}:
--
-- # Naruto
--
-- Naruto Uzumaki là cậu bé ước mơ trở thành Hokage...
--
-- ## Thông tin
-- - Tên khác — Naruto Shippuden
-- - Tác giả — Masashi Kishimoto
-- - Thể loại — Action, Adventure, Fantasy
-- - Tình trạng — Hoàn thành
--
-- ## Chương
-- - [Chương 700](https://truyen.moe/manga/2758-naruto/chapters/700) — Chương cuối
-- ...

local function parseStoryMarkdown(md, story)
    if not md or md == "" then return {} end

    -- Tiêu đề
    local title = md:match("^# ([^\n]+)") or (story and story.title) or ""
    title = Util.trim(title)

    -- Mô tả: đoạn văn trước "## Thông tin" (bỏ dòng tiêu đề đầu)
    local body_before_info = md:match("^# [^\n]+\n+(.-)## Thông tin")
    local summary = ""
    if body_before_info then
        summary = Util.trim(body_before_info:gsub("\n+", " "))
    end

    -- Thông tin
    local info_block = md:match("## Thông tin(.-)##") or md:match("## Thông tin(.-)$")
    local author, genres_str, status_str, alt_title
    if info_block then
        alt_title   = info_block:match("[Tt]ên khác%s*%—%s*([^\n]+)")
        author      = info_block:match("[Tt]ác giả%s*%—%s*([^\n]+)")
        genres_str  = info_block:match("[Tt]hể loại%s*%—%s*([^\n]+)")
        status_str  = info_block:match("[Tt]ình trạng%s*%—%s*([^\n]+)")
    end

    -- Thể loại → mảng
    local genres = {}
    if genres_str then
        for g in (genres_str .. ","):gmatch("([^,]+),") do
            local trimmed = Util.trim(g)
            if trimmed ~= "" then table.insert(genres, trimmed) end
        end
    end

    -- Trạng thái
    local is_completed = nil
    if status_str then
        local s = Util.trim(status_str):lower()
        if s:find("ho[àa]n") then
            is_completed = true
        elseif s:find("ti[ếe]p") or s:find("ongoing") or s:find("đang") then
            is_completed = false
        end
    end

    return {
        title     = title ~= "" and title or (story and story.title),
        alt_title = alt_title and Util.trim(alt_title) or nil,
        author    = author and Util.trim(author) or nil,
        genres    = genres,
        completed = is_completed,
        summary   = summary ~= "" and summary or nil,
    }
end

-- Parse danh sách chương từ Markdown (block "## Chương" hoặc "## Danh sách chương")
local function parseChapters(md, source_id, story)
    local chapters = {}
    local chapter_block = md:match("## Chương(.-)##") or md:match("## Chương(.-)$") or
                          md:match("## Danh sách chương(.-)##") or md:match("## Danh sách chương(.-)$")
    if not chapter_block then return chapters end

    for line in chapter_block:gmatch("[^\n]+") do
        if line:match("^%- %[") then
            local ch = parseChapterLine(line)
            if ch then
                ch.source_id = source_id
                ch.story_url = story and story.url or nil
                table.insert(chapters, ch)
            end
        end
    end

    -- Sắp xếp tăng dần theo số chương (mới nhất cuối danh sách = chuẩn KOReader)
    table.sort(chapters, function(a, b)
        if a.number ~= b.number then return a.number < b.number end
        return (a.title or "") < (b.title or "")
    end)

    return chapters
end

-- ─── API calls ───────────────────────────────────────────────────────────────

function Source:getMarkdown(path)
    local url = self.base_url .. path
    local body, err = Http:get(url, stdHeaders(self.base_url))
    if not body then return nil, err end
    -- Cloudflare challenge hoặc HTML lỗi
    if body:find("<!DOCTYPE", 1, true) or body:find("<html", 1, true) then
        return nil, "truyen.moe trả HTML thay vì Markdown — có thể bị Cloudflare chặn"
    end
    return body
end

-- ─── Public API ──────────────────────────────────────────────────────────────

-- Tìm kiếm JSON: GET /search?q={query}&limit=20
function Source:search(query)
    if not query or Util.trim(query) == "" then return {} end
    local encoded = Util.urlEncode(query)
    local url = self.base_url .. "/search?q=" .. encoded .. "&limit=20"
    local body, err = Http:get(url, jsonHeaders(self.base_url))
    if not body then return nil, err end

    local data = Util.parseJson(body)
    if type(data) ~= "table" then
        return nil, "truyen.moe: phản hồi tìm kiếm không hợp lệ"
    end

    -- items có thể nằm ở data.items hoặc data trực tiếp
    local items = type(data.items) == "table" and data.items or
                  (type(data) == "table" and #data > 0 and data or {})

    local stories = {}
    local seen = {}
    for _, item in ipairs(items) do
        if type(item) == "table" and type(item.slug) == "string" then
            local content_type = item.contentType or "manga"
            -- Chỉ lấy manga (truyện tranh)
            if content_type == "manga" then
                local slug = item.slug
                local full_url = self.base_url .. "/manga/" .. slug
                if not seen[full_url] then
                    seen[full_url] = true
                    local completed = nil
                    if type(item.status) == "string" then
                        local s = item.status:lower()
                        if s:find("ho[àa]n") then completed = true
                        elseif s:find("ti[ếe]p") or s:find("đang") then completed = false
                        end
                    end
                    local cover = type(item.cover) == "string" and item.cover or nil
                    table.insert(stories, {
                        source_id = self.id,
                        title     = Util.decodeHtml(item.title or slug),
                        url       = full_url,
                        cover_url = cover,
                        kind      = "comic",
                        completed = completed,
                    })
                end
            end
        end
    end
    return stories
end

-- Danh sách Hot: GET /api/markdown/manga?page=N
function Source:getHot(page)
    page = page or 1
    local path = "/api/markdown/manga"
    if page > 1 then path = path .. "?page=" .. page end
    local md, err = self:getMarkdown(path)
    if not md then return nil, err end

    local stories = parseStoryList(md, self.id)
    local next_p = parseNextPage(md, page)
    local total_pages = next_p and (next_p - 1 + 1) or page  -- bảo thủ: không biết tổng
    if next_p then total_pages = page + 1 end                 -- có trang sau → tối thiểu page+1

    return {
        stories     = stories,
        page        = page,
        total_pages = total_pages,
        title       = "Truyện Tranh Hot",
    }
end

-- Danh sách mới: giống Hot (cùng endpoint, truyen.moe không có endpoint riêng)
function Source:getLatest(page)
    local res = self:getHot(page)
    if res then res.title = "Truyện Tranh Mới Nhất" end
    return res
end

-- Chi tiết truyện: GET /api/markdown/manga/{slug}
function Source:getStoryDetails(story)
    local slug = slugOf(story.url)
    if not slug then return nil, "Không lấy được slug từ URL: " .. tostring(story.url) end
    local kind = typeOf(story.url)
    local path = "/api/markdown/" .. kind .. "/" .. slug
    local md, err = self:getMarkdown(path)
    if not md then return nil, err end

    local info = parseStoryMarkdown(md, story)

    -- Cover: lấy từ og:image trong amp page nếu chưa có
    local cover = story.cover_url
    if not cover then
        -- Thử fetch AMP page để lấy og:image
        local amp_url = self.base_url .. "/amp/" .. kind .. "/" .. slug
        local amp_body = Http:get(amp_url, stdHeaders(self.base_url))
        if amp_body then
            cover = amp_body:match('<meta[^>]+property="og:image"[^>]+content="([^"]+)"') or
                    amp_body:match('<meta[^>]+content="([^"]+)"[^>]+property="og:image"')
        end
    end

    return {
        title     = info.title or story.title,
        author    = info.author,
        genres    = info.genres,
        completed = info.completed,
        summary   = info.summary,
        cover_url = cover or story.cover_url,
        url       = story.url,
        source_id = self.id,
        kind      = "comic",
    }
end

-- Lấy một trang mục lục chương: GET /api/markdown/manga/{slug}?chapterPage=N
function Source:getStoryPage(story, page)
    page = page or 1
    local slug = slugOf(story.url)
    if not slug then return nil, "Không lấy được slug từ URL: " .. tostring(story.url) end
    local kind = typeOf(story.url)
    local path = "/api/markdown/" .. kind .. "/" .. slug
    if page > 1 then path = path .. "?chapterPage=" .. page end

    local md, err = self:getMarkdown(path)
    if not md then return nil, err end

    local chapters = parseChapters(md, self.id, story)

    -- Phát hiện có trang chương tiếp không
    local next_p = md:match("%[Đọc tiếp danh sách chương%]%(%?chapterPage=(%d+)%)")
    local total_pages = page
    if next_p then total_pages = page + 1 end

    return {
        chapters    = chapters,
        page        = page,
        total_pages = total_pages,
    }
end

-- Alias
function Source:getChapters(story)
    return self:getStoryPage(story, 1)
end

-- fetchSearchMeta: lấy số chương mới nhất và trạng thái hoàn thành
function Source:fetchSearchMeta(story)
    local slug = slugOf(story.url)
    if not slug then return story end
    local kind = typeOf(story.url)
    local path = "/api/markdown/" .. kind .. "/" .. slug
    local md, _ = self:getMarkdown(path)
    if not md then return story end

    local info = parseStoryMarkdown(md, story)
    if info.completed ~= nil then story.completed = info.completed end

    -- Đếm chương cao nhất
    local max_num = 0
    for line in md:gmatch("[^\n]+") do
        if line:match("^%- %[") then
            local ch = parseChapterLine(line)
            if ch and ch.number > max_num then max_num = ch.number end
        end
    end
    if max_num > 0 then story.latest_chapter = max_num end

    return story
end

-- ─── Đọc chương ──────────────────────────────────────────────────────────────
-- truyen.moe dùng IMGX DRM: ảnh render qua canvas + web-worker + signed token.
-- Không có <img src> thật trong HTML; không thể tải ảnh từ KOReader.

local LOCKED_MSG = "Chương VIP — cần đăng nhập và mua trên truyen.moe."
local DRM_MSG = "truyen.moe bảo vệ ảnh bằng IMGX DRM (canvas + web-worker).\n" ..
    "KOReader không thể tải ảnh vì server không trả URL trực tiếp.\n\n" ..
    "👉 Mở chương trong trình duyệt: "

function Source:getChapter(chapter)
    -- Thông báo khác nhau tuỳ chương VIP hay chương thường
    if chapter.is_locked then
        return nil, LOCKED_MSG .. "\n\n👉 URL: " .. (chapter.url or "")
    end
    return nil, DRM_MSG .. (chapter.url or "")
end

function Source:getChapterAsync(chapter, callback)
    local result, err = self:getChapter(chapter)
    if callback then callback(result, err) end
    return result, err
end

-- ─── Ảnh bìa ─────────────────────────────────────────────────────────────────

function Source:getCoverHeaders()
    return stdHeaders(self.base_url)
end

function Source:getImageHeaders()
    return stdHeaders(self.base_url)
end

return Source
