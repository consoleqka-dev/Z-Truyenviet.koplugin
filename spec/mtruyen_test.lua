package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local requested = {}
local responses = {}

package.loaded["truyenviet/http_client"] = {
    get = function(_, url)
        table.insert(requested, url)
        if responses[url] then
            return responses[url]
        end
        return nil, "HTTP 404"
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

-- Đọc chính file cấu hình đóng gói: JSON ở đây chỉ gồm object và chuỗi.
local function loadSchema(path)
    local file = assert(io.open(path, "r"))
    local content = file:read("*a")
    file:close()
    local lua = content:gsub('"([%w_%-]+)"(%s*):', '["%1"]%2=')
    return assert(loadstring("return " .. lua))()
end

local GenericSource = require("truyenviet/generic_source")
local source = GenericSource.create(
    loadSchema("truyenviet.koplugin/truyenviet/custom_sources/auto_mtruyen.json"))

local story = { title = "Truyện mẫu", url = "https://mtruyen.net/truyen/mau" }

local function row(number, name)
    return '<a class="flex items-center justify-between py-2 px-3 text-sm" href="/truyen/mau/chuong-'
        .. number .. '"><span class="truncate">Chương <!-- -->' .. number .. '<!-- -->: ' .. name
        .. '</span><span class="text-xs text-gray-400">10 tháng trước</span></a>'
end

local function page(rows)
    return '<a href="/truyen/mau/chuong-1"><button>Đọc từ đầu</button></a>'
        .. '<a href="/truyen/mau/chuong-69"><button>Đọc mới nhất</button></a>'
        .. '<div><span>Tác giả:</span><span class="font-medium">Cải</span></div>'
        .. rows
        .. '<div class="text-sm prose max-w-none">Giới thiệu truyện.</div>'
        .. '<script>"text":"Trạng thái: Hoàn thành."</script>'
        .. [[<script>\"totalChapters\":69,\"chaptersPerPage\":50</script>]]
end

responses[story.url .. "?cs=asc&cp=1"] = page(row(1, "Mở đầu") .. row(2, "Tiếp theo"))
responses[story.url .. "?cs=asc&cp=2"] = page(row(51, "Trở lại") .. row(52, "Kết"))

local first = assert(source:getStoryPage(story, 1))
assert(first.total_pages == 2, "tổng số trang: " .. tostring(first.total_pages))
assert(#first.chapters == 2, "không được lẫn nút Đọc từ đầu/mới nhất: " .. #first.chapters)
assert(first.chapters[1].title == "Chương 1: Mở đầu", first.chapters[1].title)
assert(first.chapters[2].title == "Chương 2: Tiếp theo", first.chapters[2].title)
assert(first.chapters[1].url == "https://mtruyen.net/truyen/mau/chuong-1")

local second = assert(source:getStoryPage(story, 2))
assert(second.page == 2 and second.total_pages == 2)
assert(second.chapters[1].title == "Chương 51: Trở lại", second.chapters[1].title)
assert(requested[#requested] == story.url .. "?cs=asc&cp=2")

assert(story.details.author == "Cải", tostring(story.details.author))
assert(story.details.status == "Hoàn thành", tostring(story.details.status))
assert(story.details.description == "Giới thiệu truyện.", story.details.description)

local missing, err = source:getStoryPage(story, 3)
assert(missing == nil and err == "HTTP 404", "lỗi tải trang không được thay bằng trang khác")

-- Danh sách dùng ?page=N, không dùng /trang-N/.
local base = "https://mtruyen.net"
for _, case in ipairs({
    { source.getHot, base .. "/tat-ca?sort=views", base .. "/tat-ca?sort=views&page=2" },
    { source.getUpdating, base .. "/tat-ca?sort=updated", base .. "/tat-ca?sort=updated&page=2" },
    { source.getCompleted, base .. "/tat-ca?status=completed", base .. "/tat-ca?status=completed&page=2" },
}) do
    for number = 1, 2 do
        responses[case[number + 1]] = "<html></html>"
        assert(case[1](source, number))
        assert(requested[#requested] == case[number + 1], requested[#requested])
    end
end

local genre = { name = "1v1", url = base .. "/the-loai/1v1" }
responses[genre.url] = "<html></html>"
responses[genre.url .. "?page=2"] = "<html></html>"
assert(source:getGenre(genre, 1))
assert(requested[#requested] == genre.url, requested[#requested])
assert(source:getGenre(genre, 2))
assert(requested[#requested] == genre.url .. "?page=2", requested[#requested])

print("mtruyen_test: passed")
