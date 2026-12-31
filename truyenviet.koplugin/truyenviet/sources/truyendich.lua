local Http = require("truyenviet/http_client")
local Util = require("truyenviet/helpers")
local ko_util = require("util")

local Source = {
    id = "truyendich",
    name = "Truyendich",
    kind = "text",
    -- .ai/.fit/.space/.us bị nhà mạng VN chặn theo SNI; .me là tên miền chính
    -- (canonical) của cùng ứng dụng, .store là bản sao dự phòng.
    base_url = "https://truyendich.me",
    max_concurrent = 2,
}

-- URL đã lưu (yêu thích, lịch sử) từ tên miền cũ -> tên miền hiện tại.
local function currentUrl(url)
    if type(url) ~= "string" then
        return url
    end
    return (url:gsub("^https?://truyendich%.ai", Source.base_url)
        :gsub("^https?://truyendich%.fit", Source.base_url)
        :gsub("^https?://truyendich%.space", Source.base_url)
        :gsub("^https?://truyendich%.us", Source.base_url))
end

local function requestHeaders(referer)
    return {
        ["Referer"] = currentUrl(referer) or (Source.base_url .. "/"),
    }
end

function Source:getCoverHeaders()
    return requestHeaders()
end

function Source:parseSearch(html)
    local stories = {}
    for anchor_attrs, href, content in html:gmatch("<a([^>]*)href=\"(/doc%-truyen/[^\"]+)\"[^>]*>([%s%S]-)</a>") do
        local image_tag = content:match("(<img[^>]*>)")
        
        local title = Util.getAttribute(anchor_attrs, "title")
        if not title and image_tag then
            title = Util.getAttribute(image_tag, "alt")
            if title and title:find("Ảnh bìa truyện ") then
                title = title:gsub("Ảnh bìa truyện ", "")
            end
        end
        if not title then
            local h3 = content:match("<h3[^>]*>([%s%S]-)</h3>")
            if h3 then title = Util.stripTags(h3) end
        end

        if href and title and image_tag then
            table.insert(stories, {
                source_id = self.id,
                title = Util.decodeHtml(title),
                url = Util.absoluteUrl(self.base_url, href),
                cover_url = Util.absoluteUrl(
                    self.base_url,
                    Util.getAttribute(image_tag, "src") or Util.getAttribute(image_tag, "data-src")
                ),
                kind = self.kind,
            })
        end
    end
    return Util.uniqueBy(stories, "url")
end

-- Trang tìm kiếm HTML do client render nên không có link truyện; dùng API JSON:
-- {items=[{slug,title,image_url,author,status,latest_chapter_number}]}.
-- status: completed -> true, ongoing/pending -> false, khác -> nil.
function Source:parseSearchJson(data)
    local stories = {}
    local items = type(data) == "table" and data.items
    if type(items) ~= "table" then
        return stories
    end
    for _, item in ipairs(items) do
        if type(item) == "table" and type(item.slug) == "string" and item.slug ~= ""
                and type(item.title) == "string" and item.title ~= "" then
            local cover = type(item.image_url) == "string" and item.image_url or nil
            if cover and cover:sub(1, 1) == "/" and cover:sub(2, 2) ~= "/" then
                cover = self.base_url .. cover
            end
            local latest = tonumber(item.latest_chapter_number)
            local completed
            if item.status == "completed" then
                completed = true
            elseif item.status == "ongoing" or item.status == "pending" then
                completed = false
            end
            table.insert(stories, {
                source_id = self.id,
                title = Util.decodeHtml(item.title),
                url = self.base_url .. "/doc-truyen/" .. item.slug,
                cover_url = Util.absoluteUrl(self.base_url, cover),
                latest_chapter = latest and latest > 0 and latest or nil,
                completed = completed,
                kind = self.kind,
            })
        end
    end
    return Util.uniqueBy(stories, "url")
end

function Source:search(query)
    local url = self.base_url .. "/api/novels/search?q=" .. ko_util.urlEncode(query)
    local body, err = Http:getJson(url, requestHeaders(self.base_url .. "/"))
    if not body then
        return nil, err
    end
    local data = Util.parseJson(body)
    if type(data) ~= "table" then
        return nil, "Phản hồi tìm kiếm không hợp lệ"
    end
    return self:parseSearchJson(data)
end

function Source:parseListing(html, page)
    return {
        stories = self:parseSearch(html),
        genres = Util.parseGenres(html, self.base_url),
        page = page or 1,
        total_pages = Util.maxPage(html, page or 1),
    }
end

function Source:getCompleted(page)
    page = page or 1
    local url = self.base_url .. "/danh-sach/truyen-full"
    if page > 1 then
        url = url .. "?page=" .. page
    end
    local html, err = Http:get(url, requestHeaders())
    if not html then
        return nil, err
    end
    local result = self:parseListing(html, page)
    result.title = "Truyện đã hoàn thành"
    return result
end

function Source:getGenre(genre, page)
    page = page or 1
    local url = genre.url:gsub("%?.*$", "")
    if page > 1 then
        url = url .. "?page=" .. page
    end
    local html, err = Http:get(url, requestHeaders())
    if not html then
        return nil, err
    end
    local result = self:parseListing(html, page)
    result.title = genre.name
    result.genre = genre
    return result
