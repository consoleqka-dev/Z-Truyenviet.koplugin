local Http = require("truyenviet/http_client")
local Util = require("truyenviet/helpers")
local ko_util = require("util")

-- Danh sách, tìm kiếm và trang truyện đọc HTML; mục lục lấy từ API JSON của
-- trang (/api/web/chapters) theo đúng các nhóm chương trang truyện khai báo.
--
-- Nội dung chương được trang mã hoá: HTML chỉ có vài đoạn xem trước, phần đầy
-- đủ do một script làm rối giải mã trong trình duyệt. Plugin không tìm cách
-- vượt lớp này: getChapter() chỉ trả thông báo kèm đường dẫn để mở bằng trình
-- duyệt.

local Source = {
    id          = "xtruyen",
    name        = "XTruyen",
    kind        = "text",
    base_url    = "https://xtruyen.vn",
    -- Mục lục không có nút tải.
    browse_only = true,
}

-- story.url -> { post_id, slug, groups }, để lật trang mục lục không phải tải
-- lại trang truyện.
local chapter_indexes = {}

function Source:getCoverHeaders()
    return {
        ["Referer"] = self.base_url .. "/",
        ["User-Agent"] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
    }
end

function Source:parseStoryList(html)
    local stories = {}
    for block in tostring(html or ""):gmatch('<article class="xt%-archive%-item">(.-)</article>') do
        -- Thuộc tính title của ảnh là tên gọn; tiêu đề h3 hay kèm "(MP3)".
        local thumb = block:match('<a class="xt%-archive%-thumb"([^>]*)>')
        local href = Util.getAttribute(thumb, "href")
        local title = Util.getAttribute(thumb, "title")
        if href and title then
            local cover = block:match('<img[^>]-src="([^"]+)"')
            -- Ảnh trong danh sách chỉ 60x85; img.* là bản đủ lớn.
            cover = cover and cover:gsub("^https://thumb%.xtruyen%.vn/", "https://img.xtruyen.vn/")
            local chapter_href = block:match('<div class="xt%-archive%-chap">%s*<a href="([^"]+)"')
            table.insert(stories, {
                source_id = self.id,
                title = Util.trim(Util.decodeHtml(title)),
                url = Util.absoluteUrl(self.base_url, href),
                cover_url = cover and Util.absoluteUrl(self.base_url, cover) or nil,
                kind = self.kind,
                latest_chapter = chapter_href and tonumber(chapter_href:match("chuong%-(%d+)/?$")) or nil,
                completed = block:find("xt-badge-full", 1, true) ~= nil,
            })
        end
    end
    return Util.uniqueBy(stories, "url")
end

function Source:search(query)
    local encoded = ko_util.urlEncode(query):gsub("%%20", "+")
    local url = self.base_url .. "/?s=" .. encoded .. "&post_type=wp-manga"
    local html, err = Http:get(url, self:getCoverHeaders())
    if not html then return nil, err end
    return self:parseStoryList(html)
end

function Source:getListing(query, page, title)
    page = page or 1
    local url = self.base_url .. "/truyen/?" .. query .. "page=" .. page
    local html, err = Http:get(url, self:getCoverHeaders())
    if not html then return nil, err end
    return {
        stories = self:parseStoryList(html),
        page = page,
        total_pages = Util.maxPage(html, page),
        title = title,
    }
end

function Source:getCompleted(page)
    return self:getListing("m_orderby=trending&status=end&", page, "Truyện Hoàn Thành")
end

function Source:getHot(page)
    return self:getListing("m_orderby=trending&", page, "Truyện HOT")
end

function Source:getUpdating(page)
    return self:getListing("m_orderby=latest&", page, "Mới Cập Nhật")
end

function Source:getSections()
    return {
        { id = "updating", name = "🆕 Mới Cập Nhật" },
        { id = "hot", name = "🔥 Truyện HOT" },
        { id = "completed", name = "✅ Hoàn Thành" },
        { id = "search", name = "⌕ Tìm Kiếm" },
    }
end

