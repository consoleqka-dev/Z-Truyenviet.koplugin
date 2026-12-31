local Http = require("truyenviet/http_client")
local Util = require("truyenviet/helpers")
local ko_util = require("util")

local b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local b64dec = {}
for i = 1, 64 do b64dec[b64chars:sub(i,i)] = i - 1 end
local function base64_decode(str)
    str = str:gsub('[^A-Za-z0-9+/=]', '')
    local len = #str
    local out = {}
    for i = 1, len, 4 do
        local c1, c2, c3, c4 = str:sub(i,i), str:sub(i+1,i+1), str:sub(i+2,i+2), str:sub(i+3,i+3)
        local n1, n2, n3, n4 = b64dec[c1], b64dec[c2], b64dec[c3] or 0, b64dec[c4] or 0
        local v = n1 * 262144 + n2 * 4096 + n3 * 64 + n4
        table.insert(out, string.char(math.floor(v / 65536) % 256))
        if c3 ~= '=' then table.insert(out, string.char(math.floor(v / 256) % 256)) end
        if c4 ~= '=' then table.insert(out, string.char(v % 256)) end
    end
    return table.concat(out)
end

local function decrypt_dualeo_url(url)
    local path, filename, ext = url:match("^(.-)/([^/%.]+)%.([^/%.]+)$")
    if not filename then return url end

    local base64 = filename:gsub("-", "+"):gsub("_", "/")
    local pad = (4 - (#base64 % 4)) % 4
    base64 = base64 .. string.rep("=", pad)
    
    local ok, decoded = pcall(base64_decode, base64)
    if not ok or not decoded then return url end

    local salt = "dualeo_salt_2025"
    local ok_bit, bit = pcall(require, "bit")
    if not ok_bit then return url end
    
    local decrypted = ""
    for i = 1, #decoded do
        local charCode = decoded:byte(i)
        local saltCode = salt:byte((i - 1) % #salt + 1)
        decrypted = decrypted .. string.char(bit.bxor(charCode, saltCode))
    end
    
    if decrypted:match("^[A-Za-z0-9%-]+$") then
        return path .. "/" .. decrypted .. "." .. ext
    end
    return url
end

local Source = {
    id = "dualeo",
    name = "Dưa Leo Truyện",
    kind = "comic",
    -- Site đổi tên miền liên tục; dữ liệu lấy qua JSON API của tên miền hiện
    -- tại, HTML chỉ là đường dự phòng cho tên miền tự nhập không có API.
    base_url = "https://dualeotruyen.co.uk",
    legacy_base_urls = {
        "https://dualeotruyenhn.com",
        "https://dualeotruyenbg.com",
        "https://dualeotruyenpt.com",
        "https://dualeotruyenbs.com",
        "https://dualeotruyenpet.com",
        "https://dualeotruyenvt.com",
        "https://dualeotruyen.net",
    },
    reversed_chapters = true,
}

-- Truyện lưu từ tên miền cũ được chuyển sang tên miền hiện tại khi phải đọc HTML.
local function normalizeUrl(url)
    if type(url) ~= "string" then
        return url
    end
    for _, legacy in ipairs(Source.legacy_base_urls) do
        if url:sub(1, #legacy):lower() == legacy then
            return (Source.base_url:gsub("/+$", "")) .. url:sub(#legacy + 1)
        end
    end
    return url
end

local function cleanPath(url)
    return (tostring(url or ""):gsub("[#?].*$", ""):gsub("/+$", ""))
end

local function storySlug(url)
    return cleanPath(url):match("/truyen%-tranh/([^/]+)")
end

local function chapterSlug(url)
    return cleanPath(url):match("/chapter%-([^/]+)$")
end

local function isCloudflareError(err)
    return type(err) == "string" and err:find("Cloudflare", 1, true) ~= nil
end

-- "8-3" trong API là chương 8.3.
local function chapterNumber(value)
    local number = tonumber((tostring(value or ""):gsub("%-", ".")))
    return number and number > 0 and number or nil
end

local function requestHeaders(referer)
    return {
        ["Referer"] = referer or (Source.base_url .. "/"),
        ["Accept-Language"] = "vi-VN,vi;q=0.9,en;q=0.7",
    }
end

function Source:getCoverHeaders()
    return requestHeaders()
end

-- ============ JSON API ============

function Source:parseApiStories(list)
    local stories = {}
    for _, item in ipairs(type(list) == "table" and list or {}) do
        local title = type(item) == "table"
            and Util.decodeHtml(Util.trim(tostring(item.title or ""))) or ""
        if title ~= "" and type(item.slug) == "string" and item.slug ~= "" then
            table.insert(stories, {
                source_id = self.id,
                title = title,
                url = self.base_url .. "/truyen-tranh/" .. item.slug,
                cover_url = type(item.cover_url) == "string"
                    and Util.absoluteUrl(self.base_url, item.cover_url) or nil,
                latest_chapter = chapterNumber(item.latest_chapter),
                kind = self.kind,
            })
        end
    end
    return Util.uniqueBy(stories, "url")
end

function Source:parseApiGenres(raw_json)
    local decoded = Util.parseJson(raw_json)
    local genres = {}
    for _, item in ipairs(type(decoded) == "table" and decoded or {}) do
        local name = type(item) == "table" and item.genre or item
        name = type(name) == "string" and Util.trim(name) or ""
        if name ~= "" then
            table.insert(genres, {
                name = name,
                genre_key = name,
                url = self.base_url .. "/api/comics?genre=" .. ko_util.urlEncode(name),
            })
        end
    end
    table.sort(genres, function(left, right)
        return Util.normalizeSearch(left.name) < Util.normalizeSearch(right.name)
    end)
    return genres
end

function Source:fetchApiGenres()
    if self._genres and self._genres_base == self.base_url then
        return self._genres
    end
    local body = Http:getJson(self.base_url .. "/api/genres", requestHeaders())
    local genres = body and self:parseApiGenres(body) or {}
    if #genres > 0 then
        self._genres = genres
        self._genres_base = self.base_url
    end
    return genres
end

function Source:parseApiListing(raw_json, page)
    local decoded = Util.parseJson(raw_json)
    if type(decoded) ~= "table" or type(decoded.data) ~= "table" then
        return nil
    end
    return {
        stories = self:parseApiStories(decoded.data),
        page = tonumber(decoded.page) or page or 1,
        total_pages = tonumber(decoded.pages) or page or 1,
    }
end

function Source:fetchApiListing(query, page)
    local body, err = Http:getJson(self.base_url .. query, requestHeaders())
    if not body then
        return nil, err
    end
    local result = self:parseApiListing(body, page)
    if result then
        result.genres = self:fetchApiGenres()
    end
    return result
end

function Source:parseApiStory(raw_json, story)
    local decoded = Util.parseJson(raw_json)
    if type(decoded) ~= "table" or type(decoded.slug) ~= "string"
            or type(decoded.chapters) ~= "table" then
        return nil
    end
    local function text(value)
        return type(value) == "string" and Util.trim(value) or nil
    end

    local genres = {}
    for _, item in ipairs(type(decoded.genres) == "table" and decoded.genres or {}) do
        local name = text(type(item) == "table" and item.genre or item)
        if name and name ~= "" then
            table.insert(genres, name)
        end
    end
    if not story.cover_url and text(decoded.cover_url) then
        story.cover_url = Util.absoluteUrl(self.base_url, decoded.cover_url)
    end
    story.details = {
        description = Util.stripTags(text(decoded.description) or ""),
        translator = text(decoded.team_name),
        status = text(decoded.status),
        genres = genres,
    }

    local chapters = {}
    for _, item in ipairs(decoded.chapters) do
        local slug = type(item) == "table" and item.chapter_slug
        if slug and not (item.locked == true) then
            slug = tostring(slug)
            -- Tên chương kèm dòng "8 phút trước" bên dưới: chỉ lấy dòng đầu.
            local title = text(item.title)
            title = title and Util.trim(Util.decodeHtml((title:gsub("[\r\n].*$", "")))) or ""
            table.insert(chapters, {
                title = title ~= "" and title or ("Chapter " .. slug),
                url = self.base_url .. "/truyen-tranh/" .. decoded.slug .. "/chapter-" .. slug,
                source_id = self.id,
                story_url = story.url,
                kind = self.kind,
            })
        end
    end

    return {
        story = story,
        chapters = Util.uniqueBy(chapters, "url"),
        page = 1,
        total_pages = 1,
    }
end

-- Trả nil, nil khi tên miền không có API để nơi gọi chuyển sang đọc HTML.
function Source:fetchApiStory(story)
    local slug = storySlug(story.url)
    if not slug then
        return nil
    end
    local body, err = Http:getJson(self.base_url .. "/api/comics/" .. slug, requestHeaders())
    if not body then
        return nil, err
    end
    return self:parseApiStory(body, story)
end

function Source:parseApiChapter(raw_json, chapter)
    local decoded = Util.parseJson(raw_json)
    if type(decoded) ~= "table" or (next(decoded) ~= nil and decoded[1] == nil) then
        return nil
    end
    local entries = {}
    for index, item in ipairs(decoded) do
        if type(item) == "string" then
            item = { image_url = item }
        end
        if type(item) == "table" then
            table.insert(entries, {
                order = tonumber(item.page_index) or index,
                image_url = type(item.image_url) == "string" and item.image_url or nil,
                src = type(item.src) == "string" and item.src or nil,
            })
        end
    end
    table.sort(entries, function(a, b) return a.order < b.order end)

    local images, seen = {}, {}
    for _, entry in ipairs(entries) do
        local urls = {}
        -- Ảnh gốc trên CDN trước, đường proxy của site làm dự phòng.
        for _, candidate in ipairs({ entry.image_url or false, entry.src or false }) do
            local url = candidate and Util.absoluteUrl(self.base_url, candidate)
            if url and not seen[url] then
                seen[url] = true
                table.insert(urls, url)
            end
        end
        if #urls > 0 then
            table.insert(images, { urls = urls })
        end
    end
    if #images == 0 then
        return nil, "Chương này hiện chưa có ảnh"
    end

    return {
        title = chapter.title,
        images = images,
        url = chapter.url,
        referer = self.base_url .. "/",
        kind = self.kind,
    }
end

-- ============ HTML (tên miền không có API) ============

function Source:parseSearch(html)
    local stories = {}
    local position = 1

    while true do
        local item_start = html:find('<div class="li_truyen"', position, true)
        if not item_start then
            break
        end
        local next_item = html:find('<div class="li_truyen"', item_start + 1, true)
        local item_html = html:sub(item_start, (next_item or (#html + 1)) - 1)
        position = next_item or (#html + 1)

        local anchor = item_html:match("(<a[^>]*>)")
        local href = Util.getAttribute(anchor, "href")
        local image_tag = item_html:match("(<img[^>]*>)")
        local title = item_html:match('<div[^>]-class="name"[^>]*>([%s%S]-)</div>')
        title = Util.stripTags(title) ~= "" and Util.stripTags(title)
            or Util.getAttribute(image_tag, "alt")

        if href and href:find("/truyen-tranh/", 1, true) and title and title ~= "" then
            local cover = Util.getAttribute(image_tag, "data-src")
                or Util.getAttribute(image_tag, "src")
            -- Thẻ truyện ghi chương mới nhất: <div class="chap_name">Chapter 170</div>
            local latest = tonumber(item_html:match('chap_name">%s*[Cc]hapter%s+([%d%.]+)'))
            table.insert(stories, {
                source_id = self.id,
                title = Util.decodeHtml(title),
                url = Util.absoluteUrl(self.base_url, href),
                cover_url = Util.absoluteUrl(self.base_url, cover),
                latest_chapter = latest and latest > 0 and latest or nil,
                kind = self.kind,
            })
        end
    end

    return Util.uniqueBy(stories, "url")
end

function Source:search(query)
    local body, api_err = Http:getJson(
        self.base_url .. "/api/comics/search?q=" .. ko_util.urlEncode(query) .. "&limit=20",
        requestHeaders()
    )
    if body then
        local decoded = Util.parseJson(body)
        if type(decoded) == "table" then
            return self:parseApiStories(decoded.data or decoded)
        end
    elseif isCloudflareError(api_err) then
        return nil, api_err
    end

    local encoded = ko_util.urlEncode(query):gsub("%%20", "+")
    local html, err = Http:get(
        self.base_url .. "/tim-kiem?key=" .. encoded,
        requestHeaders()
    )
    if not html then
        return nil, err
    end
    return self:parseSearch(html)
end

-- Trạng thái ở trang chi tiết (site viết sai chính tả "Tình trang: Full").
-- Trả true khi full/hoàn thành, false khi đang ra, nil nếu không nhận ra.
function Source:parseCompleted(status)
    if type(status) ~= "string" or status == "" then
        return nil
    end
    local lowered = status:lower()
    if lowered:find("full", 1, true)
            or lowered:find("hoàn thành", 1, true)
            or status:find("HOÀN THÀNH", 1, true) then
        return true
    end
    if status:find("đang", 1, true)
            or status:find("Đang", 1, true)
            or status:find("ĐANG", 1, true) then
        return false
    end
    return nil
end

function Source:fetchSearchMeta(story)
    local status
    local page = self:fetchApiStory({ url = story.url })
    if page then
        status = page.story.details.status
    else
        local html, err = Http:get(normalizeUrl(story.url), requestHeaders())
        if not html then
            return nil, err
        end
        status = self:parseStoryDetails(html).status
    end
    local completed = self:parseCompleted(status)
    if completed == nil then
        return nil, "Không đọc được trạng thái"
    end
    return { completed = completed }
end

function Source:parseListing(html, page)
    return {
        stories = self:parseSearch(html),
        genres = Util.parseGenres(html, self.base_url),
        page = page or 1,
        total_pages = Util.maxPage(html, page),
    }
end

function Source:getCompleted(page)
    page = page or 1
    local result = self:fetchApiListing(
        "/api/comics/latest?page=" .. page .. "&limit=20&status=Full", page)
    if result then
        result.title = "Truyện đã hoàn thành"
        return result
    end

    local url = self.base_url .. "/truyen-hoan-thanh"
    if page > 1 then
        url = url .. "?page=" .. page
    end
    local html, err = Http:get(url, requestHeaders())
    if not html then
        return nil, err
    end
    result = self:parseListing(html, page)
    result.title = "Truyện đã hoàn thành"
    return result
end

function Source:getGenre(genre, page)
    page = page or 1
    if genre.genre_key or (genre.url or ""):find("/api/comics", 1, true) then
        local result, err = self:fetchApiListing("/api/comics?page=" .. page
            .. "&limit=20&genre=" .. ko_util.urlEncode(genre.genre_key or genre.name), page)
        if not result then
            return nil, err or "Không đọc được danh sách truyện"
        end
        result.title = genre.name
        result.genre = genre
        return result
    end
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
    local description_html = html:match(
        '<div[^>]-class="[^"]*story%-detail%-info[^"]*"[^>]*>([%s%S]-)</div>'
    )
    local genre_html = html:match(
        '<ul[^>]-class="[^"]*list%-tag%-story[^"]*"[^>]*>([%s%S]-)</ul>'
    )
    local info_html = html:match(
        '<div[^>]-class="txt"[^>]*>([%s%S]-)</div>'
    )
    local info_text = Util.stripTags(info_html)

    return {
        description = Util.stripTags(description_html)
            ~= "" and Util.stripTags(description_html)
            or Util.getMetaContent(html, "name", "description"),
        translator = info_text:match("Nhóm dịch:%s*([^\n]+)"),
        status = info_text:match("Tình trạng:%s*([^\n]+)")
            or info_text:match("Tình trang:%s*([^\n]+)"),
        genres = Util.parseGenreNames(genre_html),
    }
end

function Source:getStoryDetails(story)
    local page = self:fetchApiStory(story)
    if page then
        return page.story.details
    end
    local html, err = Http:get(normalizeUrl(story.url), requestHeaders())
    if not html then
        return nil, err
    end
    return self:parseStoryDetails(html)
end

function Source:parseStoryPage(html, story)
    local chapters = {}
    local story_url = story.url:gsub("/+$", "")
    local story_path = story_url:match("https?://[^/]+(/.*)") or story_url
    local chapter_prefix = story_path .. "/chapter-"
    local chapter_start = html:find('<div class="list-chapters"', 1, true)
    local chapter_html = chapter_start and html:sub(chapter_start) or ""

    if not story.cover_url then
        local cover = html:match(
            '<meta%s+property="og:image"%s+content="([^"]+)"'
        )
        story.cover_url = Util.absoluteUrl(self.base_url, cover)
    end

    local base_domain = (story.url and story.url:match("^(https?://[^/]+)")) or self.base_url
    for anchor_attrs, anchor_html in chapter_html:gmatch("<a([^>]*)>([%s%S]-)</a>") do
        local href = Util.getAttribute(anchor_attrs, "href")
        local chapter_url = Util.absoluteUrl(base_domain, href)
        local chapter_path = chapter_url and (chapter_url:match("https?://[^/]+(/.*)") or chapter_url) or ""
        if chapter_path ~= "" and chapter_path:sub(1, #chapter_prefix) == chapter_prefix then
            local title_html = anchor_html:match("^([%s%S]-)</div>") or anchor_html
            local title = Util.stripTags(title_html)
            table.insert(chapters, {
                title = title ~= "" and title
                    or Util.getAttribute(anchor_attrs, "title")
                    or Util.urlLeaf(chapter_url, "Chapter"),
                url = chapter_url,
                source_id = self.id,
                story_url = story.url,
                kind = self.kind,
            })
        end
    end

    story.details = self:parseStoryDetails(html)
    return {
        story = story,
        chapters = Util.uniqueBy(chapters, "url"),
        page = 1,
        total_pages = 1,
    }
end

function Source:getStoryPage(story)
    local page, api_err = self:fetchApiStory(story)
    if page then
        return page
    end
    if isCloudflareError(api_err) then
        return nil, api_err
    end
    local html, err = Http:get(normalizeUrl(story.url), requestHeaders())
    if not html then
        return nil, err
    end
    return self:parseStoryPage(html, story)
end

function Source:parseChapter(html, chapter)
    local images = {}
    local start_at = html:find('<div class="content_view_chap"', 1, true)
    local end_at = start_at
        and html:find('<div class="control_bottom_content"', start_at, true)
    if not start_at then
        return nil, "Không tìm thấy vùng ảnh của chương"
    end

    local base_domain = (chapter and chapter.url and chapter.url:match("^(https?://[^/]+)")) or self.base_url
    local content = html:sub(start_at, (end_at or (#html + 1)) - 1)
    for image_tag in content:gmatch("(<img[^>]*>)") do
        local url = Util.getAttribute(image_tag, "data-img")
            or Util.getAttribute(image_tag, "data-src")
            or Util.getAttribute(image_tag, "src")
        if url and not url:find("^data:", 1, false) then
            url = Util.absoluteUrl(base_domain, url)
            if url and not url:find("/avatar/") and not url:find("logo") then
                url = decrypt_dualeo_url(url)
                table.insert(images, { urls = { url } })
            end
        end
    end
    local unique_images = {}
    local seen = {}
    for _, image in ipairs(images) do
        local url = image.urls[1]
        if not seen[url] then
            seen[url] = true
            table.insert(unique_images, image)
        end
    end
    if #unique_images == 0 then
        return nil, "Không tìm thấy ảnh của chương"
    end

    local title = html:match("<title>([%s%S]-)</title>")
    title = title and Util.stripTags(title):gsub("%s*%-%s*DuaLeoTruyen%s*$", "")

    return {
        title = title ~= "" and title or chapter.title,
        images = unique_images,
        url = chapter.url,
        referer = chapter.url,
        kind = self.kind,
    }
end

function Source:getChapter(chapter)
    local slug = storySlug(chapter.story_url) or storySlug(chapter.url)
    local number = chapterSlug(chapter.url)
    if slug and number then
        local body, api_err = Http:getJson(
            self.base_url .. "/api/images/" .. slug .. "/" .. number, requestHeaders())
        if body then
            local payload, parse_err = self:parseApiChapter(body, chapter)
            if payload or parse_err then
                return payload, parse_err
            end
        elseif isCloudflareError(api_err) then
            return nil, api_err
        end
    end

    local html, err = Http:get(normalizeUrl(chapter.url), requestHeaders(chapter.story_url))
    if not html then
        return nil, err
    end
    return self:parseChapter(html, chapter)
end

function Source:getImageHeaders()
    return {
        ["Referer"] = self.base_url .. "/",
        ["Accept"] = "image/webp,image/apng,image/*,*/*;q=0.8",
        ["Accept-Language"] = "vi-VN,vi;q=0.9,en;q=0.7",
        ["Cache-Control"] = "no-cache",
    }
end

return Source