end

function Source:parseStoryDetails(html)
    local description_html = html:match('<div[^>]-class="[^"]*desc%-text[^"]*"[^>]*>([%s%S]-)</div>')
    local author = html:match('<a[^>]-itemprop="author"[^>]*>([%s%S]-)</a>')
    
    return {
        description = Util.stripTags(description_html) ~= "" and Util.stripTags(description_html) or Util.getMetaContent(html, "name", "description"),
        author = Util.stripTags(author),
        status = Util.stripTags(
            html:match('Trạng thái</span></div><p[^>]*>([^<]+)')
                or html:match('Trạng thái:.-<span[^>]*>([%s%S]-)</span>')
        ),
        genres = Util.parseGenreNames(html),
    }
end

function Source:getStoryDetails(story)
    local html, err = Http:get(currentUrl(story.url), requestHeaders())
    if not html then
        return nil, err
    end
    return self:parseStoryDetails(html)
end

function Source:parseStoryPage(html, story, page)
    local chapters = {}
    local slug = story.url:match("([^/]+)$") or ""
    local start_at = html:find('Danh sách chương') or 1
    local chapter_html = html:sub(start_at)

    for anchor_attrs, anchor_html in chapter_html:gmatch("<a([^>]*)>([%s%S]-)</a>") do
        local href = Util.getAttribute(anchor_attrs, "href")
        if href and href:find("/chuong-", 1, true) and href:find(slug, 1, true) then
            -- Số và tên chương nằm ở hai thẻ khối nên còn xuống dòng ở giữa.
            local title = Util.trim((Util.stripTags(anchor_html):gsub("%s+", " ")))
            table.insert(chapters, {
                title = title ~= "" and title or Util.getAttribute(anchor_attrs, "title"),
                url = Util.absoluteUrl(self.base_url, href),
                source_id = self.id,
                story_url = story.url,
                kind = self.kind,
            })
        end
    end

    local total_pages = 1
    -- Slug có dấu "-" là ký tự đặc biệt của Lua pattern nên phải thoát trước.
    for p_num in html:gmatch(slug:gsub("%p", "%%%0") .. "/trang%-(%d+)") do
        total_pages = math.max(total_pages, tonumber(p_num) or 1)
    end
    local next_pages = html:match(">%s*%d+%s*<!%-%-.-%-%->%s*/%s*<!%-%-.-%-%->%s*(%d+)%s*<")
    if next_pages then
        total_pages = math.max(total_pages, tonumber(next_pages) or 1)
    end

    story.details = self:parseStoryDetails(html)
    return {
        story = story,
        chapters = Util.uniqueBy(chapters, "url"),
        page = page or 1,
        total_pages = total_pages,
    }
end

function Source:getStoryPage(story, page)
    page = page or 1
    local page_url = currentUrl(story.url):gsub("/trang%-%d+", ""):gsub("%?.*$", "")
    if page > 1 then
        page_url = page_url .. "/trang-" .. page
    end
    local html, err = Http:get(page_url, requestHeaders(story.url))
    if not html then
        return nil, err
    end
    return self:parseStoryPage(html, story, page)
end

function Source:parseChapter(html, chapter)
    local chapter_title = Util.stripTags(html:match('<h1[^>]*itemProp="name"[^>]*>([%s%S]-)</h1>')) or Util.stripTags(html:match('<h2[^>]*chapter%-title[^>]*>([%s%S]-)</h2>'))

    local start_at = html:find('id="original-content-tab"', 1, true)
    local end_at
    if start_at then
        start_at = html:find(">", start_at, true)
        end_at = html:find('</section>', start_at, true) or html:find('</div>%s*<nav', start_at) or html:find('</div>%s*<div', start_at)
    else
        start_at = html:find('id="chapter-c"', 1, true)
        if not start_at then
            return nil, "Không tìm thấy nội dung chương"
        end
        start_at = html:find(">", start_at, true)
    end

    if not end_at then
        end_at = html:find('</div>', start_at, true) or #html
    end
    
    local temp = html:sub(start_at + 1, end_at - 1)
    temp = temp:gsub("</div>%s*$", "")
    local content = Util.sanitizeContentHtml(temp)
    if not Util.hasReadableContent(content) then
        if html:find("mystic%-cipher") then
            return nil, "Truyendich mã hoá nội dung chương này nên plugin không đọc được"
        end
        return nil, "Không lấy được chữ của chương (cấu trúc trang có thể đã đổi)"
    end

    return {
        title = chapter_title or chapter.title,
        content = content,
        url = chapter.url,
        kind = self.kind,
    }
end

function Source:getChapter(chapter)
    local html, err = Http:get(currentUrl(chapter.url), requestHeaders(chapter.story_url or chapter.url))
    if not html then
        return nil, err
    end
    return self:parseChapter(html, chapter)
end

function Source:getChapterAsync(chapter)
    local html, err = Http:requestAsync("GET", currentUrl(chapter.url), nil, requestHeaders(chapter.story_url or chapter.url))
    if not html then
        return nil, err
    end
    return self:parseChapter(html, chapter)
end

return Source
