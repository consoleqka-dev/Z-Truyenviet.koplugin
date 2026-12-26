-- Test nút "Mở trong trình duyệt" / "Sao chép link".
-- Chạy: luajit spec/external_link_test.lua
package.path = "truyenviet.koplugin/?.lua;" .. package.path

local shown, opened, copied = {}, {}, {}
local can_open, has_clipboard, open_result = true, true, true

local Device = {
    canOpenLink = function() return can_open end,
    hasClipboard = function() return has_clipboard end,
    openLink = function(_, url)
        table.insert(opened, url)
        return open_result
    end,
    input = {
        setClipboardText = function(text) table.insert(copied, text) end,
    },
}
package.preload["device"] = function() return Device end
package.preload["ui/uimanager"] = function()
    return { show = function(_, widget) table.insert(shown, widget) end }
end
package.preload["ui/widget/notification"] = function()
    return { new = function(_, o) return o end }
end

local ExternalLink = require("truyenviet/external_link")

local passed = 0
local function assertEqual(expected, actual, label)
    if expected ~= actual then
        error(string.format("%s: mong đợi %s, nhận %s", label,
            tostring(expected), tostring(actual)), 2)
    end
    passed = passed + 1
end

local URL = "https://truyen.moe/manga/490-iruma-gia-dao/chapters/471"

local function labels(rows)
    local out = {}
    for _, row in ipairs(rows) do
        table.insert(out, row[1].text)
    end
    return table.concat(out, "|")
end

local closed = 0
local rows = ExternalLink.buttonRows(URL, function() closed = closed + 1 end)
assertEqual("Mở trong trình duyệt|Sao chép link", labels(rows), "đủ hai nút")

rows[1][1].callback()
assertEqual(URL, opened[1], "mở đúng link")
assertEqual(1, closed, "mở thì đóng hộp thoại")
assertEqual(0, #shown, "mở được thì không báo gì")

rows[2][1].callback()
assertEqual(URL, copied[1], "sao chép đúng link")
assertEqual(1, closed, "sao chép giữ nguyên hộp thoại")
assertEqual("Đã sao chép link.", shown[#shown].text, "báo đã sao chép")

open_result = false
ExternalLink.open(URL)
assertEqual("Không mở được trình duyệt. Hãy sao chép link.", shown[#shown].text,
    "báo khi không mở được")

can_open = false
assertEqual("Sao chép link", labels(ExternalLink.buttonRows(URL)),
    "máy không có trình duyệt")
has_clipboard = false
assertEqual("", labels(ExternalLink.buttonRows(URL)), "máy không có clipboard")

can_open, has_clipboard = true, true
assertEqual("", labels(ExternalLink.buttonRows(nil)), "không có link")
assertEqual("", labels(ExternalLink.buttonRows("/chuong-1")), "link tương đối")

print(string.format("external_link: %d assertions passed", passed))
