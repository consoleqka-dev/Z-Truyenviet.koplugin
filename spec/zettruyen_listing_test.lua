-- Trang danh sách của ZetTruyen: thẻ truyện, trạng thái, phân trang, thể loại.
local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    package.path,
}, ";")

local requests, body = {}, nil
package.preload["truyenviet/http_client"] = function()
    return {
        get = function(_, url)
            requests[#requests + 1] = url
            if not body then return nil, "offline" end
            return body
        end,
    }
end
package.preload["truyenviet/debugger"] = function()
    return { write = function() end }
end
package.preload["socket.url"] = function()
    return { absolute = function(_, href) return href end }
end
package.preload["util"] = function()
    return {
        htmlEntitiesToUtf8 = function(value) return (value:gsub("&amp;", "&")) end,
        urlEncode = function(value) return value end,
    }
end

local function assertEqual(actual, expected, label)
    if actual ~= expected then
        error(string.format("%s: expected %q, got %q", label, tostring(expected), tostring(actual)), 2)
    end
end

local Source = require("truyenviet/sources/zettruyen")
local SITE = Source.base_url

local function card(slug, title, badge, chapter)
    return '<a href="' .. SITE .. "/truyen-tranh/" .. slug .. '">\n<div>'
        .. (badge and ('<span \n data-state="' .. badge .. '"\n   class="absolute top-0">x</span>') or "")
        .. '<img alt="' .. title .. '" title="' .. title .. '" class="a"\n src="https://cdn1.zetimage.com/thumb/'
        .. slug .. '.jpg" />'
        .. (chapter and ('<span class="b">\n   Chương ' .. chapter .. "\n  </span>") or "")
        .. "</div></a>\n"
end

body = card("one-piece", "One &amp; Piece", "Đang tiến hành", "1197")
    .. card("versus", "Versus", "Hoàn Thành", "39.5")
    .. card("la", "Lạ", "Tạm ngưng", nil)
    .. '<a href="" class="x">Trang trước</a>'
    .. '<a href="' .. SITE .. '/tim-kiem-nang-cao?sort=bookmark&amp;page=1">1</a>'
    .. '<a href="' .. SITE .. '/tim-kiem-nang-cao?sort=bookmark&amp;page=3">3</a>'
    .. '<a href="/the-loai/action"> Action </a><a href="' .. SITE .. '/the-loai/ngon-tinh">Ngôn Tình</a>'
    .. '<a href="/the-loai/ngon-tinh">Truyện tranh ngôn tình</a>'

local result = Source:getHot(2)
assertEqual(requests[#requests], SITE .. "/tim-kiem-nang-cao?sort=bookmark&page=2", "hot url")
assertEqual(#result.stories, 3, "story count")
local first, second, third = result.stories[1], result.stories[2], result.stories[3]
assertEqual(first.title, "One & Piece", "title")
assertEqual(first.url, SITE .. "/truyen-tranh/one-piece", "story url")
assertEqual(first.cover_url, "https://cdn1.zetimage.com/thumb/one-piece.jpg", "cover")
assertEqual(first.latest_chapter, 1197, "latest chapter")
assertEqual(first.completed, false, "ongoing")
assertEqual(second.latest_chapter, 39.5, "decimal chapter")
assertEqual(second.completed, true, "completed")
assertEqual(third.latest_chapter, nil, "no chapter")
assertEqual(third.completed, nil, "unknown status")
assertEqual(result.total_pages, 3, "next page is reachable")
assertEqual(#result.genres, 2, "one entry per genre")
assertEqual(result.genres[1].name, "Action", "genre name")
assertEqual(result.genres[2].url, SITE .. "/the-loai/ngon-tinh", "genre url")

Source:getCompleted(1)
assertEqual(requests[#requests], SITE .. "/tim-kiem-nang-cao?status=Ho%C3%A0n%20th%C3%A0nh", "completed url")
Source:getUpdating(1)
assertEqual(requests[#requests], SITE .. "/tim-kiem-nang-cao?sort=latest", "updating url")

local genre = result.genres[1]
result = Source:getGenre(genre, 2)
assertEqual(requests[#requests], SITE .. "/the-loai/action?page=2", "genre url with page")
assertEqual(result.genre, genre, "genre kept")
assertEqual(result.title, "Action", "genre title")
assertEqual(Source:getGenre({ name = "x", url = SITE }, 1), nil, "invalid genre")

-- Trang cuối không có liên kết trang sau.
body = card("one-piece", "One Piece", nil, "1")
assertEqual(Source:getHot(7).total_pages, 7, "last page")

body = '<input type="checkbox" value="co-dai" name="genres[]" id="co-dai"\n class="x" >\n <span>Cổ Đại</span>'
    .. '<a href="/the-loai/action">Action</a>'
local genres = Source:getGenresList()
assertEqual(requests[#requests], SITE .. "/the-loai", "genre list url")
assertEqual(#genres, 1, "filter checkboxes win over links")
assertEqual(genres[1].name, "Cổ Đại", "checkbox genre name")

body = nil
local listing, err = Source:getHot(1)
assertEqual(listing, nil, "offline listing")
assertEqual(err, "offline", "offline reason")

print("zettruyen_listing_test: OK")
