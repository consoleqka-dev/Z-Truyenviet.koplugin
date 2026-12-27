-- Màn hình Kho truyện Drive: tìm bộ truyện trong danh mục đã lưu (không cần
-- mạng), xem các tập, đọc thẳng (xem drive_reader.lua) hoặc tải file về máy.
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")

local DownloadJob = require("truyenviet/download_job")
local DriveLibrary = require("truyenviet/drive_library")
local DriveProgress = require("truyenviet/drive_progress")
local DriveReader = require("truyenviet/drive_reader")
local DriveShelf = require("truyenviet/drive_shelf")
local FileDownloader = require("truyenviet/file_downloader")
local Storage = require("truyenviet/storage")
local Util = require("truyenviet/helpers")
local Windows = require("truyenviet/windows")

local MB = 1024 * 1024
-- Chừa lại sau khi tải để máy còn chỗ ghi tiến độ đọc và cache.
local SPARE_BYTES = 200 * MB
-- Máy chủ không tới được thì nghỉ một lúc, kẻo lật trang nào cũng khựng.
local COVER_RETRY_SECONDS = 60
-- Chờ màn hình vẽ xong rồi mới tải bìa; lật tiếp trong lúc đó thì bỏ lượt này.
local COVER_DELAY = 0.3
local cover_failed_at = 0

local DriveBrowser = {}

-- ui: các hàm giao diện của browser.lua { browser, showView, closeAndRun,
-- withLoading, runOnline, isOnline, FloatingProgress }.
local ui

local function message(text, on_close)
    UIManager:show(InfoMessage:new{
        title = "Truyện Việt",
        text = text,
        dismiss_callback = on_close,
    })
end

local function isReading()
    return require("apps/reader/readerui").instance ~= nil
end

local function jobKey(path)
    return "drive:" .. path
end

local function isDownloading(path)
    local status = DownloadJob.status()
    return status ~= nil and status.key == jobKey(path)
end

local function refreshView(view)
    if view and view.updateItems and not view._truyenviet_closed and not view._truyenviet_hidden then
        view:updateItems()
    end
end

local function openFile(browser, path)
    local extension = (path:match("%.([^%./]+)$") or ""):lower()
    if extension == "zip" or extension == "rar" then
        -- Trình đọc không mở được: chỉ báo đường dẫn, giữ nguyên danh sách.
        browser:openEbookFile(path)
        return
    end
    Windows.closeAll()
    UIManager:nextTick(function()
        browser:openEbookFile(path)
    end)
end

-- Dùng cho màn "Quản lý File Đã Tải" của browser.lua.
DriveBrowser.openFile = openFile

-- ============ Tải file ============

local function onDownloaded(view, path, file)
    local name = file.name
    refreshView(view)
    if isReading() then
        UIManager:show(Notification:new{ text = "Đã tải xong: " .. name })
        return
    end
    UIManager:show(ConfirmBox:new{
        text = "Đã tải xong: " .. name .. "\nMở đọc ngay?",
        ok_text = "Mở",
        cancel_text = "Để sau",
        ok_callback = function()
            if not DriveReader.open(view.drive_session, file) then
                openFile(ui.browser, path)
            end
        end,
    })
end

local function downloadBlocking(view, url, path, file)
    local result, err = ui.withLoading("Đang tải " .. file.name .. "...", function()
        return FileDownloader.download(url, path, file.size)
    end)
    if not result then
        message("Lỗi tải: " .. tostring(err))
        return
    end
    onDownloaded(view, path, file)
end

