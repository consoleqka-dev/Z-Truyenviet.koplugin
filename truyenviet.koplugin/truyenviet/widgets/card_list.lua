-- Danh sách dạng thẻ trên nền Menu của KOReader: tên in đậm (dài thì xuống
-- dòng), dòng phụ nhỏ và nhạt, ghi chú nằm bên phải tên. Menu vẫn lo lật
-- trang, thanh tiêu đề, vuốt và phím; ở đây chỉ thay cách chia trang và cách
-- dựng từng mục. Mục là { text, detail, mandatory | mandatory_func, ... }.
-- Mục có thumb = true được chừa ô ảnh bìa bên trái, cover() trả về đường dẫn
-- ảnh (nil thì để ô trống). menu:page_hook() được gọi sau mỗi lần dựng trang.
-- Mục có button = { labels, text_func, callback } được chừa một nút bên phải:
-- chỗ đủ cho nhãn dài nhất trong labels, text_func() trả nil thì không vẽ nút.
-- Chạm vào cột nút gọi button.callback, chạm chỗ khác vẫn là chọn mục.
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local FontHelper = require("truyenviet/font_helper")

local CardList = {
    title_font_size = 20,
    detail_font_size = 16,
    max_title_lines = 3,
    max_detail_lines = 2,
}

local function textWidth(text, face, bold)
    local widget = TextWidget:new{ text = text, face = face, bold = bold }
    local width = widget:getSize().w
    widget:free()
    return width
end

local function lineHeight(face, bold)
    local box = TextBoxWidget:new{ text = "A", face = face, bold = bold, width = 1000 }
    local height = box:getSize().h
    box:free()
    return height
end

local function metrics(menu)
    local width = menu.inner_dimen.w
    local cached = menu._card_metrics
    if cached and cached.width == width then
        return cached
    end
    local title_face = FontHelper:getFace("smallinfofont", CardList.title_font_size)
    local detail_face = FontHelper:getFace("smallinfofont", CardList.detail_font_size)
    cached = {
        width = width,
        title_face = title_face,
        detail_face = detail_face,
        title_line = lineHeight(title_face, true),
        detail_line = lineHeight(detail_face),
        padding_h = Size.padding.large,
        padding_v = Size.padding.large,
        gap = Size.padding.large,
        line = Size.line.medium,
        text_width = width - 2 * Size.padding.large,
        -- Trạng thái tải đổi trong lúc xem nên chừa sẵn chỗ cho chữ dài nhất.
        status_width = textWidth("⤓ đang tải", detail_face),
        border = Size.border.thin,
    }
    -- Bìa cao bằng hai dòng tên cộng hai dòng phụ, tỉ lệ như bìa truyện.
    cached.cover_height = 2 * cached.title_line + 2 * cached.detail_line
    cached.cover_width = math.floor(cached.cover_height * 0.68)
    menu._card_metrics = cached
    return cached
end

-- Số dòng khi xuống dòng ở bề rộng cho trước. Phần lớn vừa một dòng nên đo
-- nhanh trước, chỉ dựng TextBoxWidget khi phải xuống dòng.
local function countLines(text, face, bold, width, limit)
    if textWidth(text, face, bold) <= width then
        return 1
    end
    local box = TextBoxWidget:new{
        text = text, face = face, bold = bold, width = width, for_measurement_only = true,
    }
    local lines = #box.vertical_string_list
    box:free()
    return math.min(lines, limit)
end

local function layoutOf(item, m)
    local cached = item._card
    if cached and cached.metrics == m and cached.mandatory == item.mandatory then
        return cached
    end
    local mandatory_width = 0
    if item.mandatory_func then
        mandatory_width = m.status_width
    elseif item.mandatory then
        mandatory_width = textWidth(tostring(item.mandatory), m.detail_face)
    end
    local button_width = 0
    if item.button then
        for _, label in ipairs(item.button.labels) do
            button_width = math.max(button_width, textWidth(label, m.detail_face) + 2 * m.padding_h)
        end
    end
    local text_width = m.text_width - (item.thumb and m.cover_width + m.gap or 0)
        - (button_width > 0 and button_width + m.gap or 0)
    local title_width = text_width - (mandatory_width > 0 and mandatory_width + m.gap or 0)
    local layout = {
        metrics = m,
        text_width = text_width,
        mandatory = item.mandatory,
        mandatory_width = mandatory_width,
        button_width = button_width,
        title_width = title_width,
        title_lines = countLines(item.text, m.title_face, true, title_width, CardList.max_title_lines),
        detail_lines = 0,
    }
    if item.detail then
        layout.detail_lines = countLines(item.detail, m.detail_face, false, text_width, CardList.max_detail_lines)
    end
    local body = layout.title_lines * m.title_line + layout.detail_lines * m.detail_line
    if item.thumb then
        body = math.max(body, m.cover_height)
    end
    if item.button then
        body = math.max(body, m.title_line + m.padding_v)
    end
    layout.height = 2 * m.padding_v + m.line + body
    item._card = layout
    return layout