local function metaRow(html, label)
    return html:match('<span class="xt%-meta%-label">%s*' .. label .. '%s*</span>%s*<div[^>]*>(.-)</div>')
end

function Source:parseStoryDetails(html)
    local description = html:match('id="xtSynopsisBody"[^>]*>(.-)</div>%s*<button')
        or Util.getMetaContent(html, "name", "description")
    local author = metaRow(html, "Tác giả")
    local status = metaRow(html, "Trạng thái")

    local genres = {}
    for name in tostring(metaRow(html, "Thể loại") or ""):gmatch("<a[^>]*>([^<]+)</a>") do
        table.insert(genres, Util.trim(Util.decodeHtml(name)))
    end

    return {
        description = Util.stripTags(description or ""),
        author = author and Util.stripTags(author) or nil,
        status = status and Util.stripTags(status) or nil,
        genres = genres,
    }
end

function Source:getStoryDetails(story)
    local html, err = Http:get(story.url, self:getCoverHeaders())
    if not html then return nil, err end
    return self:parseStoryDetails(html)
end

function Source:parseChapterIndex(html)
    local section = html:match('<section[^>]-id="chapterListSection"([^>]*)>')
    local post_id = Util.getAttribute(section, "data-post-id")
    local slug = Util.getAttribute(section, "data-slug")
    if not post_id or not slug then return nil end

    local groups = {}
    for attrs in html:gmatch('<details class="chap%-group([^>]*)>') do
        local offset = tonumber(Util.getAttribute(attrs, "data-offset"))
        local limit = tonumber(Util.getAttribute(attrs, "data-limit"))
        if offset and limit then
            table.insert(groups, {
                offset = offset,
                limit = limit,
                volume_id = tonumber(Util.getAttribute(attrs, "data-volume-id")),
            })
        end
    end
    if #groups == 0 then return nil end
    return { post_id = post_id, slug = slug, groups = groups }
end

function Source:getChapterGroup(story, index, group)
    local url = self.base_url .. "/api/web/chapters?post_id=" .. index.post_id
        .. "&order=asc&slug=" .. index.slug
        .. "&offset=" .. group.offset .. "&limit=" .. group.limit
    if group.volume_id and group.volume_id >= 0 then
        url = url .. "&volume_id=" .. group.volume_id
    end
    local body, err = Http:get(url, self:getCoverHeaders())
    if not body then return nil, err end
    local json = require("json")
    local ok, data = pcall(json.decode, body)
    if not ok or type(data) ~= "table" or data.ok ~= true or type(data.items) ~= "table" then
        return nil, "XTruyen trả mục lục không đọc được"
    end

    local chapters = {}
    for _, item in ipairs(data.items) do
        if type(item.url) == "string" then
            local title = Util.trim(Util.decodeHtml(tostring(item.title or "")))
            title = title:gsub("^chương", "Chương")
            table.insert(chapters, {
                title = title ~= "" and title or tostring(item.slug or item.url),
                url = Util.absoluteUrl(self.base_url, item.url),
                source_id = self.id,
                story_url = story.url,
                kind = self.kind,
            })
        end
    end
    return chapters
end

function Source:getStoryPage(story, page)
    page = page or 1
    local index = chapter_indexes[story.url]
    if page == 1 or not index then
        local html, err = Http:get(story.url, self:getCoverHeaders())
        if not html then return nil, err end
        index = self:parseChapterIndex(html)
        if not index then
            return nil, "Không tìm thấy mục lục trên XTruyen"
        end
        chapter_indexes[story.url] = index
        story.details = self:parseStoryDetails(html)
    end

    local chapters = {}
    local group = index.groups[page]
    if group then
        local err
        chapters, err = self:getChapterGroup(story, index, group)
        if not chapters then return nil, err end
    end
    return {
        story = story,
        chapters = chapters,
        page = page,
        total_pages = #index.groups,
    }
end

function Source:getChapter(chapter)
    return nil, "XTruyen mã hoá nội dung chương nên plugin không tải và đọc được."
        .. "\nHãy mở bằng trình duyệt:\n" .. tostring(chapter.url or "")
end

return Source