local function startDownload(view, url, path, file)
    if not DownloadJob.isAvailable() then
        downloadBlocking(view, url, path, file)
        return
    end
    -- Làm tròn như cỡ file hiện trong danh sách.
    local total = math.max(1, math.floor(file.size / MB + 0.5))
    local function progressLabel(done)
        return string.format("⤓ %s %d/%d MB", Util.shorten(file.name, 16), done, total)
    end
    local indicator = ui.FloatingProgress:new{ text = progressLabel(0) }
    local function syncIndicator(status)
        if not status or isReading() then
            indicator:hide()
            return
        end
        indicator:setText(progressLabel(status.done or 0))
        indicator:show()
    end

    local started = DownloadJob.start{
        key = jobKey(path),
        title = file.name,
        unit = "MB",
        total = total,
        progress_path = Storage:getDownloadProgressPath(),
        task = function(report)
            local reported
            local ok, err = FileDownloader.download(url, path, file.size, function(bytes)
                local done = math.floor(bytes / MB)
                if done ~= reported then
                    reported = done
                    report({ done = done, total = total })
                end
            end)
            return { ok = ok == true, err = err }
        end,
        on_poll = syncIndicator,
        on_done = function(ok, result, err)
            indicator:hide()
            if err == "exit" then
                return
            end
            if err == "cancelled" then
                refreshView(view)
                UIManager:show(Notification:new{ text = "Đã dừng tải, lần sau tải tiếp từ chỗ dở" })
                return
            end
            if not ok or type(result) ~= "table" or not result.ok then
                refreshView(view)
                local reason = ok and type(result) == "table" and result.err or err
                message("Lỗi tải " .. file.name .. ":\n" .. tostring(reason))
                return
            end
            onDownloaded(view, path, file)
        end,
    }
    if not started then
        if not ui.browser:showDownloadJobDialog() then
            downloadBlocking(view, url, path, file)
        end
        return
    end
    syncIndicator(DownloadJob.status())
    refreshView(view)
end

local function confirmDownload(view, server, series, file, path)
    if ui.browser:showDownloadJobDialog() then
        return
    end
    local partial = DriveLibrary.partialSize(path)
    local free = DriveLibrary.freeSpace()
    local needed = math.max(0, file.size - partial) + SPARE_BYTES
    if free and free < needed then
        message(string.format(
            "Không đủ chỗ trống: cần %s, máy còn %s.",
            DriveLibrary.formatSize(needed),
            DriveLibrary.formatSize(free)
        ))
        return
    end
    local text = file.name .. "\n\nDung lượng: " .. DriveLibrary.formatSize(file.size)
    if partial > 0 then
        text = text .. "\nĐã tải dở " .. DriveLibrary.formatSize(partial) .. ", sẽ tải tiếp."
    end
    local extension = (file.name:match("%.([^%.]+)$") or ""):lower()
    if extension == "zip" or extension == "rar" then
        text = text .. "\n\nLưu ý: file nén " .. extension:upper() .. " phải giải nén trước khi đọc."
    end
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = "Tải",
        cancel_text = "Hủy",
        ok_callback = function()
            NetworkMgr:runWhenOnline(function()
                startDownload(view, DriveLibrary.fileUrl(server, series.n, file.path), path, file)
            end)
        end,
    })
end

local function confirmDelete(view, file, path)
    if isDownloading(path) then
        ui.browser:showDownloadJobDialog()
        return
    end
    local downloaded = DriveLibrary.isDownloaded(view.drive_series, file)
    if not downloaded and DriveLibrary.partialSize(path) == 0 then
        return
    end
    UIManager:show(ConfirmBox:new{
        text = (downloaded and "Xóa file đã tải khỏi máy?\n\n" or "Xóa phần đang tải dở?\n\n") .. file.name,
        ok_text = "Xóa",
        cancel_text = "Hủy",
        ok_callback = function()
            DriveLibrary.removeLocal(path)
            refreshView(view)
        end,
    })
end

-- ============ Tủ truyện ============

local function notify(text)
    UIManager:show(Notification:new{ text = text })
end

-- Thêm hoặc bỏ một bộ khỏi Tủ truyện; không tải và không xóa file truyện.
local function toggleShelf(server, series)
    local favorite = DriveShelf.findFavorite(series)
    if favorite then
        local ok, err = Storage:removeFavorite(favorite)
        if not ok then
            message(tostring(err or "Không lưu được Tủ truyện."))
            return
        end
        notify("Đã bỏ khỏi Tủ truyện (file đã tải vẫn còn)")
        return
    end
    local story = DriveShelf.story(series)
    local ok, err = Storage:addFavorite(story, true)
    if not ok then
        message(tostring(err or "Không lưu được Tủ truyện."))
        return
    end
    if server and ui.isOnline() then
        DriveShelf.fetchCover(server, story)
    end
    notify("Đã thêm vào Tủ truyện")
