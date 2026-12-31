-- Chia trang của danh sách dạng thẻ: chạy bằng `luajit spec/card_list_test.lua`.
package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local tests_run = 0
local function check(condition, message)
    tests_run = tests_run + 1
    assert(condition, message)
end

local function stub(name, value)
    package.preload[name] = function()
        return value
    end
end

-- Mỗi ký tự rộng 10, dòng cao 30 (tên) hoặc 20 (dòng phụ).
local measured = 0
local function newWidget(o)
    o.free = function() end
    return o
end
stub("ui/widget/textwidget", {
    new = function(_, o)
        measured = measured + 1
        o.getSize = function() return { w = #o.text * 10, h = 20 } end
        return newWidget(o)
    end,
})
stub("ui/widget/textboxwidget", {
    new = function(_, o)
        local line = o.face.size == 20 and 30 or 20
        o.getSize = function() return { w = o.width, h = line } end
        o.vertical_string_list = {}
        for i = 1, math.ceil(#o.text * 10 / o.width) do
            o.vertical_string_list[i] = true
        end
        return newWidget(o)
    end,
})
for _, name in ipairs({
    "ffi/blitbuffer", "device", "ui/widget/container/framecontainer", "ui/geometry",
    "ui/gesturerange", "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
    "ui/widget/container/centercontainer", "ui/widget/imagewidget",
    "ui/widget/linewidget", "ui/uimanager", "ui/widget/verticalgroup", "ui/widget/verticalspan",
}) do
    stub(name, {
        new = function(_, o)
            o.getSize = o.getSize or function() return { w = 0, h = 0 } end
            return o
        end,
        isTouchDevice = function() return false end,
    })
end
stub("ui/widget/container/inputcontainer", { extend = function(_, o) return o end })
stub("ui/size", { padding = { large = 10 }, line = { medium = 2 }, border = { thin = 1 } })
stub("truyenviet/font_helper", { getFace = function(_, _, size) return { size = size } end })

local CardList = require("truyenviet/widgets/card_list")

local function menuOf(items, height)
    return { item_table = items, available_height = height, inner_dimen = { w = 420 } }
end

local function pages(menu)
    local out = {}
    for i, page in ipairs(menu.page_items) do
        out[i] = table.concat(page, ",")
    end
    return table.concat(out, "|")
end

-- Chữ rộng 400: tên một dòng = 2*10 + 2 + 30 = 52; có dòng phụ = 72.
local items = {
    { text = "Ngắn" },
    { text = "A", detail = "B" },
    { text = string.rep("x", 60) },
    { text = string.rep("y", 500), detail = string.rep("z", 500) },
    { text = "A", mandatory = "12 file" },
}
local menu = menuOf(items, 130)
CardList.setupItemHeights(menu)
check(items[1].height == 52 and items[2].height == 72, "cao theo số dòng")
check(items[3].height == 82, "tên dài xuống hai dòng")
check(items[4].height == 22 + 3 * 30 + 2 * 20, "tối đa 3 dòng tên, 2 dòng phụ")
check(pages(menu) == "1,2|3|4|5", "xếp đầy từng trang, mục cao hơn trang vẫn có chỗ: " .. pages(menu))

measured = 0
CardList.setupItemHeights(menu)
check(measured == 0, "không đo lại khi vẽ lại cùng bề rộng")
menu.inner_dimen.w = 1020
CardList.setupItemHeights(menu)
check(items[3].height == 52, "đổi bề rộng (xoay máy) thì đo lại")

-- Chỗ cho ghi chú bên phải làm tên hẹp lại.
local narrow = menuOf({ { text = string.rep("x", 35), mandatory = "12 file" } }, 500)
CardList.setupItemHeights(narrow)
check(narrow.item_table[1].height == 82, "ghi chú bên phải chiếm chỗ của tên")

local grouped = menuOf({
    { text = "A" }, { text = "▸ thư mục", select_enabled = false }, { text = "B" },
}, 110)
CardList.setupItemHeights(grouped)
check(pages(grouped) == "1|2,3", "tiêu đề thư mục không nằm một mình cuối trang: " .. pages(grouped))

-- Ô bìa cao 2 dòng tên + 2 dòng phụ = 100, rộng 68: thẻ cao 122 và chữ hẹp
-- lại còn 400 - 68 - 10 = 322.
local thumbs = menuOf({
    { text = "A", thumb = true },
    { text = string.rep("x", 35), thumb = true },
    { text = string.rep("x", 35) },
    { text = string.rep("y", 500), detail = string.rep("z", 500), thumb = true },
}, 500)
CardList.setupItemHeights(thumbs)
check(thumbs.item_table[1].height == 122, "thẻ có bìa cao ít nhất bằng bìa")
check(thumbs.item_table[2]._card.title_lines == 2 and thumbs.item_table[3]._card.title_lines == 1,
    "ô bìa làm chữ hẹp lại")
check(thumbs.item_table[4].height == 22 + 3 * 30 + 2 * 20, "chữ cao hơn bìa thì theo chữ")

-- Nút bên phải rộng theo nhãn dài nhất (60 + 2*10) làm chữ hẹp lại còn
-- 400 - 80 - 10 = 310, và thẻ cao thêm để nút dễ chạm: 2*10 + 2 + 30 + 10.
local taps = {}
local buttoned = menuOf({
    { text = string.rep("x", 35), button = { labels = { "abc", "abcdef" } } },
}, 500)
CardList.setupItemHeights(buttoned)
local layout = buttoned.item_table[1]._card
check(layout.button_width == 80 and layout.text_width == 310, "nút chiếm chỗ của chữ")
check(layout.title_lines == 2, "tên xuống dòng khi có nút")
check(buttoned.item_table[1].height == 82, "thẻ có nút: " .. buttoned.item_table[1].height)

local entry = { button = { callback = function() taps[#taps + 1] = "button" end } }
local card = {
    entry = entry,
    menu = { onMenuSelect = function() taps[#taps + 1] = "row" end },
    button_zone = 95,
    dimen = { x = 0, w = 420 },
    flashThen = function(_, action) action() return true end,
}
CardList.CardItem.onTapSelect(card, nil, { pos = { x = 400 } })
CardList.CardItem.onTapSelect(card, nil, { pos = { x = 200 } })
CardList.CardItem.onTapSelect(card)
card.button_zone = nil
CardList.CardItem.onTapSelect(card, nil, { pos = { x = 400 } })
check(table.concat(taps, ",") == "button,row,row,row",
    "chỉ chạm vào cột nút mới gọi nút: " .. table.concat(taps, ","))

-- Ghi chú nằm sát mép phải kể cả khi mục chừa chỗ nút mà không vẽ nút.
local done = menuOf({
    { text = "A", mandatory = "xong", button = { labels = { "abc" }, text_func = function() end } },
    { text = "A", mandatory = "xong" },
}, 500)
CardList.setupItemHeights(done)
for index, entry_done in ipairs(done.item_table) do
    local drawn = setmetatable({ entry = entry_done, menu = done }, { __index = CardList.CardItem })
    drawn:init()
    local title_row = drawn[1][1][2][2][1]
    local right = title_row[1].width + title_row[2].width + title_row[3]:getSize().w
    check(right == 400, "ghi chú sát mép phải (mục " .. index .. "): " .. right)
end

local empty = menuOf({}, 100)
CardList.setupItemHeights(empty)
check(#empty.page_items == 1 and #empty.page_items[1] == 0, "danh sách rỗng")

print("card_list_test: " .. tests_run .. " kiểm tra đạt")
