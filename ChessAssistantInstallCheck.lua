local ADDON_PREFIX = "ChessAssistantIC"
local CMD_MAIN = "/caic"
local CMD_TEMPLATE = "/caicmsg"
local DEFAULT_TIMEOUT = 3
local DEFAULT_ROUNDS = 2
local MAX_ROUNDS = 5
local MAX_TIMEOUT = 10

local function SafeGetDB()
    ChessAssistantDB = ChessAssistantDB or {}
    ChessAssistantDB.installCheck = ChessAssistantDB.installCheck or {}
    return ChessAssistantDB.installCheck
end

local function ToPlayerName(raw)
    if not raw then return "" end
    local dashPos = string.find(raw, "-", 1, true)
    if dashPos then
        return string.sub(raw, 1, dashPos - 1)
    end
    return raw
end

local function IsInTeam()
    return (GetNumRaidMembers and GetNumRaidMembers() > 0)
        or (GetNumPartyMembers and GetNumPartyMembers() > 0)
end

local function IsLeaderOrAssistant()
    if GetNumRaidMembers and GetNumRaidMembers() > 0 then
        if UnitIsRaidLeader and UnitIsRaidLeader("player") then
            return true
        end
        if UnitIsRaidOfficer and UnitIsRaidOfficer("player") then
            return true
        end

        -- 兼容部分服务器/API：UnitIsRaidLeader 可能不准确，改用团队名单兜底判断
        if GetRaidRosterInfo then
            local me = ToPlayerName(UnitName("player"))
            local count = GetNumRaidMembers()
            local i
            for i = 1, count do
                local name, rank = GetRaidRosterInfo(i)
                if ToPlayerName(name) == me then
                    -- rank: 0=成员, 1=助理, 2=团长（经典接口约定）
                    if rank == 1 or rank == 2 then
                        return true
                    end
                end
            end
        end
        return false
    end

    if GetNumPartyMembers and GetNumPartyMembers() > 0 then
        if UnitIsPartyLeader then
            if UnitIsPartyLeader("player") then
                return true
            end
        end
        -- 兜底：比较队长名字（适配部分私服接口差异）
        if GetPartyLeaderIndex then
            local leaderIndex = GetPartyLeaderIndex()
            local me = ToPlayerName(UnitName("player"))
            if leaderIndex and leaderIndex > 0 then
                local leaderName = UnitName("party" .. leaderIndex)
                if ToPlayerName(leaderName) == me then
                    return true
                end
            end
        end
        return false
    end

    return false
end

local function CurrentChannel()
    if GetNumRaidMembers and GetNumRaidMembers() > 0 then
        return "RAID"
    end
    if GetNumPartyMembers and GetNumPartyMembers() > 0 then
        return "PARTY"
    end
    return nil
end

local function BuildTeamMap()
    local map = {}
    local selfName = UnitName("player")
    if selfName then
        map[selfName] = true
    end

    if GetNumRaidMembers and GetNumRaidMembers() > 0 then
        for i = 1, GetNumRaidMembers() do
            local unit = "raid" .. i
            local name = UnitName(unit)
            if name then
                map[name] = true
            end
        end
        return map
    end

    if GetNumPartyMembers and GetNumPartyMembers() > 0 then
        for i = 1, GetNumPartyMembers() do
            local unit = "party" .. i
            local name = UnitName(unit)
            if name then
                map[name] = true
            end
        end
    end

    return map
end

local function TeamCount(teamMap)
    local n = 0
    for _ in pairs(teamMap) do
        n = n + 1
    end
    return n
end

local function SortedKeys(map)
    local out = {}
    for k in pairs(map) do
        table.insert(out, k)
    end
    table.sort(out)
    return out
end

local function ArrayLen(arr)
    if table and table.getn then
        return table.getn(arr)
    end
    local n = 0
    for _ in pairs(arr) do
        n = n + 1
    end
    return n
end

local function ListToText(list)
    if ArrayLen(list) == 0 then
        return "无"
    end
    return table.concat(list, "、")
end

local function ParseKVText(arg)
    local cmd = string.lower(arg or "")
    cmd = string.gsub(cmd, "^%s+", "")
    cmd = string.gsub(cmd, "%s+$", "")
    return cmd
end

local function NewScanId()
    local t = time and time() or 0
    local r = math.random(1000, 9999)
    local me = UnitName("player") or "unknown"
    return me .. "_" .. tostring(t) .. "_" .. tostring(r)
end

local function NewReqId(scanId, round)
    return scanId .. "_r" .. tostring(round)
end

local function SendAddon(prefix, payload, channel, target)
    if not SendAddonMessage then return false end
    if channel == "WHISPER" then
        SendAddonMessage(prefix, payload, channel, target)
    else
        SendAddonMessage(prefix, payload, channel)
    end
    return true