end

-- Thay Menu:setupItemHeights: thẻ cao thấp khác nhau, xếp đầy từng trang. Dòng
-- tiêu đề thư mục không được nằm một mình ở cuối trang.
function CardList.setupItemHeights(menu)
    local m = metrics(menu)
    local items = menu.item_table
    menu.page_items = {}
    local page, used = {}, 0
    for index, item in ipairs(items) do
        item.height = layoutOf(item, m).height
        local needed = item.height
        if item.select_enabled == false and items[index + 1] then
            needed = needed + layoutOf(items[index + 1], m).height
        end
        if used + needed > menu.available_height and #page > 0 then
            table.insert(menu.page_items, page)
            page, used = {}, 0
        end
        page[#page + 1] = index
        used = used + item.height
    end
    table.insert(menu.page_items, page)
end

-- Ô bìa: ảnh nếu đã có trong cache, không thì khung trống cùng kích thước.
local function coverWidget(item, m)
    local width = m.cover_width - 2 * m.border
    local height = m.cover_height - 2 * m.border
    local image
    local path = item.cover and item.cover()
    if path then
        local ok, widget = pcall(function()
            local candidate = ImageWidget:new{
                file = path, width = width, height = height, scale_factor = 0,
            }
            candidate:getSize() -- ảnh hỏng thì lỗi ở đây, không phải lúc vẽ
            return candidate
        end)
        if ok then
            image = widget
        else
            os.remove(path)
        end
    end
    return FrameContainer:new{
        padding = 0,
        margin = 0,
        bordersize = m.border,
        color = Blitbuffer.COLOR_GRAY,
        CenterContainer:new{
            dimen = Geom:new{ w = width, h = height },
            image or TextWidget:new{ text = "—", face = m.detail_face, fgcolor = Blitbuffer.COLOR_GRAY },
        },
    }
end

local function buttonWidget(label, width, m)
    return FrameContainer:new{
        padding = 0,
        margin = 0,
        bordersize = m.border,
        radius = Size.radius.button,
        CenterContainer:new{
            dimen = Geom:new{ w = width - 2 * m.border, h = m.title_line + m.padding_v - 2 * m.border },
            TextWidget:new{ text = label, face = m.detail_face },
        },
    }
end

local CardItem = InputContainer:extend{
    entry = nil,
    menu = nil,
}

function CardItem:init()
    local item = self.entry
    local m = self.menu._card_metrics
    local layout = layoutOf(item, m)
    self.dimen = Geom:new{ x = 0, y = 0, w = m.width, h = layout.height }

    local function textBox(text, face, bold, width, lines, line_height, color)
        return TextBoxWidget:new{
            text = text,
            face = face,
            bold = bold,
            width = width,
            height = lines * line_height,
            height_overflow_show_ellipsis = true,
            fgcolor = color,
        }
    end

    local title_row = HorizontalGroup:new{
        align = "top",
        textBox(item.text, m.title_face, true, layout.title_width, layout.title_lines, m.title_line,
            item.dim and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK),
    }
    local button_label = item.button and item.button.text_func()
    local mandatory = item.mandatory_func and item.mandatory_func() or item.mandatory
    if mandatory then
        local label = TextWidget:new{
            text = tostring(mandatory),
            face = m.detail_face,
            max_width = layout.mandatory_width,
        }
        local free = layout.text_width - layout.title_width - label:getSize().w
        -- Không vẽ nút thì ghi chú lấp chỗ chừa cho nút, sát mép phải như mục khác.
        if item.button and not button_label then
            free = free + layout.button_width + m.gap
        end
        table.insert(title_row, HorizontalSpan:new{ width = math.max(free, 0) })
        table.insert(title_row, label)
    end

    local column = VerticalGroup:new{ align = "left", title_row }
    if item.detail then
        table.insert(column, textBox(item.detail, m.detail_face, false, layout.text_width,
            layout.detail_lines, m.detail_line, Blitbuffer.COLOR_DARK_GRAY))
    end

    local body_height = layout.height - m.line
    local row = HorizontalGroup:new{
        align = "top",
        HorizontalSpan:new{ width = m.padding_h },
    }
    if item.thumb then
        table.insert(row, coverWidget(item, m))
        table.insert(row, HorizontalSpan:new{ width = m.gap })
    end
    table.insert(row, column)
    self.button_zone = nil
    if button_label then
        local free = layout.text_width - column:getSize().w
        table.insert(row, HorizontalSpan:new{ width = math.max(free, 0) + m.gap })
        table.insert(row, buttonWidget(button_label, layout.button_width, m))
        -- Cả cột bên phải, cao bằng thẻ: nút vẽ nhỏ nhưng dễ chạm trúng.
        self.button_zone = layout.button_width + m.padding_h + math.floor(m.gap / 2)
    end
    self.separator = LineWidget:new{
        dimen = Geom:new{ w = m.width, h = m.line },
        background = Blitbuffer.COLOR_GRAY,
    }
    self[1] = FrameContainer:new{
        padding = 0,
        margin = 0,
        bordersize = 0,
        VerticalGroup:new{
            align = "left",
            VerticalSpan:new{ width = m.padding_v },
            row,
            VerticalSpan:new{ width = math.max(body_height - m.padding_v - row:getSize().h, 0) },
            self.separator,
        },
    }

    if Device:isTouchDevice() then
        self.ges_events.TapSelect = {
            GestureRange:new{ ges = "tap", range = self.dimen },
        }
        self.ges_events.HoldSelect = {
            GestureRange:new{ ges = "hold", range = self.dimen },
        }
    end
end

function CardItem:onFocus()
    self.separator.background = Blitbuffer.COLOR_BLACK
    return true
end

function CardItem:onUnfocus()
    self.separator.background = Blitbuffer.COLOR_GRAY
    return true
end

-- Chớp đảo màu rồi mới gọi hành động, giống MenuItem của KOReader.
function CardItem:flashThen(action)
    local frame = self[1]
    if not frame.dimen then
        return true
    end
    if self.entry.select_enabled == false or G_reader_settings:isFalse("flash_ui") then
        action()
        return true
    end
    frame.invert = true
    UIManager:widgetInvert(frame, frame.dimen.x, frame.dimen.y)
    UIManager:setDirty(nil, "fast", frame.dimen)
    UIManager:forceRePaint()
    UIManager:yieldToEPDC()
    frame.invert = false
    UIManager:widgetInvert(frame, frame.dimen.x, frame.dimen.y)
    UIManager:setDirty(nil, "ui", frame.dimen)
    action()
    UIManager:forceRePaint()
    return true
end

function CardItem:onTapSelect(_, ges)
    local pos = ges and ges.pos
    if self.button_zone and pos and pos.x >= self.dimen.x + self.dimen.w - self.button_zone then
        return self:flashThen(function()
            self.entry.button.callback()
        end)
    end
    return self:flashThen(function()
        self.menu:onMenuSelect(self.entry)
    end)
end

function CardItem:onHoldSelect()
    return self:flashThen(function()
        self.menu:onMenuHold(self.entry)
    end)
end

-- Thay Menu:updateItems: cùng trình tự, chỉ dựng CardItem thay cho MenuItem.
function CardList.updateItems(menu, select_number, no_recalculate_dimen)
    local old_dimen = menu.dimen and menu.dimen:copy()
    menu.layout = {}
    menu.item_group:clear()
    menu.page_info:resetLayout()
    menu.return_button:resetLayout()
    menu.content_group:resetLayout()
    menu:_recalculateDimen(no_recalculate_dimen)

    for position, index in ipairs(menu.page_items[menu.page] or {}) do
        local item = menu.item_table[index]
        item.idx = index
        if index == menu.itemnumber then
            select_number = position
        end
        local card = CardItem:new{ entry = item, menu = menu, show_parent = menu.show_parent }
        table.insert(menu.item_group, card)
        table.insert(menu.layout, { card })
    end

    menu:updatePageInfo(select_number)
    menu:mergeTitleBarIntoLayout()

    UIManager:setDirty(menu.show_parent, function()
        local refresh_dimen = old_dimen and old_dimen:combine(menu.dimen) or menu.dimen
        return "ui", refresh_dimen
    end)

    if menu.page_hook then
        menu:page_hook()
    end
end

CardList.CardItem = CardItem

return CardList
