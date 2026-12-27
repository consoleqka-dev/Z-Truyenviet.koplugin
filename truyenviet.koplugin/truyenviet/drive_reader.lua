-- Đọc một tập trên Kho Drive: mở phần chứa trang cần đọc, tải sẵn phần sau, tự
-- chuyển phần và chuyển tập, lưu vị trí theo trang của cả tập. Tập đã tải về
-- máy thì mở file trên máy và dùng chung vị trí đó.
local ConfirmBox = require("ui/widget/confirmbox")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

local ChapterPosition = require("truyenviet/chapter_position")
local Debug = require("truyenviet/debugger")
local DriveLibrary = require("truyenviet/drive_library")
local DriveProgress = require("truyenviet/drive_progress")
local DriveShelf = require("truyenviet/drive_shelf")
local DriveStream = require("truyenviet/drive_stream")
local Storage = require("truyenviet/storage")
local Util = require("truyenviet/helpers")
local Windows = require("truyenviet/windows")

local DriveReader = {
    -- Chờ màn hình vẽ xong trang đầu rồi mới dọn phần cũ và tải sẵn.
    settle_delay = 2,
    -- Tải sẵn bị lỗi thì lật trang sau ngần này giây mới thử lại.
    prefetch_retry = 30,
}

-- Bộ đang đọc: { server, series, url, files, reopen, from_plugin }.
local current
-- Tăng mỗi khi người dùng mở tập khác, bỏ chờ hay đóng sách: kết quả tải của
-- lần trước không được bật sách lên nữa.
local intent = 0
local prefetch_failed_at = 0

local function context()
    return require("truyenviet/browser"):driveContext()
end

local function message(text)
    UIManager:show(InfoMessage:new{ title = "Truyện Việt", text = text })
end

local function readerInstance()
    return require("apps/reader/readerui").instance
end

-- reopen: mở lại danh sách đang đứng khi đóng sách (nil: về KOReader).
function DriveReader.session(server, series, reopen)
    return {
        server = server,
        series = series,
        url = DriveShelf.seriesUrl(series),
        files = DriveLibrary.labelFiles(DriveLibrary.listFiles(series)),
        reopen = reopen,
        from_plugin = true,
    }
end

local function fileById(session, id)
    for index, file in ipairs(session.files) do
        if file.id == id then
            return file, index
        end
    end
    return nil
end

local function nextFile(session, file)
    local _, index = fileById(session, file.id)
    return index and session.files[index + 1] or nil
end

local function isArchive(file)
    local extension = (file.name:match("%.([^%.]+)$") or ""):lower()
    return extension == "zip" or extension == "rar"
end

-- Bản đã tải mà KOReader mở được.
local function localCopy(session, file)
    local downloaded, path = DriveLibrary.isDownloaded(session.series.n, file)
    return downloaded and not isArchive(file) and path or nil
end

-- Mở được mà không phải tải cả tập.
function DriveReader.canOpen(session, file)
    return localCopy(session, file) ~= nil or DriveStream.supports(file)
end

local function rememberView(ui, session)
    local settings = ui and ui.doc_settings
    if settings and type(settings.data) == "table" then
        DriveProgress.record(session.url, true).view = DriveStream.viewSettings(settings.data)
    end
end

local function openBook(session, path)
    current = session
    Windows.closeAll()
    UIManager:nextTick(function()
        require("truyenviet/reader"):openDriveBook(path, session.reopen)
    end)
end

local function openPart(session, path, page, pages)
    local id, first = DriveStream.parsePath(path)
    local reader = readerInstance()
    if reader and reader.document and DriveStream.parsePath(reader.document.file) then
        -- Chỉ khi đang đọc cùng bộ: mỗi bộ giữ cách xem riêng.
        if DriveProgress.findFile((DriveStream.parsePath(reader.document.file))) == session.url then
            reader:saveSettings()
            rememberView(reader, session)
        end
    end
    page = math.min(page, pages)
    Debug.write(string.format("[Drive] Mở %s trang %d/%d", id, page, pages))
    DriveStream.seed(path, page - first + 1, DriveProgress.record(session.url, true).view)
    openBook(session, path)
