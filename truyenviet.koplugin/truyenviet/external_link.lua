-- Lối thoát khi plugin không đọc được một trang: mở bằng trình duyệt của máy
-- hoặc sao chép đường dẫn. Nút nào máy không làm được thì không hiện.
local Device = require("device")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")

local ExternalLink = {}

local function notify(text)
    UIManager:show(Notification:new{ text = text })
end

local function isWebUrl(url)
    return type(url) == "string" and url:match("^https?://") ~= nil
end

function ExternalLink.open(url)
    local ok, opened = pcall(Device.openLink, Device, url)
    if not ok or opened == false then
        notify("Không mở được trình duyệt. Hãy sao chép link.")
    end
end

function ExternalLink.copy(url)
    local ok = pcall(Device.input.setClipboardText, url)
    notify(ok and "Đã sao chép link." or "Không sao chép được link.")
end

-- Các hàng nút cho ButtonDialog. `after_open` chạy sau khi đã giao link cho
-- trình duyệt (đóng hộp thoại). Sao chép thì giữ nguyên hộp thoại.
function ExternalLink.buttonRows(url, after_open)
    local rows = {}
    if not isWebUrl(url) then
        return rows
    end
    if Device.canOpenLink and Device:canOpenLink() then
        table.insert(rows, {
            {
                text = "Mở trong trình duyệt",
                callback = function()
                    if after_open then after_open() end
                    ExternalLink.open(url)
                end,
            },
        })
    end
    if Device.hasClipboard and Device:hasClipboard()
            and Device.input and Device.input.setClipboardText then
        table.insert(rows, {
            {
                text = "Sao chép link",
                callback = function()
                    ExternalLink.copy(url)
                end,
            },
        })
    end
    return rows
end

return ExternalLink