end

local function GetVersion()
    return GetAddOnMetadata and (GetAddOnMetadata("ChessAssistant", "Version") or "unknown") or "unknown"
end

local function ReplacePlaceholders(template, data)
    local msg = template
    msg = string.gsub(msg, "{missing_count}", tostring(data.missingCount))
    msg = string.gsub(msg, "{missing_list}", data.missingListText)
    msg = string.gsub(msg, "{installed_count}", tostring(data.installedCount))
    msg = string.gsub(msg, "{total_count}", tostring(data.totalCount))
    return msg
end

local function DefaultTemplates()
    return {
        ok = "团队插件检查：全员已安装（{installed_count}/{total_count}）。",
        missing = "团队插件检查：未安装或未响应 {missing_count} 人：{missing_list}。"
    }
end

local function GetTemplate(kind)
    local db = SafeGetDB()
    db.templates = db.templates or {}
    local d = DefaultTemplates()
    return db.templates[kind] or d[kind]
end

local function SetTemplate(kind, text)
    local db = SafeGetDB()
    db.templates = db.templates or {}
    db.templates[kind] = text
end

local function ResetTemplate(kind)
    local db = SafeGetDB()
    db.templates = db.templates or {}
    db.templates[kind] = nil
end

local function Print(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cFF33CCFF[ChessAssistant安装检测]|r " .. msg)
    end
end

local state = {
    loginReady = false,
    active = false,
    scanId = nil,
    round = 0,
    rounds = DEFAULT_ROUNDS,
    timeout = DEFAULT_TIMEOUT,
    timer = 0,
    team = {},
    seen = {},
    versions = {},
    respondedReq = {}
}

local frame = CreateFrame("Frame")

local function StartRound()
    state.round = state.round + 1
    state.timer = state.timeout

    local reqId = NewReqId(state.scanId, state.round)
    local payload = "PING;" .. state.scanId .. ";" .. reqId .. ";" .. GetVersion()
    local channel = CurrentChannel()
    if not channel then
        Print("当前不在队伍/团队，检测已取消。")
        state.active = false
        return
    end
    SendAddon(ADDON_PREFIX, payload, channel)
    Print("已发送第 " .. state.round .. "/" .. state.rounds .. " 次检测请求。")
end

local function FinishScan()
    state.active = false

    local missing = {}
    local installedCount = 0
    local totalCount = TeamCount(state.team)

    for name in pairs(state.team) do
        if state.seen[name] then
            installedCount = installedCount + 1
        else
            table.insert(missing, name)
        end
    end
    table.sort(missing)
    local missingCount = ArrayLen(missing)

    local missingText = ListToText(missing)
    Print("检测完成：已安装/已响应 " .. installedCount .. "/" .. totalCount)
    if missingCount > 0 then
        Print("未安装或未响应名单：" .. missingText)
    else
        Print("未安装或未响应名单：无")
    end

    local payloadData = {
        missingCount = missingCount,
        missingListText = missingText,
        installedCount = installedCount,
        totalCount = totalCount
    }
    local templateKind = (missingCount > 0) and "missing" or "ok"
    local finalMsg = ReplacePlaceholders(GetTemplate(templateKind), payloadData)

    local channel = CurrentChannel()
    if channel then
        SendChatMessage(finalMsg, channel)
    end
end

local function StartScan(rounds, timeout)
    if state.active then
        Print("已有检测在进行中，请稍后。")
        return
    end

    if not IsInTeam() then
        Print("仅在队伍/团队中可用。")
        return
    end

    if not IsLeaderOrAssistant() then
        Print("仅队长、团长或团队助理可发起检测。")
        return
    end

    state.active = true
    state.scanId = NewScanId()
    state.round = 0
    state.rounds = rounds
    state.timeout = timeout
    state.timer = 0
    state.team = BuildTeamMap()
    state.seen = {}
    state.versions = {}
    state.respondedReq = {}

    local me = UnitName("player")
    if me then
        state.seen[me] = true
        state.versions[me] = GetVersion()
    end

    Print("开始安装检测：共 " .. rounds .. " 轮，每轮等待 " .. timeout .. " 秒。")
    StartRound()
end

local function ParseScanArgs(msg)
    local rounds = DEFAULT_ROUNDS
    local timeout = DEFAULT_TIMEOUT
    if not msg or msg == "" then
        return rounds, timeout
    end

    local r, t = string.match(msg, "^(%d+)%s+(%d+)$")
    if r and t then
        rounds = tonumber(r) or DEFAULT_ROUNDS
        timeout = tonumber(t) or DEFAULT_TIMEOUT
    else
        local onlyR = string.match(msg, "^(%d+)$")
        if onlyR then
            rounds = tonumber(onlyR) or DEFAULT_ROUNDS
        end
    end

    if rounds < 1 then rounds = 1 end
    if rounds > MAX_ROUNDS then rounds = MAX_ROUNDS end
    if timeout < 1 then timeout = 1 end
    if timeout > MAX_TIMEOUT then timeout = MAX_TIMEOUT end
    return rounds, timeout
end

local function ShowTemplateHelp()
    Print("模板命令：")
    Print(CMD_TEMPLATE .. " show")
    Print(CMD_TEMPLATE .. " set ok <文本>")
    Print(CMD_TEMPLATE .. " set missing <文本>")
    Print(CMD_TEMPLATE .. " reset ok|missing")
    Print("占位符：{missing_count} {missing_list} {installed_count} {total_count}")
end

local function HandleTemplateCmd(msg)
    local raw = msg or ""
    local cmd = ParseKVText(raw)
    if cmd == "" or cmd == "help" then
        ShowTemplateHelp()
        return
    end

    if cmd == "show" then
        Print("当前 OK 模板：" .. GetTemplate("ok"))
        Print("当前 Missing 模板：" .. GetTemplate("missing"))
        return
    end

    local kind, text = string.match(raw, "^%s*set%s+(ok)%s+(.+)$")
    if not kind then
        kind, text = string.match(raw, "^%s*set%s+(missing)%s+(.+)$")
    end
    if kind and text then
        SetTemplate(kind, text)
        Print("已更新模板 " .. kind .. "。")
        return
    end

    local resetKind = string.match(cmd, "^reset%s+(ok)$")
    if not resetKind then
        resetKind = string.match(cmd, "^reset%s+(missing)$")
    end
    if resetKind then
        ResetTemplate(resetKind)
        Print("已重置模板 " .. resetKind .. " 为默认。")
        return
    end

    ShowTemplateHelp()
end

local function HandleAddonMessage(msg, sender, channel)
    local kind, scanId, reqId, ver = string.match(msg or "", "^([^;]+);([^;]+);([^;]+);?(.*)$")
    if not kind then
        return
    end

    local senderName = ToPlayerName(sender)
    if senderName == "" then
        return
    end

    if kind == "PING" then
        if not IsInTeam() then return end

        if not state.respondedReq[reqId] then
            state.respondedReq[reqId] = true
            local myVer = GetVersion()
            local payload = "PONG;" .. scanId .. ";" .. reqId .. ";" .. myVer
            if channel == "WHISPER" then
                SendAddon(ADDON_PREFIX, payload, "WHISPER", senderName)
            else
                local sendChannel = CurrentChannel() or channel
                SendAddon(ADDON_PREFIX, payload, sendChannel)
            end
        end
        return
    end

    if kind == "PONG" then
        if not state.active then return end
        if scanId ~= state.scanId then return end
        if not state.team[senderName] then return end
        state.seen[senderName] = true
        state.versions[senderName] = ver or "unknown"
        return
    end
end

frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:SetScript("OnEvent", function()
    if event == "PLAYER_LOGIN" then
        state.loginReady = true
        if RegisterAddonMessagePrefix then
            RegisterAddonMessagePrefix(ADDON_PREFIX)
        end
        math.randomseed((time and time() or 1) + math.floor(GetTime() * 1000))

        SlashCmdList["CHESSASSISTANTINSTALLCHECK"] = function(msg)
            local rounds, timeout = ParseScanArgs(msg or "")
            StartScan(rounds, timeout)
        end
        SLASH_CHESSASSISTANTINSTALLCHECK1 = CMD_MAIN
        SLASH_CHESSASSISTANTINSTALLCHECK2 = "/插件检查"

        SlashCmdList["CHESSASSISTANTINSTALLCHECKMSG"] = function(msg)
            HandleTemplateCmd(msg)
        end
        SLASH_CHESSASSISTANTINSTALLCHECKMSG1 = CMD_TEMPLATE
        SLASH_CHESSASSISTANTINSTALLCHECKMSG2 = "/插件播报"

        Print("安装检测模块已加载。命令：" .. CMD_MAIN .. " [轮数] [超时秒]")
        Print("播报模板命令：" .. CMD_TEMPLATE .. " help")
    elseif event == "CHAT_MSG_ADDON" then
        if arg1 ~= ADDON_PREFIX then return end
        HandleAddonMessage(arg2, arg4, arg3)
    end
end)

frame:SetScript("OnUpdate", function()
    if not state.active then return end
    state.timer = state.timer - arg1
    if state.timer > 0 then return end

    if state.round < state.rounds then
        StartRound()
    else
        FinishScan()
    end
end)