end

local openPage

local function askNetwork(session, file, page)
    if not readerInstance() then
        context().runOnline(function()
            openPage(session, file, page, true)
        end)
        return
    end
    UIManager:show(ConfirmBox:new{
        text = "Phần tiếp theo chưa tải về và máy đang không có mạng.\n\nVị trí đọc đã được lưu.",
        ok_text = "Bật mạng",
        cancel_text = "Đóng",
        ok_callback = function()
            context().runOnline(function()
                openPage(session, file, page, true)
            end)
        end,
    })
end

-- Mở một trang (tính theo cả tập): phần đã có trên máy thì mở ngay.
openPage = function(session, file, page, network_checked)
    intent = intent + 1
    local mine = intent
    local entry = DriveProgress.volume(session.url, file, true)
    local path = DriveStream.findPart(file.id, DriveStream.partOf(page))
    if path and entry.pages then
        openPart(session, path, page, entry.pages)
        return
    end
    if not network_checked and not context().isOnline() then
        askNetwork(session, file, page)
        return
    end
    local finished = false
    local box
    box = InfoMessage:new{
        text = "Đang lấy trang, có thể mất khoảng 10 giây…\n\nChạm để bỏ.",
        dismiss_callback = function()
            if not finished and mine == intent then
                intent = intent + 1
            end
        end,
    }
    UIManager:show(box)
    DriveStream.fetch(session.server, file, page, entry.pages, function(result, err)
        finished = true
        UIManager:close(box)
        if result then
            entry.pages = result.pages
        end
        if mine ~= intent then
            return
        end
        if result then
            openPart(session, result.path, page, result.pages)
        elseif err ~= "cancelled" then
            Debug.write("[Drive] Lỗi lấy trang: " .. tostring(err))
            message("Không lấy được trang.\n\n" .. tostring(err)
                .. "\n\nCó thể giữ vào tập trong danh sách để tải cả tập về máy.")
        end
    end)
end

-- Mở một tập ở chỗ đọc dở (hoặc page). Trả về false nếu tập này phải tải cả
-- file về trước.
function DriveReader.open(session, file, page)
    if not DriveReader.canOpen(session, file) then
        return false
    end
    local entry = DriveProgress.volume(session.url, file, true)
    if page then
        entry.done = nil
        entry.page = page
    else
        page = DriveProgress.startPage(session.url, file)
        -- Chưa đọc lần nào thì để trống: bản đã tải mở ở chỗ KOReader nhớ.
        entry.page = entry.page and page
    end
    local path = localCopy(session, file)
    if path then
        intent = intent + 1
        openBook(session, path)
    else
        openPage(session, file, page)
    end
    return true
end

-- Tải nền phần chứa trang đọc dở của một tập; không hỏi mạng, không báo lỗi.
function DriveReader.prefetch(session, file, page)
    if not DriveStream.supports(file) or localCopy(session, file) then
        return
    end
    page = page or DriveProgress.startPage(session.url, file)
    local entry = DriveProgress.volume(session.url, file)
    local pages = entry and entry.pages
    if (pages and DriveStream.findPart(file.id, DriveStream.partOf(page)))
        or DriveStream.isFetching(nil)
        or os.time() - prefetch_failed_at < DriveReader.prefetch_retry
        or not context().isOnline() then
        return
    end
    DriveStream.fetch(session.server, file, page, pages, function(result, err)
        if result then
            DriveProgress.volume(session.url, file, true).pages = result.pages
        elseif err ~= "cancelled" then
            prefetch_failed_at = os.time()
            Debug.write("[Drive] Tải sẵn lỗi: " .. tostring(err))
        end
    end)
end

