local Debug = require("truyenviet/debugger")
local UIManager = require("ui/uimanager")
local Util = require("truyenviet/helpers")
local ffiutil = require("ffi/util")

local has_buffer, buffer = pcall(require, "string.buffer")
local has_android, android = pcall(require, "android")

-- Trên Boox, CPU ngủ vài giây sau lần chạm cuối nên tải nền chậm hẳn khi
-- không cắm sạc. Chỉ giữ màn hình sáng trong lúc tải, xong thì trả lại thời
-- gian tắt màn hình người dùng chọn: để "Keep screen on" cả ngày rất hao pin.
-- Giá trị là AKEEP_SCREEN_ON_ENABLED / AKEEP_SCREEN_ON_DISABLED của launcher.
local KEEP_SCREEN_ON = -1
local SYSTEM_TIMEOUT = 0

local function userScreenTimeout()
    return G_reader_settings and G_reader_settings:readSetting("android_screen_timeout")
end

local function canManageScreen()
    if not has_android or type(android) ~= "table" or type(android.timeout) ~= "table" then
        return false
    end
    -- Máy cần wakelock thì KOReader đã luôn giữ màn hình sáng.
    if android.needsWakelocks and android.needsWakelocks() then
        return false
    end
    return true
end

local function holdScreenOn()
    if not canManageScreen() or userScreenTimeout() == KEEP_SCREEN_ON then
        return false
    end
    local ok, err = pcall(android.timeout.set, KEEP_SCREEN_ON)
    if not ok then
        Debug.write("[Tải nền] Không giữ được màn hình sáng: " .. tostring(err))
    end
    return ok
end

-- Giống cách KOReader áp dụng thời gian tắt màn hình lúc khởi động.
local function releaseScreen()
    local timeout = userScreenTimeout()
    if timeout == KEEP_SCREEN_ON then
        return
    end
    if type(timeout) ~= "number" or timeout <= SYSTEM_TIMEOUT
        or not (android.settings and android.settings.hasPermission("settings"))
    then
        timeout = SYSTEM_TIMEOUT
    end
    local ok, err = pcall(android.timeout.set, timeout)
    if not ok then
        Debug.write("[Tải nền] Không trả lại được thời gian tắt màn hình: " .. tostring(err))
    end
end

-- Cho việc dài khác (gộp file): giữ màn hình sáng, trả về hàm nhả.
local function keepScreenOn()
    local held = holdScreenOn()
    return function(job_holds_screen)
        if held and not job_holds_screen then
            releaseScreen()
        end
        held = false
    end
end

-- Tải chương trong tiến trình con (fork) để giao diện chính không bị chặn,
-- kể cả khi đang đọc truyện khác. Tiến trình con ghi tiến độ ra một file nhỏ
-- (ghi file tạm rồi rename), kết quả cuối gửi qua pipe; tiến trình chính
-- thăm dò mỗi giây. Mỗi lúc chỉ một việc. Tiến trình con không được đụng UI,
-- settings hay coroutine của tiến trình chính.
local DownloadJob = {
    poll_interval = 1,
    collect_interval = 1,
    -- Không có tiến độ mới quá lâu thì coi như treo (một chương truyện tranh
    -- tối đa 300 s cộng thời gian lấy trang).
    stall_timeout = 600,
}

local active
local subscribers = {}

function DownloadJob.keepScreenOn()
    local release = keepScreenOn()
    return function()
        -- Đang tải nền thì để lượt tải tự nhả màn hình.
        release(active ~= nil and active.holds_screen)
    end
end

local function notify(status)
    for _, callback in ipairs(subscribers) do
        local ok, err = pcall(callback, status)
        if not ok then
            Debug.write("[Tải nền] Lỗi khi báo tiến độ: " .. tostring(err))
        end
    end
end

-- Thu dọn tiến trình con đã bị bỏ (đọc nốt pipe để nó thoát được).
local function collectLater(pid, fd)
    local function collect()
        if ffiutil.isSubProcessDone(pid) then
            if fd then
                ffiutil.readAllFromFD(fd)
            end
            return
        end
        if fd and ffiutil.getNonBlockingReadSize(fd) ~= 0 then
            ffiutil.readAllFromFD(fd)
            fd = nil
        end
        UIManager:scheduleIn(DownloadJob.collect_interval, collect)
    end
    UIManager:scheduleIn(DownloadJob.collect_interval, collect)
end