end

local function shelfLabel(series)
    return DriveShelf.findFavorite(series) and "★ Bỏ khỏi Tủ truyện" or "☆ Thêm vào Tủ truyện"
end

local function confirmShelf(server, series)
    local favorite = DriveShelf.findFavorite(series)
    local title = DriveLibrary.splitName(series.n)
    UIManager:show(ConfirmBox:new{
        text = title .. (favorite and "\n\nBỏ khỏi Tủ truyện? File đã tải vẫn giữ trên máy."
            or "\n\nThêm vào Tủ truyện? Chỉ lưu bộ truyện, không tải file."),
        ok_text = favorite and "Bỏ" or "Thêm",
        cancel_text = "Hủy",
        ok_callback = function()
            toggleShelf(server, series)
        end,
    })
end

-- ============ Danh sách ============

local function fileStatus(session, file)
    local downloaded, path = DriveLibrary.isDownloaded(session.series.n, file)
    if not downloaded then
        if isDownloading(path) then
            return "⤓ đang tải"
        end
        local partial = DriveLibrary.partialSize(path)
        if partial > 0 then
            return string.format("tải dở %d%%", math.floor(partial * 100 / math.max(1, file.size)))
        end
    end
    local entry = DriveProgress.volume(session.url, file)
    local read = entry and (entry.done and "Đã đọc" or DriveProgress.pageText(entry))
    -- Cột phải hẹp: đã đọc thì chỉ ghi chỗ đọc, dung lượng xem ở menu nhấn giữ.
    if read then
        return downloaded and "✓ " .. read or read
    end
    return downloaded and "✓ Đã tải" or DriveLibrary.formatSize(file.size)
end

local function continueLabel(session, file)
    local text = "▶ Đọc tiếp: " .. Util.shorten((file.label:gsub("%.%w+$", "")), 32)
    local entry = DriveProgress.volume(session.url, file)
    local page = entry and not entry.done and DriveProgress.pageText(entry)
    return page and text .. ", trang " .. page or text
end

-- Mở đọc một tập. Bộ chưa có trong Tủ truyện thì hỏi thêm vào, mỗi bộ một lần;
-- chạm ra ngoài là chưa trả lời: không mở, lần sau hỏi lại.
local function readVolume(session, file, page)
    if DriveShelf.findFavorite(session.series) or DriveProgress.wasAsked(session.url) then
        DriveReader.open(session, file, page)
        return
    end
    DriveReader.prefetch(session, file, page)
    local dialog
    local function answer(add)
        UIManager:close(dialog)
        if add then
            local ok, err = Storage:addFavorite(DriveShelf.story(session.series), true)
            if not ok then
                message(tostring(err or "Không lưu được Tủ truyện."))
                return
            end
        end
        DriveProgress.markAsked(session.url)
        DriveReader.open(session, file, page)
    end
    dialog = ButtonDialog:new{
        title = "Thêm bộ này vào Tủ truyện?\n\n" .. DriveLibrary.splitName(session.series.n),
        buttons = {
            { { text = "Thêm và đọc", callback = function() answer(true) end } },
            { { text = "Chỉ đọc", callback = function() answer(false) end } },
        },
    }
    UIManager:show(dialog)
end