-- Bộ trong danh mục đã lưu, theo url lưu trong vị trí đọc hay Tủ truyện.
local function sessionFor(story, reopen)
    local server = DriveLibrary.getServer()
    local index = server and DriveLibrary.loadIndex()
    local series = index and DriveShelf.findSeries(index, story)
    return series and DriveReader.session(server, series, reopen) or nil
end

-- Tập nên đọc tiếp: tập đọc gần nhất, hoặc tập sau nếu tập đó đã xong.
function DriveReader.continueFile(session)
    local file = fileById(session, DriveProgress.lastFile(session.url))
    local entry = file and DriveProgress.volume(session.url, file)
    if entry and entry.done then
        file = nextFile(session, file)
    end
    return file
end

-- "Đọc tiếp" một bộ trong Tủ truyện hay Lịch sử đọc. Trả về false khi không
-- xác định được tập (nơi gọi mở danh sách tập thay thế).
function DriveReader.continueStory(story, reopen)
    Storage:initialize()
    local session = sessionFor(story, reopen)
    if not session then
        return false
    end
    local file = DriveReader.continueFile(session)
    return file ~= nil and DriveReader.open(session, file)
end

-- ============ Theo dõi sách đang mở ============

-- Bộ và tập của một file đang mở.
local function identify(path)
    local id, first = DriveStream.parsePath(path)
    if id then
        local file = current and fileById(current, id)
        if file then
            return current, file, first
        end
        local url = DriveProgress.findFile(id)
        local session = url and sessionFor({ url = url })
        file = session and fileById(session, id)
        return file and session, file, first
    end
    local folder = path:match("/" .. DriveLibrary.source_id .. "/([^/]+)/[^/]+$")
    if not folder then
        return nil
    end
    local function match(session)
        if DriveLibrary.localDir(session.series.n):match("([^/]+)$") ~= folder then
            return nil
        end
        for _, file in ipairs(session.files) do
            if file.id and ChapterPosition.samePath(DriveLibrary.localPath(session.series.n, file), path) then
                return file
            end
        end
    end
    local file = current and match(current)
    if file then
        return current, file
    end
    local index = DriveLibrary.loadIndex()
    for _, series in ipairs(index and index.series or {}) do
        if DriveLibrary.localDir(series.n):match("([^/]+)$") == folder then
            local session = DriveReader.session(DriveLibrary.getServer(), series)
            session.from_plugin = false
            file = match(session)
            if file then
                return session, file
            end
        end
    end
    return nil
end

local function saveHistory(session, file)
    local story = DriveShelf.story(session.series)
    local chapter = {
        title = (file.label:gsub("%.%w+$", "")),
        url = "drive-file://" .. file.id,
    }
    local latest = Storage:getHistory()[1]
    if latest and latest.story.url == story.url and latest.chapter.url == chapter.url then
        return
    end
    Storage:saveHistory(story, chapter)
end

local function openNextVolume(session, file)
    local following = nextFile(session, file)
    if not following then
        message("Đã đọc hết các tập hiện có của bộ này.")
        return
    end
    if not DriveReader.open(session, following) then
        message("Tập tiếp theo (" .. following.label .. ") không đọc thẳng được.\n\n"
            .. "Hãy tải tập này về máy từ danh sách tập.")
    end
end

-- Đang ở đỉnh trang 1 của phần đang mở.
local function atTop(ui)
    local view = ui.view
    if ui:getCurrentPage() ~= 1 then
        return false
    end
    if view.page_scroll then
        local state = view.page_states and view.page_states[1]
        return state == nil or (state.page == 1 and state.visible_area.y <= state.page_area.y)
    end
    return not view.visible_area or not view.page_area or view.visible_area.y <= view.page_area.y
end