local function writeProgress(path, status)
    local temp_path = path .. ".tmp"
    local file = io.open(temp_path, "wb")
    if not file then
        return
    end
    file:write(string.format(
        "%d %d %d %d %d",
        status.done or 0,
        status.total or 0,
        status.downloaded or 0,
        status.failed or 0,
        status.resting_until or 0
    ))
    file:close()
    os.rename(temp_path, path)
end

local function readProgress(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local content = file:read("*a")
    file:close()
    local done, total, downloaded, failed, resting_until =
        tostring(content):match("^(%d+) (%d+) (%d+) (%d+) ?(%d*)")
    if not done then
        return nil
    end
    return {
        done = tonumber(done),
        total = tonumber(total),
        downloaded = tonumber(downloaded),
        failed = tonumber(failed),
        resting_until = tonumber(resting_until) or 0,
    }
end

local function decode(content)
    if not content or content == "" then
        return false, nil, "Tiến trình tải nền dừng mà không trả kết quả"
    end
    local ok, payload = pcall(buffer.decode, content)
    if not ok or type(payload) ~= "table" then
        return false, nil, "Kết quả tải nền hỏng"
    end
    return payload.ok == true, payload.result, payload.err
end

local function finish(job, ok, result, err)
    if job.finished then
        return
    end
    job.finished = true
    if active == job then
        active = nil
    end
    UIManager:unschedule(job.poll)
    if job.holds_screen then
        job.holds_screen = false
        releaseScreen()
    end
    os.remove(job.progress_path)
    os.remove(job.progress_path .. ".tmp")
    notify(nil)
    if job.on_done then
        UIManager:nextTick(function()
            job.on_done(ok, result, err)
        end)
    end
end

local function abort(job, reason)
    if job.finished then
        return
    end
    Debug.write("[Tải nền] Dừng việc " .. tostring(job.key) .. ": " .. tostring(reason))
    ffiutil.terminateSubProcess(job.pid)
    collectLater(job.pid, job.fd)
    job.fd = nil
    -- Dọn ngay, không chờ nextTick: khi Exit, KOReader có thể thoát trước.
    if job.cleanup then
        local ok, err = pcall(job.cleanup)
        if not ok then
            Debug.write("[Tải nền] Lỗi khi dọn file dở: " .. tostring(err))
        end
    end
    finish(job, false, nil, reason)
end

function DownloadJob.isAvailable()
    return has_buffer == true and type(ffiutil.runInSubProcess) == "function"
end

function DownloadJob.isRunning()
    return active ~= nil
end

-- { key, title, unit, done, total, downloaded, failed, resting_until, pausable }
-- hoặc nil khi không có việc. unit là đơn vị của done/total (vd. "MB" khi tải
-- một file lớn); nil là chương. resting_until là giờ hết tạm nghỉ, 0 khi đang tải.
function DownloadJob.status()
    if not active then
        return nil
    end
    return {
        key = active.key,
        title = active.title,
        unit = active.unit,
        done = active.progress.done,
        total = active.progress.total,
        downloaded = active.progress.downloaded,
        failed = active.progress.failed,
        resting_until = active.progress.resting_until,
        pausable = active.pausable,
    }
end

-- Phần thêm sau "x/y" ở ô tiến độ và thanh trạng thái; rỗng khi mọi thứ bình thường.
function DownloadJob.stateText(status)
    local text = ""
    if status and (status.failed or 0) > 0 then
        text = text .. string.format(" · lỗi %d", status.failed)
    end
    if status and (status.resting_until or 0) > 0 then
        text = text .. " · đang tạm nghỉ"
    end
    return text
end

function DownloadJob.progressText()
    if not active then
        return nil
    end
    local unit = active.unit and (" " .. active.unit) or ""
    return string.format("⤓ %d/%d%s%s", active.progress.done, active.progress.total, unit,
        DownloadJob.stateText(active.progress))
end

-- callback(status) khi tiến độ đổi; callback(nil) khi việc kết thúc.
function DownloadJob.subscribe(callback)
    DownloadJob.unsubscribe(callback)
    table.insert(subscribers, callback)
end

function DownloadJob.unsubscribe(callback)
    for index = #subscribers, 1, -1 do
        if subscribers[index] == callback then
            table.remove(subscribers, index)
        end
    end
end

function DownloadJob.cancel(reason)
    if active then
        abort(active, reason or "cancelled")
    end
end

-- Dừng việc nhưng người gọi giữ lại phần chưa làm: on_done nhận err "paused".
-- Chỉ cho việc khai báo pausable.
function DownloadJob.pause()
    if not active or not active.pausable then
        return false
    end
    abort(active, "paused")
    return true
end

-- opts.task(report) chạy trong tiến trình con, trả về dữ liệu thuần; gọi
-- report({ done, total, downloaded, failed, resting_until }) sau mỗi chương.
-- opts.cleanup() chạy ở tiến trình chính khi hủy (xóa .part).
-- opts.on_done(ok, result, err): err là "cancelled", "paused", "exit"... khi bị dừng.
-- opts.pausable: cho phép DownloadJob.pause().
-- opts.on_poll(status) chạy ở mỗi lần thăm dò (đồng bộ giao diện).
-- Trả về false, lý do nếu không chạy được (đang có việc, không fork được).
function DownloadJob.start(opts)
    if not DownloadJob.isAvailable() then
        return false, "unavailable"
    end
    if active then
        return false, "busy"
    end
    local progress_path = opts.progress_path
    os.remove(progress_path)

    local ok_fork, pid, fd = pcall(ffiutil.runInSubProcess, function(child_pid, child_write_fd)
        -- Mọi tiến trình con cùng thừa hưởng trạng thái math.random của tiến
        -- trình chính; gieo lại để tên file tạm không trùng nhau.
        math.randomseed(os.time() + (tonumber(child_pid) or 0))
        local function report(status)
            pcall(writeProgress, progress_path, status)
        end
        local ok, result = pcall(opts.task, report)
        local payload = ok and { ok = true, result = Util.plainData(result) }
            or { ok = false, err = tostring(result) }
        local encoded_ok, content = pcall(buffer.encode, payload)
        if not encoded_ok then
            content = buffer.encode({ ok = false, err = "Không mã hóa được kết quả" })
        end
        ffiutil.writeToFD(child_write_fd, content, true)
    end, true)
    if not ok_fork or not pid then
        Debug.write("[Tải nền] Không tạo được tiến trình con: " .. tostring(ok_fork and fd or pid))
        return false, "fork"
    end

    local job = {
        key = opts.key,
        title = opts.title,
        unit = opts.unit,
        pausable = opts.pausable == true,
        pid = pid,
        fd = fd,
        progress_path = progress_path,
        cleanup = opts.cleanup,
        on_done = opts.on_done,
        on_poll = opts.on_poll,
        progress = { done = 0, total = opts.total or 0, downloaded = 0, failed = 0, resting_until = 0 },
        idle = 0,
    }
    active = job
    job.holds_screen = holdScreenOn()
    Debug.write(string.format("[Tải nền] Bắt đầu %s (%d %s), pid=%s", tostring(job.key), job.progress.total, job.unit or "chương", tostring(pid)))

    job.poll = function()
        if job.finished then
            return
        end
        local progress = readProgress(job.progress_path)
        if progress and (progress.done ~= job.progress.done
            or progress.downloaded ~= job.progress.downloaded
            or progress.failed ~= job.progress.failed
            or progress.resting_until ~= job.progress.resting_until)
        then
            job.progress = progress
            job.idle = 0
            notify(DownloadJob.status())
        elseif job.progress.resting_until > os.time() then
            -- Đang tạm nghỉ (có thể lâu hơn stall_timeout): không phải bị treo.
            job.idle = 0
        else
            job.idle = job.idle + DownloadJob.poll_interval
        end

        local done = ffiutil.isSubProcessDone(job.pid)
        local readable = job.fd and ffiutil.getNonBlockingReadSize(job.fd) ~= 0
        if readable or done then
            local content = job.fd and ffiutil.readAllFromFD(job.fd)
            job.fd = nil
            if not done then
                collectLater(job.pid, nil)
            end
            Debug.write("[Tải nền] Xong " .. tostring(job.key))
            finish(job, decode(content))
            return
        end
        if job.idle >= DownloadJob.stall_timeout then
            abort(job, "Tải nền bị treo (không có tiến độ mới)")
            return
        end
        if job.on_poll then
            local ok, err = pcall(job.on_poll, DownloadJob.status())
            if not ok then
                Debug.write("[Tải nền] Lỗi on_poll: " .. tostring(err))
            end
        end
        UIManager:scheduleIn(DownloadJob.poll_interval, job.poll)
    end
    UIManager:scheduleIn(DownloadJob.poll_interval, job.poll)
    notify(DownloadJob.status())
    return true
end

return DownloadJob