-- Giữ một tập: tải cả tập, xóa file trên máy, đọc lại từ đầu.
local function showFileActions(view, session, file)
    local downloaded, path = DriveLibrary.isDownloaded(session.series.n, file)
    if isDownloading(path) then
        ui.browser:showDownloadJobDialog()
        return
    end
    local dialog
    local buttons = {}
    local function add(text, callback)
        buttons[#buttons + 1] = { {
            text = text,
            callback = function()
                UIManager:close(dialog)
                callback()
            end,
        } }
    end
    local partial = DriveLibrary.partialSize(path) > 0
    if not downloaded then
        add(partial and "Tải tiếp cả tập về máy" or "Tải cả tập về máy", function()
            confirmDownload(view, session.server, session.series, file, path)
        end)
    end
    if DriveReader.canOpen(session, file) and DriveProgress.volume(session.url, file) then
        add("Đọc lại từ đầu", function()
            readVolume(session, file, 1)
        end)
    end
    if downloaded or partial then
        add(downloaded and "Xóa file đã tải" or "Xóa phần tải dở", function()
            confirmDelete(view, file, path)
        end)
    end
    dialog = ButtonDialog:new{
        title = file.label .. "\n" .. DriveLibrary.formatSize(file.size),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

-- Mở lại một danh sách ở đúng trang đang xem.
local function restorePage(view, page)
    if page and page > 1 and view.onGotoPage then
        view:onGotoPage(page)
    end
    return view
end

-- on_return: chạy khi đóng danh sách này. back: mở lại màn hình đang nằm bên
-- dưới, chỉ cần khi quay về từ sách (mở sách đóng mọi danh sách).
function DriveBrowser.showSeries(server, series, on_return, back, page)
    local view
    local session = DriveReader.session(server, series, function()
        DriveBrowser.showSeries(server, series, on_return or back, nil, view.page)
    end)
    local items = {}
    local shelf_item = { text = shelfLabel(series) }
    shelf_item.callback = function()
        toggleShelf(server, series)
        shelf_item.text = shelfLabel(series)
        refreshView(view)
    end
    items[1] = shelf_item
    local continue_file = DriveReader.continueFile(session)
    if continue_file then
        table.insert(items, 1, {
            text = continueLabel(session, continue_file),
            callback = function()
                if not DriveReader.open(session, continue_file) then
                    confirmDownload(view, server, series, continue_file,
                        DriveLibrary.localPath(series.n, continue_file))
                end
            end,
        })
    end
    local current_dir = ""
    for _, file in ipairs(session.files) do
        if file.dir ~= current_dir then
            current_dir = file.dir
            if current_dir ~= "" then
                items[#items + 1] = { text = "▸ " .. current_dir, dim = true, select_enabled = false }
            end
        end
        local entry = file
        items[#items + 1] = {
            text = entry.label,
            mandatory_func = function()
                return fileStatus(session, entry)
            end,
            callback = function()
                local downloaded, path = DriveLibrary.isDownloaded(series.n, entry)
                if isDownloading(path) then
                    ui.browser:showDownloadJobDialog()
                elseif DriveReader.canOpen(session, entry) then
                    readVolume(session, entry)
                elseif downloaded then
                    openFile(ui.browser, path)
                else
                    confirmDownload(view, server, series, entry, path)
                end
            end,
            hold_callback = function()
                showFileActions(view, session, entry)
            end,
        }
    end
    local title = DriveLibrary.splitName(series.n)
    view = ui.showCardView(string.format("%s (%d file)", Util.shorten(title, 28), #session.files), items, on_return)
    view.drive_series = series.n
    view.drive_session = session
    return restorePage(view, page)
end

-- Tải bìa còn thiếu cho các thẻ của trang đang xem rồi vẽ lại. Không hỏi bật
-- Wi-Fi: không có mạng thì chỉ hiện bìa đã lưu.
local function watchCovers(server, view)
    local tried = {}
    view.page_hook = function()
        if not server or os.time() - cover_failed_at < COVER_RETRY_SECONDS or not ui.isOnline() then
            return
        end
        local page = view.page
        local visible = {}
        for _, index in ipairs(view.page_items[page] or {}) do
            visible[#visible + 1] = view.item_table[index].series
        end
        UIManager:scheduleIn(COVER_DELAY, function()
            if view._truyenviet_closed or view._truyenviet_hidden or view.page ~= page then
                return
            end
            local missing = DriveShelf.missingCovers(visible, tried)
            if #missing == 0 then
                return
            end
            if DriveShelf.fetchSeriesCovers(server, missing) > 0 then
                refreshView(view)
            else
                cover_failed_at = os.time()
            end
        end)
    end
    view:page_hook()
    return view
end

-- back: mở lại danh sách chứa thẻ này.
local function seriesItem(server, series, back)
    local title, detail = DriveLibrary.splitName(series.n)
    local count = string.format("%d file", #(series.f or {}))
    return {
        text = title,
        detail = detail,
        mandatory = DriveLibrary.isComplete(series.n) and "Full · " .. count or count,
        series = series,
        thumb = true,
        cover = function()
            return DriveShelf.cachedCover(series)
        end,
        callback = function()
            DriveBrowser.showSeries(server, series, nil, back)
        end,
        hold_callback = function()
            confirmShelf(server, series)
        end,
    }
end

-- Mở một bộ từ Tủ truyện, thẳng vào danh sách tập. shelf_view là màn Tủ
-- truyện (đóng khi mở được bộ), on_return mở lại nó.
function DriveBrowser.openShelfStory(context, story, shelf_view, on_return)
    ui = context
    Storage:initialize()
    local server = DriveLibrary.getServer()
    if not server then
        message("Chưa có địa chỉ máy chủ kho truyện. Mở Kho truyện Drive để đặt.")
        return
    end
    local function find()
        local index = DriveLibrary.loadIndex()
        return index and DriveShelf.findSeries(index, story), index
    end
    local function open()
        local series, index = find()
        if not series then
            return false
        end
        DriveShelf.sync(index, { story })
        local favorite = DriveShelf.findFavorite(series)
        if favorite then
            Storage:addFavorite(favorite, true)
        end
        ui.closeAndRun(shelf_view, function()
            DriveBrowser.showSeries(server, series, on_return)
        end)
        return true
    end
    -- Danh mục còn mới, hoặc đang không có mạng: mở ngay, không hỏi bật Wi-Fi.
    if find() and (not DriveLibrary.isIndexStale() or not ui.isOnline()) then
        open()
        return
    end
    ui.runOnline(function()
        local ok, err = ui.withLoading("Đang tải danh mục kho truyện...", function()
            return DriveLibrary.refreshIndex(server)
        end)
        if not open() then
            message(ok and "Không còn thấy bộ này trong kho (có thể đã bị xóa trên Drive)."
                or "Không tải được danh mục kho truyện.\n\n" .. tostring(err))
        end
    end)
end

function DriveBrowser.showSearchDialog(server, index, query, back)
    local dialog
    dialog = InputDialog:new{
        title = "Tìm trong kho truyện Drive",
        input = query or "",
        input_hint = "Tên truyện (không cần dấu)",
        buttons = {
            {
                {
                    text = "Đóng",
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = "Tìm",
                    is_enter_default = true,
                    callback = function()
                        local text = dialog:getInputText()
                        if DriveLibrary.fold(text) == "" then
                            return
                        end
                        ui.closeAndRun(dialog, function()
                            DriveBrowser.showResults(server, index, text, nil, back)
                        end)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function DriveBrowser.showResults(server, index, query, on_return, back, page)
    local results = DriveLibrary.search(index, query)
    if #results == 0 then
        message("Không có bộ nào khớp \"" .. query .. "\".", function()
            UIManager:nextTick(function()
                DriveBrowser.showSearchDialog(server, index, query, back)
            end)
        end)
        return
    end
    local view
    local function reopen()
        DriveBrowser.showResults(server, index, query, on_return or back, nil, view.page)
    end
    local items = {}
    for _, series in ipairs(results) do
        items[#items + 1] = seriesItem(server, series, reopen)
    end
    view = ui.showCardView(string.format("Drive: %s (%d bộ)", query, #results), items, on_return)
    return watchCovers(server, restorePage(view, page))
end

function DriveBrowser.showComplete(server, complete, on_return, back, page)
    local view
    local function reopen()
        DriveBrowser.showComplete(server, complete, on_return or back, nil, view.page)
    end
    local items = {}
    for _, series in ipairs(complete) do
        items[#items + 1] = seriesItem(server, series, reopen)
    end
    view = ui.showCardView(string.format("Drive: đã full (%d bộ)", #complete), items, on_return)
    return watchCovers(server, restorePage(view, page))
end

-- ============ Trang chính ============

local showHome
local updateIndex

local function promptServer(on_saved, on_cancel)
    local dialog
    dialog = InputDialog:new{
        title = "Địa chỉ máy chủ Kho truyện Drive",
        input = DriveLibrary.getServer() or "",
        input_hint = "http://địa-chỉ:cổng",
        buttons = {
            {
                {
                    text = "Hủy",
                    id = "close",
                    callback = function()
                        ui.closeAndRun(dialog, on_cancel)
                    end,
                },
                {
                    text = "Lưu",
                    is_enter_default = true,
                    callback = function()
                        local server = DriveLibrary.normalizeServer(dialog:getInputText())
                        if not server then
                            message("Địa chỉ không hợp lệ.")
                            return
                        end
                        Storage:setDriveServer(server)
                        ui.closeAndRun(dialog, function()
                            on_saved(server)
                        end)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Tải danh mục mới rồi mở trang chính; lỗi thì dùng danh mục cũ nếu có.
updateIndex = function(server, on_return)
    ui.runOnline(function()
        local ok, err = ui.withLoading("Đang tải danh mục kho truyện...", function()
            return DriveLibrary.refreshIndex(server)
        end)
        local index = DriveLibrary.loadIndex()
        if index then
            showHome(server, index, on_return)
            if not ok then
                message("Không cập nhật được danh mục, đang dùng bản đã lưu.\n\n" .. tostring(err))
            end
            return
        end
        UIManager:show(ConfirmBox:new{
            text = "Không tải được danh mục kho truyện.\n\n" .. tostring(err),
            ok_text = "Đổi địa chỉ",
            cancel_text = "Đóng",
            ok_callback = function()
                promptServer(function(new_server)
                    updateIndex(new_server, on_return)
                end, on_return)
            end,
            cancel_callback = on_return,
        })
    end)
end

showHome = function(server, index, on_return, page)
    local view
    local function reopen()
        showHome(server, index, on_return, view.page)
    end
    local complete = {}
    for _, series in ipairs(index.series) do
        if DriveLibrary.isComplete(series.n) then
            complete[#complete + 1] = series
        end
    end
    local items = {
        {
            text = "⌕ Tìm truyện...",
            callback = function()
                DriveBrowser.showSearchDialog(server, index, nil, reopen)
            end,
        },
        {
            text = "✓ Bộ đã full",
            mandatory = string.format("%d bộ", #complete),
            callback = function()
                DriveBrowser.showComplete(server, complete, nil, reopen)
            end,
        },
        {
            text = "↻ Cập nhật danh mục",
            mandatory = tonumber(index.generated) and os.date("%d/%m %H:%M", index.generated) or nil,
            callback = function()
                ui.closeAndRun(view, function()
                    updateIndex(server, on_return)
                end)
            end,
        },
        {
            text = "⚙ Địa chỉ máy chủ",
            callback = function()
                promptServer(function(new_server)
                    ui.closeAndRun(view, function()
                        updateIndex(new_server, on_return)
                    end)
                end)
            end,
        },
    }
    for _, series in ipairs(index.series) do
        items[#items + 1] = seriesItem(server, series, reopen)
    end
    view = ui.showCardView(string.format("Kho truyện Drive (%d bộ)", #index.series), items, on_return)
    return watchCovers(server, restorePage(view, page))
end

function DriveBrowser.show(context, on_return)
    ui = context
    Storage:initialize()
    local server = DriveLibrary.getServer()
    if not server then
        promptServer(function(new_server)
            updateIndex(new_server, on_return)
        end, on_return)
        return
    end
    local index = DriveLibrary.loadIndex()
    -- Có bản lưu còn mới, hoặc đang không có mạng: mở ngay, không hỏi bật Wi-Fi.
    if index and (not DriveLibrary.isIndexStale() or not ui.isOnline()) then
        showHome(server, index, on_return)
        return
    end
    updateIndex(server, on_return)
end

return DriveBrowser