-- Trả về các hàm reader.lua gọi khi đọc file này, nil nếu không phải tập của Kho.
function DriveReader.watch(ui, path)
    Storage:initialize()
    local session, file, first = identify(path)
    if not session then
        return nil
    end
    local streaming = first ~= nil
    local offset = streaming and first - 1 or 0
    local label = Util.shorten((file.label:gsub("%.%w+$", "")), 24)
    local ready, closed, dirty = false, false, false
    local page, pages
    local watcher = {}

    local function prefetchNext()
        if not pages or not page then
            return
        end
        if streaming then
            local last = select(2, DriveStream.range(DriveStream.partOf(first), pages))
            if last < pages then
                DriveReader.prefetch(session, file, last + 1)
                return
            end
        elseif not session.from_plugin or page < pages - DriveStream.size then
            return
        end
        local following = nextFile(session, file)
        if following then
            DriveReader.prefetch(session, following)
        end
    end

    local function cleanup()
        local part = DriveStream.partOf(first)
        local following = nextFile(session, file)
        local following_part = following and DriveStream.partOf(DriveProgress.startPage(session.url, following))
        DriveStream.cleanup(function(id, number)
            return (id == file.id and math.abs(number - part) <= 1)
                or (following ~= nil and id == following.id and number == following_part)
        end, path)
    end

    function watcher.onPage(number)
        if not ready or closed or type(number) ~= "number" then
            return
        end
        page = number + offset
        DriveProgress.setPage(session.url, file, page, pages)
        dirty = true
        prefetchNext()
    end

    function watcher.onReady()
        local entry = DriveProgress.volume(session.url, file, true)
        local number = ui:getCurrentPage()
        if streaming then
            pages = entry.pages or offset + ui.document:getPageCount()
        else
            pages = ui.document:getPageCount()
            -- Trang của file chữ đổi theo cỡ chữ: để KOReader tự nhớ chỗ.
            if DriveStream.supports(file) and entry.page and entry.page ~= number and entry.page <= pages then
                ui:handleEvent(Event:new("GotoPage", entry.page))
                number = entry.page
            end
        end
        ready = true
        page = number + offset
        DriveProgress.setPage(session.url, file, page, pages)
        saveHistory(session, file)
        DriveProgress.flush()
        ui:handleEvent(Event:new("RefreshAdditionalContent"))
        if streaming and ui.paging then
            local original = ui.paging.onGotoViewRel
            ui.paging.onGotoViewRel = function(paging, diff, no_page_turn)
                if type(diff) == "number" and diff < 0 and no_page_turn ~= true and first > 1 and atTop(ui) then
                    openPage(session, file, first - 1)
                    return true
                end
                return original(paging, diff, no_page_turn)
            end
        end
        UIManager:scheduleIn(DriveReader.settle_delay, function()
            if closed then
                return
            end
            if streaming then
                cleanup()
            end
            prefetchNext()
        end)
    end

    function watcher.onSave()
        if dirty then
            dirty = false
            DriveProgress.flush()
        end
    end

    function watcher.onEnd()
        if not ready then
            return false
        end
        if streaming then
            local last = select(2, DriveStream.range(DriveStream.partOf(first), pages))
            if last < pages then
                openPage(session, file, last + 1)
                return true
            end
        end
        DriveProgress.markDone(session.url, file)
        DriveProgress.flush()
        if not streaming and not session.from_plugin then
            return false
        end
        openNextVolume(session, file)
        return true
    end

    function watcher.onClose()
        if closed then
            return
        end
        closed = true
        intent = intent + 1
        if streaming then
            rememberView(ui, session)
        end
        if ready then
            DriveProgress.flush()
        end
    end

    function watcher.footerText()
        if not page then
            return label
        end
        -- Chân trang nhận trang mới và vẽ lại trước khi onPage chạy.
        local footer = ui.view and ui.view.footer
        local number = footer and tonumber(footer.pageno)
        return string.format("trang %d/%d · %s", number and number + offset or page, pages, label)
    end

    if type(ui.registerPostReaderReadyCallback) == "function" then
        ui:registerPostReaderReadyCallback(function()
            local ok, err = pcall(watcher.onReady)
            if not ok then
                Debug.write("[Drive] Lỗi theo dõi vị trí đọc: " .. tostring(err))
            end
        end)
    end
    return watcher
end

return DriveReader
