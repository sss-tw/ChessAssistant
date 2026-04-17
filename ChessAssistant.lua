-- 配置变量
local targetName = "皇后"           -- 目标名称
local debuffName = "黑暗屈从"      -- DEBUFF名称
local bossName = "国王"            -- BOSS名称
local bossSpell = "国王之怒"       -- BOSS技能名称
local shacklesDebuffName = "军团镣铐"                 -- 不能移动的DEBUFF名称（中文）
local shacklesDebuffNameEN = "Shackles of the Legion" -- 不能移动的DEBUFF名称（英文）
local DEBUG = false                -- 调试模式开关

-- 前置声明：用于在命令里关闭时强制停止循环
local StopSubmissionLoop

-- 前置声明：避免“先使用后定义”导致被当成全局 nil 调用
local DebugMessage
local ShowAlert
-- /chessassist 测试状态需要在 StopLOSMonitoring 里复位，因此提前声明
local kingWrathTestCasting = false
-- 下跪测试：允许在任意地点模拟“黑暗屈从”逻辑
local submissionTestIgnoreZone = false
local submissionTestActive = false

-- 镣铐倒计时（如果服务器真实持续时间不同，可以在这里改）
local shacklesDurationSeconds = 6

-- ------------------------------
--   按地图自动启用（不再使用 /hall 开关）
--   - 国王/皇后：象棋大厅
--   - 镣铐禁移动：孟菲斯托斯之手
-- ------------------------------
-- 注意：象棋大厅通常是“子区域名”(SubZone)，而大地图可能显示为“卡拉赞之塔”(Zone)
local chessHallSubZoneName = "象棋大厅"
-- 军团镣铐所在位置：仅在 SubZone=孟菲斯托斯之手 时生效（不再使用 Zone 兜底）
local shacklesSubZoneName = "孟菲斯托斯之手"
local currentZoneName = nil
local currentSubZoneName = nil
local isInChessHall = false
local isInShacklesZone = false
local lastLoggedZoneName = nil
local lastLoggedSubZoneName = nil

-- 延迟刷新：用于处理“刚进入时 SubZone 尚未更新”的情况
local zoneUpdateFrame = CreateFrame("Frame")
zoneUpdateFrame:Hide()
zoneUpdateFrame.timeLeft = 0
local function ScheduleZoneRefresh(delay)
    zoneUpdateFrame.timeLeft = delay or 1
    zoneUpdateFrame:Show()
end

local function UpdateZoneStatus()
    currentZoneName = (GetRealZoneText and (GetRealZoneText() or GetZoneText()) or GetZoneText())
    currentSubZoneName = (GetSubZoneText and GetSubZoneText() or nil)
    -- 象棋大厅以 SubZone 为准；Zone 可能是“卡拉赞之塔”
    isInChessHall = (currentSubZoneName == chessHallSubZoneName)
    -- 镣铐只在指定 SubZone 生效，避免同 Zone 其他战斗误触发
    isInShacklesZone = (currentSubZoneName == shacklesSubZoneName)
    if DEBUG then
        -- 只在 Zone/SubZone 发生变化时输出，避免刷屏；再次进入也会因为 SubZone 变化而输出
        if currentZoneName ~= lastLoggedZoneName or currentSubZoneName ~= lastLoggedSubZoneName then
            lastLoggedZoneName = currentZoneName
            lastLoggedSubZoneName = currentSubZoneName
            DebugMessage("区域更新: Zone=" .. (currentZoneName or "未知") ..
                " | SubZone=" .. (currentSubZoneName or "无") ..
                " | 象棋大厅=" .. (isInChessHall and "是" or "否") ..
                " | 孟菲斯托斯之手=" .. (isInShacklesZone and "是" or "否"))
        end
    end
    if SyncShacklesBindingsByDebuff then
        SyncShacklesBindingsByDebuff("zone-update")
    end
end

zoneUpdateFrame:SetScript("OnUpdate", function()
    this.timeLeft = this.timeLeft - arg1
    if this.timeLeft <= 0 then
        this:Hide()
        UpdateZoneStatus()
    end
end)

-- ------------------------------
--   军团镣铐：自动禁用移动键
--   说明：此功能默认始终开启，不受 /hall 开关影响
-- ------------------------------
local shacklesKeysDisabled = false
local originalMovementBindings = {}
local movementActions = { "MOVEFORWARD", "MOVEBACKWARD", "STRAFELEFT", "STRAFERIGHT", "JUMP" }
-- 前置声明：镣铐倒计时 OnUpdate 里会调用，避免“先使用后定义”变成全局 nil
local RestoreMovementKeys
local SyncShacklesBindingsByDebuff

-- 镣铐提示框（独立于国王之怒提示，避免互相覆盖）
local shacklesAlertFrame = CreateFrame("Frame", "ChessAssistantLockAlert", UIParent)
-- 需求：军团镣铐提示放大到画面约 60%（按宽度计算，自适应分辨率/UI缩放）
local shacklesAlertScreenPercent = 0.60
-- 进一步放大：在当前基础上宽度×2，高度×5（但不超过屏幕边缘）
local shacklesAlertWidthMultiplier = 2
local shacklesAlertHeightMultiplier = 5
-- 字体再放大：在当前计算结果基础上 ×2
local shacklesAlertFontMultiplier = 2
local function ApplyShacklesAlertLayout()
    local parentW = UIParent and UIParent.GetWidth and UIParent:GetWidth() or 0
    local parentH = UIParent and UIParent.GetHeight and UIParent:GetHeight() or 0

    -- 宽度：画面 60%；高度：给三行大字留足空间（约 18% 屏高），并做上下限保护
    local baseW = math.max(320, math.floor(parentW * shacklesAlertScreenPercent + 0.5))
    local baseH = math.max(120, math.floor(parentH * 0.18 + 0.5))

    local w = math.floor(baseW * shacklesAlertWidthMultiplier + 0.5)
    local h = math.floor(baseH * shacklesAlertHeightMultiplier + 0.5)

    -- 防止过大导致跑出屏幕：尽量贴边，但留 20px 边距
    if parentW and parentW > 0 then
        w = math.min(w, math.floor(parentW - 20))
    end
    if parentH and parentH > 0 then
        h = math.min(h, math.floor(parentH - 20))
    end

    -- 下限保护
    w = math.max(320, w)
    h = math.max(120, h)
    shacklesAlertFrame:SetWidth(w)
    shacklesAlertFrame:SetHeight(h)

    -- 字体随高度缩放（并做下限保护）
    -- 现在是多行提示，字体放大但避免大到溢出：按高度 12% 计算，并做上下限
    local fontSize = math.min(200, math.max(32, math.floor(h * 0.12 + 0.5)))
    fontSize = math.floor(fontSize * shacklesAlertFontMultiplier + 0.5)
    if shacklesAlertFrame.text and shacklesAlertFrame.text.SetFont then
        shacklesAlertFrame.text:SetFont("Fonts\\FRIZQT__.TTF", fontSize, "OUTLINE")
        -- 给文本一个明确宽度，避免大字体时溢出导致不居中/不换行
        if shacklesAlertFrame.text.SetWidth then
            shacklesAlertFrame.text:SetWidth(math.max(1, w - 80))
        end
    end
end
-- 放大后提示框接近全屏，保持真正居中
shacklesAlertFrame:SetPoint("CENTER", 0, 0)
shacklesAlertFrame:Hide()
shacklesAlertFrame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = nil,
    tile = true,
    tileSize = 32,
    edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 }
})
shacklesAlertFrame:SetBackdropColor(0, 0, 0, 0.85)
shacklesAlertFrame.text = shacklesAlertFrame:CreateFontString(nil, "OVERLAY")
shacklesAlertFrame.text:SetFontObject(GameFontNormalLarge)
shacklesAlertFrame.text:SetPoint("CENTER", shacklesAlertFrame, "CENTER")
shacklesAlertFrame.text:SetTextColor(1, 0.6, 0.1)
-- 字体大小由 ApplyShacklesAlertLayout() 统一控制
shacklesAlertFrame.text:SetJustifyH("CENTER")
shacklesAlertFrame.text:SetJustifyV("MIDDLE")
ApplyShacklesAlertLayout()
shacklesAlertFrame.remaining = 0
shacklesAlertFrame.updateAccumulator = 0
shacklesAlertFrame:SetScript("OnUpdate", function()
    this.remaining = this.remaining - arg1
    this.updateAccumulator = this.updateAccumulator + arg1
    if this.updateAccumulator >= 0.2 then
        this.updateAccumulator = 0
        -- 允许倒计时走到负数：直到收到“镣铐消失”事件才隐藏
        local sec
        if this.remaining >= 0 then
            sec = math.ceil(this.remaining)
        else
            sec = math.floor(this.remaining)
        end
        -- 提示文案（按需求固定三行）
        this.text:SetText("军团镣铐\n你的前后左右平移和跳跃按键已被锁死，但是还是不要碰键盘！\n不要动！不要动！不要动！\n剩余时间" .. sec .. "秒")
    end
end)

local function StartShacklesCountdown()
    shacklesAlertFrame.remaining = shacklesDurationSeconds
    shacklesAlertFrame.updateAccumulator = 999
    shacklesAlertFrame:Show()
end

local function StopShacklesCountdown()
    shacklesAlertFrame:Hide()
end

local function IsShacklesAlertVisible()
    return shacklesAlertFrame and shacklesAlertFrame.IsShown and shacklesAlertFrame:IsShown()
end

local function SaveMovementBindings()
    local i
    originalMovementBindings = {}
    for i = 1, table.getn(movementActions) do
        local action = movementActions[i]
        originalMovementBindings[action] = { GetBindingKey(action) }
    end
end

local function DisableMovementKeys()
    -- 强约束：没有窗口时，必须是“有键位”状态
    if shacklesKeysDisabled and not IsShacklesAlertVisible() then
        RestoreMovementKeys()
        return
    end
    if shacklesKeysDisabled then return end

    -- 先显示窗口，只有窗口可见时才允许禁键
    StartShacklesCountdown()
    if not IsShacklesAlertVisible() then
        DebugMessage(">>> 镣铐窗口未显示，跳过禁用移动按键 <<<")
        return
    end

    SaveMovementBindings()

    -- 清空“前后左右平移/跳跃”这五个动作的所有键位
    local i, j
    for i = 1, table.getn(movementActions) do
        local action = movementActions[i]
        local keys = originalMovementBindings[action] or {}
        for j = 1, table.getn(keys) do
            SetBinding(keys[j])
        end
    end
    SaveBindings(2) -- 保存到角色专用绑定

    shacklesKeysDisabled = true
    DebugMessage(">>> 军团镣铐：已禁用前后左右平移/跳跃键位 <<<")
end

RestoreMovementKeys = function()
    if not shacklesKeysDisabled then return end

    -- 先清空当前这五个动作的所有键位，再恢复为禁用前的原样
    local i, j
    for i = 1, table.getn(movementActions) do
        local action = movementActions[i]
        local currentKeys = { GetBindingKey(action) }
        for j = 1, table.getn(currentKeys) do
            SetBinding(currentKeys[j])
        end
    end

    for i = 1, table.getn(movementActions) do
        local action = movementActions[i]
        local savedKeys = originalMovementBindings[action] or {}
        for j = 1, table.getn(savedKeys) do
            SetBinding(savedKeys[j], action)
        end
    end

    SaveBindings(2)
    shacklesKeysDisabled = false
    DebugMessage(">>> 军团镣铐：已恢复移动按键 <<<")
    StopShacklesCountdown()
end

local function IsShacklesDebuffName(name)
    return name and (name == shacklesDebuffName or name == shacklesDebuffNameEN)
end

-- 兼容旧客户端：通过隐藏 Tooltip 读取 debuff 实际名称
local shacklesScanTooltip = CreateFrame("GameTooltip", "ChessAssistantAuraTooltip", UIParent, "GameTooltipTemplate")
local function GetPlayerDebuffNameByTooltip(index)
    if not (UnitDebuff and shacklesScanTooltip and index) then
        return nil
    end
    if not UnitDebuff("player", index) then
        return nil
    end

    shacklesScanTooltip:SetOwner(UIParent, "ANCHOR_NONE")
    shacklesScanTooltip:ClearLines()
    shacklesScanTooltip:SetUnitDebuff("player", index)
    local leftText = getglobal("ChessAssistantAuraTooltipTextLeft1")
    if leftText and leftText.GetText then
        return leftText:GetText()
    end
    return nil
end

local function PlayerHasShacklesDebuff()
    -- 统一只走 Tooltip：避免不同客户端 UnitAura/UnitDebuff 返回值差异
    if UnitDebuff then
        local i
        for i = 1, 40 do
            local name = GetPlayerDebuffNameByTooltip(i)
            if not name then break end
            if IsShacklesDebuffName(name) then
                return true
            end
        end
    end

    return false
end

SyncShacklesBindingsByDebuff = function(reason)
    -- 强约束：没有窗口时，必须是“有键位”状态
    if shacklesKeysDisabled and not IsShacklesAlertVisible() then
        DebugMessage("窗口不可见但处于禁键状态，立即恢复（触发源: " .. (reason or "未知") .. "）")
        RestoreMovementKeys()
        return
    end

    -- 死亡/灵魂状态下不保留禁键
    if UnitIsDeadOrGhost("player") then
        if shacklesKeysDisabled then
            RestoreMovementKeys()
        end
        return
    end

    -- 仅在孟菲斯托斯之手按 debuff 控制；离开后立刻恢复
    if not isInShacklesZone then
        if shacklesKeysDisabled then
            RestoreMovementKeys()
        end
        return
    end

    if PlayerHasShacklesDebuff() then
        DisableMovementKeys()
        return
    end

    if shacklesKeysDisabled then
        DebugMessage("镣铐光环已不在身上，恢复移动键（触发源: " .. (reason or "未知") .. "）")
        RestoreMovementKeys()
    end
end

-- 需求：只提供测试命令斜杠入口（其它功能自动触发）
-- 创建中央大型提示窗口
local alertFrame = CreateFrame("Frame", "ChessAssistantAlert", UIParent)
-- 国王之怒提示框：放大到原来的 1.5 倍
alertFrame:SetWidth(800)
alertFrame:SetHeight(400)
alertFrame:SetPoint("CENTER", 0, 150)
alertFrame:Hide()

-- 创建背景
alertFrame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = nil,
    tile = true,
    tileSize = 32,
    edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 }
})
-- 默认背景样式（通用提示）
local ALERT_BG_DEFAULT = { 0, 0, 0, 0.1 }
-- 黑暗屈从：提示出现时先闪白底 0.3 秒，然后回到默认黑底
local ALERT_BG_SUBMISSION_FLASH = { 1, 1, 1, 0.9 }
local ALERT_BG_SUBMISSION_FLASH_DURATION = 0.3

alertFrame:SetBackdropColor(ALERT_BG_DEFAULT[1], ALERT_BG_DEFAULT[2], ALERT_BG_DEFAULT[3], ALERT_BG_DEFAULT[4])

-- 纯色覆盖层：用于实现“纯白背景”效果（Backdrop 的贴图本身偏灰，单靠 SetBackdropColor 不够白）
alertFrame.bgOverlay = alertFrame:CreateTexture(nil, "BACKGROUND")
alertFrame.bgOverlay:SetAllPoints(alertFrame)
alertFrame.bgOverlay:SetTexture("Interface\\Buttons\\WHITE8X8")
local function SetAlertBg(r, g, b, a)
    alertFrame.bgOverlay:SetVertexColor(r, g, b, a)
end
SetAlertBg(ALERT_BG_DEFAULT[1], ALERT_BG_DEFAULT[2], ALERT_BG_DEFAULT[3], ALERT_BG_DEFAULT[4])

-- 创建文本
alertFrame.text = alertFrame:CreateFontString(nil, "OVERLAY")
alertFrame.text:SetFontObject(GameFontNormalLarge)
alertFrame.text:SetPoint("CENTER", alertFrame, "CENTER")
alertFrame.text:SetTextColor(1, 0, 0)  -- 红色文字
alertFrame.text:SetFont("Fonts\\FRIZQT__.TTF", 30, "OUTLINE, THICKOUTLINE")
alertFrame.text:SetShadowOffset(2,  -2)
alertFrame.text:SetShadowColor(0, 0, 0, 1)
-- 提示框闪烁效果
alertFrame.flashTimer = 0
alertFrame.flashState = true
alertFrame.bgFlashTimeLeft = 0
alertFrame.submissionTestPersistent = false
alertFrame.owner = nil -- "submission" | "king" | "generic"
alertFrame:SetScript("OnUpdate", function()
    if not this:IsVisible() then return end

    -- 黑暗屈从：白底闪一下（0.3 秒）后恢复默认黑底
    if this.bgFlashTimeLeft and this.bgFlashTimeLeft > 0 then
        this.bgFlashTimeLeft = this.bgFlashTimeLeft - arg1
        if this.bgFlashTimeLeft <= 0 then
            this.bgFlashTimeLeft = 0
            SetAlertBg(ALERT_BG_DEFAULT[1], ALERT_BG_DEFAULT[2], ALERT_BG_DEFAULT[3], ALERT_BG_DEFAULT[4])
        end
    end
    
    -- 闪烁效果
    this.flashTimer = this.flashTimer + arg1
    if this.flashTimer >= 0.5 then
        this.flashTimer = 0
        this.flashState = not this.flashState
        if this.flashState then
            this.text:SetTextColor(1, 0, 0)  -- 红色
        else
            this.text:SetTextColor(1, 1, 0)  -- 黄色
        end
    end
end)


-- 调试信息函数
DebugMessage = function(msg)
    if DEBUG then
        DEFAULT_CHAT_FRAME:AddMessage("|cFFFF9900[调试]|r |cFFFFFF00>>> " .. msg .. " <<<|r")
    end
end

-- 主提示入口：只显示一个提示；黑暗屈从优先级最高
-- 兼容旧调用：ShowAlert(msg, 2) 的第二个参数原本是 duration（现已不使用）
local function AlertPriority(owner)
    if owner == "submission" then return 3 end
    if owner == "king" then return 2 end
    return 1
end

ShowAlert = function(msg, arg2, arg3)
    -- 解析参数：
    -- - ShowAlert(msg) => generic
    -- - ShowAlert(msg, 2) => legacy duration（忽略）
    -- - ShowAlert(msg, "king") / ShowAlert(msg, "submission", true)
    local owner = "generic"
    local flashWhite = false
    if type(arg2) == "string" then
        owner = arg2
        flashWhite = (not not arg3)
    end

    -- 若当前已有更高优先级提示，则忽略低优先级提示
    if alertFrame:IsVisible() and alertFrame.owner then
        if AlertPriority(alertFrame.owner) > AlertPriority(owner) then
            return
        end
    end

    alertFrame.owner = owner
    alertFrame.submissionTestPersistent = (owner == "submission")
    alertFrame.flashTimer = 0
    alertFrame.flashState = true
    alertFrame.text:SetText(msg)

    if flashWhite then
        -- 黑暗屈从：白底闪一下后回到默认黑底
        alertFrame.bgFlashTimeLeft = ALERT_BG_SUBMISSION_FLASH_DURATION
        SetAlertBg(ALERT_BG_SUBMISSION_FLASH[1], ALERT_BG_SUBMISSION_FLASH[2], ALERT_BG_SUBMISSION_FLASH[3], ALERT_BG_SUBMISSION_FLASH[4])
    else
        alertFrame.bgFlashTimeLeft = 0
        SetAlertBg(ALERT_BG_DEFAULT[1], ALERT_BG_DEFAULT[2], ALERT_BG_DEFAULT[3], ALERT_BG_DEFAULT[4])
    end

    alertFrame:Show()
    PlaySound("RAID_WARNING")
end

-- 更新持久提示文本：不重置闪烁/不播放声音
local function UpdatePersistentAlert(msg)
    -- 国王提示：仅在当前提示属于国王时更新，不做“抢回/恢复”
    if not alertFrame:IsVisible() or alertFrame.owner ~= "king" then return end
    alertFrame.text:SetText(msg)
end

local function HideAlert()
    alertFrame.bgFlashTimeLeft = 0
    alertFrame.submissionTestPersistent = false
    alertFrame.owner = nil
    SetAlertBg(ALERT_BG_DEFAULT[1], ALERT_BG_DEFAULT[2], ALERT_BG_DEFAULT[3], ALERT_BG_DEFAULT[4])
    alertFrame:Hide()
end



-- 创建视野监测框架
local losMonitorFrame = CreateFrame("Frame")
losMonitorFrame:Hide()
losMonitorFrame.elapsed = 0
losMonitorFrame.maxDuration = 10 -- 安全上限：防止异常情况下无限监测
losMonitorFrame.checkTimer = 0
losMonitorFrame.bossName = nil
losMonitorFrame.bossSpell = nil
losMonitorFrame.warned = false
losMonitorFrame.restoreTarget = true
losMonitorFrame.active = false
losMonitorFrame.sawCasting = false
losMonitorFrame.useCastingCheck = true
losMonitorFrame.lostTarget = false
losMonitorFrame.lostTargetTimeLeft = 0
losMonitorFrame.ignoreZoneCheck = false

-- 前置声明：OnUpdate 里需要调用
local StopLOSMonitoring

-- 视野监测框架的更新函数
losMonitorFrame:SetScript("OnUpdate", function()
    -- 持续监测直到检测到技能结束（或触发安全上限/离开区域）
    this.elapsed = this.elapsed + arg1

    -- 找不到目标：连续找不到超过10秒，视作“读条结束”并停止监测/隐藏提示
    if this.lostTarget then
        this.lostTargetTimeLeft = this.lostTargetTimeLeft - arg1
        if this.lostTargetTimeLeft <= 0 then
            if StopLOSMonitoring then
                StopLOSMonitoring("找不到目标超时")
            else
                this.active = false
                this:Hide()
            end
            return
        end
    end

    if this.maxDuration and this.elapsed >= this.maxDuration then
        DebugMessage("--- 视野监测达到安全上限，停止 ---")
        if StopLOSMonitoring then
            StopLOSMonitoring("达到安全上限")
        else
            this.active = false
            this:Hide()
        end
        return
    end
    if UnitIsDeadOrGhost("player") or (not isInChessHall and not this.ignoreZoneCheck) then
        DebugMessage("--- 非象棋大厅/玩家死亡，停止视野监测 ---")
        if StopLOSMonitoring then
            StopLOSMonitoring("玩家死亡/离开象棋大厅")
        else
            this.active = false
            this:Hide()
        end
        return
    end
    
    -- 每0.2秒检查一次视野
    this.checkTimer = this.checkTimer + arg1
    if this.checkTimer >= 0.2 then
        this.checkTimer = 0

        -- 为了不长期抢你的目标：每次检查都临时选中国王，检查后立刻还原（仅当我们确实切过目标）
        local hadTargetBefore = UnitExists("target")
        local changedTarget = false

        -- 已经是目标就不折腾（也不需要还原）
        if not (UnitExists("target") and UnitName("target") == this.bossName) then
            -- 先精确匹配，失败则尝试非精确匹配（部分单位名可能带前后缀，精确匹配会失败）
            if TargetByName(this.bossName, true) or TargetByName(this.bossName) then
                changedTarget = true
            else
                -- 兜底：用 Tab 选怪逻辑扫一圈（同样受距离/视线限制，但对名称匹配更宽容）
                if TargetNearestEnemy then
                    for i = 1, 10 do
                        TargetNearestEnemy()
                        if UnitExists("target") and UnitName("target") == this.bossName then
                            changedTarget = true
                            break
                        end
                    end
                end
            end

            -- 仍未选到目标：进入“找不到目标10秒”状态
            if not (UnitExists("target") and UnitName("target") == this.bossName) then
                DebugMessage("--- 视野监测中找不到目标: " .. (this.bossName or "未知") .. "（可能因距离/视线/不可选中） ---")
                if not this.lostTarget then
                    this.lostTarget = true
                    this.lostTargetTimeLeft = 10
                end
                UpdatePersistentAlert("|cFFFF0000找不到目标：|r" .. (this.bossName or "未知") ..
                    "\nZone=" .. (currentZoneName or "未知") ..
                    " | SubZone=" .. (currentSubZoneName or "无") ..
                    "\n可能因距离/视线/不可选中；" .. math.ceil(this.lostTargetTimeLeft) .. "秒后结束监测并隐藏提示")
                -- 立刻还原目标，避免当前这一帧抢走玩家目标（仅当我们确实切过目标）
                if this.restoreTarget and changedTarget then
                    if hadTargetBefore and TargetLastTarget then
                        TargetLastTarget()
                    elseif ClearTarget then
                        ClearTarget()
                    end
                end
                return
            end
        end

        -- 如果之前处于“找不到目标”状态，而现在找到了，则清掉倒计时并回到正常监测
        if this.lostTarget then
            this.lostTarget = false
            this.lostTargetTimeLeft = 0
            UpdatePersistentAlert("|cFFFF0000!!! " .. (this.bossSpell or "技能") .. " 进行中 !!!|r\n请确认视线是否已遮挡")
        end

        -- 如果客户端支持 UnitCastingInfo，则直接看国王是否在读条（更准确）
        if this.useCastingCheck and UnitCastingInfo then
            local spellName = UnitCastingInfo("target")
            if spellName and this.bossSpell and spellName == this.bossSpell then
                this.sawCasting = true
            else
                -- 曾经看见过读条，且现在不在读条 => 认为施放结束，停止监测
                if this.sawCasting and StopLOSMonitoring then
                    StopLOSMonitoring("国王读条结束")
                    -- 尽快还原目标（避免停止时抢目标）
                    if this.restoreTarget then
                        if hadTargetBefore and TargetLastTarget then
                            TargetLastTarget()
                        elseif ClearTarget then
                            ClearTarget()
                        end
                    end
                    return
                end
            end
        end

        -- 检查视野（此时 target 应该是国王）
        -- 若客户端没有 UnitXP，则不做视线检测：直接停止监测（由上层仅提示躲避）
        if not UnitXP then
            if StopLOSMonitoring then
                StopLOSMonitoring("客户端无 UnitXP，跳过视线检测")
            else
                this.active = false
                this:Hide()
            end
            return
        end
        local hasLOS = UnitXP("inSight", "player", "target", "chains")

        -- 立即恢复原目标（尽量不打断玩家操作；仅当我们确实切过目标）
        if this.restoreTarget and changedTarget then
            if hadTargetBefore and TargetLastTarget then
                TargetLastTarget()
            elseif ClearTarget then
                ClearTarget()
            end
        end
        
        -- 如果视野未遮挡且尚未警告，显示警告
        if hasLOS and not this.warned then
            UpdatePersistentAlert("|cFFFF0000!!! 警告 !!!|r\n" .. this.bossSpell .. "即将爆发，注意躲避！")
            PlaySound("RAID_WARNING")
            DebugMessage("+++ 视野未遮挡，发出警告 +++")
            this.warned = true
        elseif not hasLOS and this.warned then
            -- 如果视野已遮挡且之前已警告，重置警告状态
            UpdatePersistentAlert("--- 视野已遮挡，你安全了 ---")
            this.warned = false
        end
    end
end)

-- 开始视野监测
StopLOSMonitoring = function(reason)
    if not losMonitorFrame:IsShown() then return end
    losMonitorFrame.active = false
    losMonitorFrame.sawCasting = false
    losMonitorFrame.lostTarget = false
    losMonitorFrame.lostTargetTimeLeft = 0
    losMonitorFrame.ignoreZoneCheck = false
    losMonitorFrame:Hide()
    DebugMessage("--- 视野监测结束: " .. (reason or "未知原因") .. " ---")
    -- 国王之怒结束：关闭提示（但不要误关掉黑暗屈从）
    if alertFrame and alertFrame.owner == "king" then
        HideAlert()
    end
    -- 和测试命令“第二次输入”保持一致：无论什么原因停止，都复位测试状态
    kingWrathTestCasting = false
end

local function StartLOSMonitoring(bossName, bossSpell, ignoreZoneCheck)
    -- 若客户端没有 UnitXP，则不进行视线监测（避免报错/避免持久提示无法正确结束）
    if not UnitXP then
        ShowAlert("|cFFFF0000!!! " .. (bossSpell or "技能") .. " !!!|r\n（无视线检测）请直接躲避！", 4)
        return
    end
    losMonitorFrame.checkTimer = 0
    losMonitorFrame.elapsed = 0
    losMonitorFrame.bossName = bossName
    losMonitorFrame.bossSpell = bossSpell
    losMonitorFrame.warned = false
    losMonitorFrame.active = true
    losMonitorFrame.sawCasting = false
    losMonitorFrame.useCastingCheck = (UnitCastingInfo ~= nil)
    losMonitorFrame.lostTarget = false
    losMonitorFrame.lostTargetTimeLeft = 0
    losMonitorFrame.ignoreZoneCheck = (not not ignoreZoneCheck)
    losMonitorFrame:Show()
    ShowAlert("|cFFFF0000!!! " .. bossSpell .. " 开始 !!!|r\n请确认视线是否已遮挡", "king")
end


-- 检查目标并执行动作（下跪）
local function TrySubmissionEmote(showFeedback)
    if showFeedback == nil then showFeedback = true end
    -- 玩家死亡/灵魂状态时，直接不处理（避免卡死时仍疯狂选目标）
    if UnitIsDeadOrGhost("player") then
        return false
    end
    if not isInChessHall and not submissionTestIgnoreZone then
        return false
    end

    -- 如果当前目标不是指定目标，尝试选中目标
    if not UnitExists("target") or UnitName("target") ~= targetName then
        if not TargetByName(targetName, true) then
            if showFeedback then
                ShowAlert("未找到目标：" .. targetName)
                PlaySound("igQuestFailed")
            end
            return false
        end
    end
    
    -- 检查距离（使用CheckInteractDistance，参数3代表10码范围）
    if CheckInteractDistance("target", 3) then
        DoEmote("KNEEL")
        DebugMessage("+++ 目标在范围内，执行下跪 +++")
        if showFeedback then
            ShowAlert("成功对" .. targetName .. "下跪！", 2)
            PlaySound("igQuestListComplete")
        end
        return true
    else
        if showFeedback then
            ShowAlert("--- 目标不在范围内 ---")
        end
        return false
    end
end

-- 检查消息中是否包含指定的debuff名称
local function CheckMessageForDebuff(message, debuffName)
    if string.find(message, debuffName) then
        DebugMessage(">>> 检测到debuff消息: " .. message)
        return true
    end
    return false
end

-- 检查BOSS技能施放
local function CheckBossSpellCast(message)
    if not isInChessHall then
        return false
    end
    if string.find(message, bossName .. "开始施放" .. bossSpell) then
        -- 开始施法：若客户端没有 UnitXP，则不做视线检测，只提示躲避
        if not UnitXP then
            ShowAlert("|cFFFF0000!!! " .. bossSpell .. " !!!|r\n（无视线检测）请直接躲避！", 4)
            DebugMessage(">>> 检测到开始施放，但客户端无 UnitXP：仅提示躲避 <<<")
            return true
        end

        -- 开始施法：立刻提示，并启动视线监测直到施法结束
        ShowAlert("|cFFFF0000!!! " .. bossSpell .. " 开始 !!!|r\n请确认视线是否已遮挡", "king")
        DebugMessage(">>> 检测到开始施放: " .. message)
        StartLOSMonitoring(bossName, bossSpell)

        -- 不再在这里长期切目标：视野监测会自行“临时选中->检测->还原”
        return true
    end
    return false
end

-- 计时器变量
local updateTimer = 0
local submissionLoopActive = false
local savedHadTarget = false
-- 黑暗屈从是否处于生效状态：用于“直到debuff消失/死亡为止持续检测并下跪”
local darkSubmissionActive = false

-- 主事件处理框架
local frame = CreateFrame("Frame")

-- 开始/停止“持续检测并下跪”的循环（统一管理，避免死亡等状态下残留 OnUpdate）
local function StartSubmissionLoop()
    if submissionLoopActive then return end

    savedHadTarget = UnitExists("target")
    submissionLoopActive = true
    updateTimer = 0

    frame:SetScript("OnUpdate", function()
        -- 需求：每次检测只要符合条件就下跪，直到黑暗屈从消失或死掉为止
        if UnitIsDeadOrGhost("player") or ((not isInChessHall) and (not submissionTestIgnoreZone)) or not darkSubmissionActive then
            StopSubmissionLoop("玩家死亡/灵魂状态 或 非象棋大厅 或 debuff已消失", false)
            return
        end

        updateTimer = updateTimer + arg1
        if updateTimer >= 0.5 then
            updateTimer = 0
            -- 不再“成功一次就停止”：每次检测只要符合条件就下跪
            TrySubmissionEmote(false)
        end
    end)
end

StopSubmissionLoop = function(reason, restoreTarget)
    if not submissionLoopActive then
        frame:SetScript("OnUpdate", nil)
        updateTimer = 0
        savedHadTarget = false
        return
    end

    DebugMessage(">>> 停止下跪循环: " .. (reason or "未知原因") .. " <<<")
    frame:SetScript("OnUpdate", nil)
    updateTimer = 0
    submissionLoopActive = false
    -- 测试状态复位：避免下跪测试遗留“无视地点”影响正常逻辑
    submissionTestIgnoreZone = false

    -- 黑暗屈从流程结束：关闭提示（但不要误关掉国王之怒）
    if alertFrame and alertFrame.owner == "submission" then
        HideAlert()
    end

    if restoreTarget then
        -- 优先用 TargetLastTarget() 恢复（比按名字更可靠，避免同名误选）
        if savedHadTarget and TargetLastTarget then
            TargetLastTarget()
        elseif ClearTarget then
            -- 原来没有目标：恢复到“无目标”
            ClearTarget()
        end
    end
    savedHadTarget = false
end

-- 注册事件
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_DEAD")
frame:RegisterEvent("PLAYER_UNGHOST")
frame:RegisterEvent("PLAYER_ALIVE")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("DISPLAY_SIZE_CHANGED")
frame:RegisterEvent("UI_SCALE_CHANGED")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("ZONE_CHANGED")
frame:RegisterEvent("ZONE_CHANGED_INDOORS")
frame:RegisterEvent("PLAYER_AURAS_CHANGED")
frame:RegisterEvent("CHAT_MSG_SPELL_PERIODIC_SELF_DAMAGE")
frame:RegisterEvent("CHAT_MSG_SPELL_AURA_GONE_SELF")
frame:RegisterEvent("CHAT_MSG_SPELL_CREATURE_VS_CREATURE_DAMAGE")
frame:RegisterEvent("CHAT_MSG_SPELL_CREATURE_VS_SELF_DAMAGE")
frame:RegisterEvent("CHAT_MSG_SPELL_CREATURE_VS_PARTY_DAMAGE")
frame:RegisterEvent("CHAT_MSG_SPELL_CREATURE_VS_FRIENDLYPLAYER_DAMAGE")

-- 事件处理函数
frame:SetScript("OnEvent", function()
    if event == "PLAYER_LOGIN" then
        DEFAULT_CHAT_FRAME:AddMessage("|cFFFF0000<<<<<<<<<<<<<<<<<<<<<<<<<<<<>>>>>>>>>>>>>>>>>>>>>>>>>>>>|r")
        DebugMessage(">>> 插件已加载。<<<")
        DEFAULT_CHAT_FRAME:AddMessage("|cFFFF0000<<<<<<<<<<<<<<<<<<<<<<<<<<<<>>>>>>>>>>>>>>>>>>>>>>>>>>>>|r")
        PlaySound("igQuestListOpen")
        this:UnregisterEvent("PLAYER_LOGIN")
        -- 预先保存一次移动按键绑定（镣铐功能默认开启）
        SaveMovementBindings()
        -- 初始化一次镣铐提示框尺寸（按当前分辨率/UI缩放自适配）
        ApplyShacklesAlertLayout()
        -- 初始化地图状态（此时 DebugMessage 可能尚未输出，但状态会更新）
        UpdateZoneStatus()

    elseif event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
        ApplyShacklesAlertLayout()

    elseif event == "ZONE_CHANGED_NEW_AREA" or event == "ZONE_CHANGED" or event == "ZONE_CHANGED_INDOORS" then
        -- 这些事件里 SubZone 可能会“稍后才更新”，所以做一次立即刷新 + 延迟刷新
        UpdateZoneStatus()
        ScheduleZoneRefresh(1)

        -- 离开象棋大厅：立刻停止皇后循环，避免残留抢目标
        if not isInChessHall and not submissionTestIgnoreZone then
            darkSubmissionActive = false
            StopSubmissionLoop("离开象棋大厅", false)
        end
        if not isInChessHall then
            StopLOSMonitoring("离开象棋大厅")
        end
        -- 离开孟菲斯托斯之手：确保恢复移动键
        if not isInShacklesZone then
            RestoreMovementKeys()
            StopShacklesCountdown()
        end

    elseif event == "PLAYER_DEAD" or event == "PLAYER_UNGHOST" or event == "PLAYER_ALIVE" or event == "PLAYER_ENTERING_WORLD" then
        -- 进出世界/复活等也更新一次地图状态（你要的“地图变更 debug 信息”也会从这里出）
        UpdateZoneStatus()
        ScheduleZoneRefresh(1)
        -- 无论何种死亡/复活/进出世界场景，都强制清理循环，防止 OnUpdate 残留
        if event == "PLAYER_DEAD" then
            darkSubmissionActive = false
        end
        StopSubmissionLoop(event, false)
        StopLOSMonitoring(event)
        -- 防止死亡/加载等情况下移动键残留被禁用
        RestoreMovementKeys()
        StopShacklesCountdown()

    elseif event == "PLAYER_AURAS_CHANGED" then
        SyncShacklesBindingsByDebuff("PLAYER_AURAS_CHANGED")
        
    elseif event == "CHAT_MSG_SPELL_PERIODIC_SELF_DAMAGE" then
        -- 下跪测试时：不让真实聊天事件打断/重复测试流程
        if not submissionTestActive and isInChessHall and CheckMessageForDebuff(arg1, debuffName) then
            darkSubmissionActive = true
            DebugMessage(">>> 检测到" .. debuffName .. "效果，开始寻找目标... <<<")
            ShowAlert("检测到" .. debuffName .. "！\n正在寻找" .. targetName .. "...", "submission", true)
            
            -- 开始检查目标
            StartSubmissionLoop()
        end
        
    elseif event == "CHAT_MSG_SPELL_AURA_GONE_SELF" then
        if not submissionTestActive and CheckMessageForDebuff(arg1, debuffName) then
            darkSubmissionActive = false
            DebugMessage(">>> " .. debuffName .. "效果已消失，停止寻找目标 <<<")
            StopSubmissionLoop("debuff消失", true)
        end
        
    elseif event == "CHAT_MSG_SPELL_CREATURE_VS_CREATURE_DAMAGE"
        or event == "CHAT_MSG_SPELL_CREATURE_VS_SELF_DAMAGE"
        or event == "CHAT_MSG_SPELL_CREATURE_VS_PARTY_DAMAGE"
        or event == "CHAT_MSG_SPELL_CREATURE_VS_FRIENDLYPLAYER_DAMAGE" then
        if isInChessHall and arg1 then
            DebugMessage("收到施法事件: " .. arg1)
            if CheckBossSpellCast(arg1) then
                DebugMessage(">>> 检测到BOSS技能施放 <<<")
            end
            -- 国王之怒结束：只要出现“包含技能名但不是开始施放”的任何日志，就认为施放已结束
            if string.find(arg1, bossSpell) and not string.find(arg1, bossName .. "开始施放" .. bossSpell) then
                if losMonitorFrame:IsShown() and losMonitorFrame.active then
                    StopLOSMonitoring("检测到国王之怒结束日志")
                else
                    -- 无 UnitXP 时不会启动监测：用结束日志关闭提示（黑暗屈从优先，不会被关掉）
                    if alertFrame and alertFrame.owner == "king" then
                        HideAlert()
                    end
                end
            end
        end
    end
end)

-- 添加一个测试命令，用于手动触发BOSS技能检测
SlashCmdList["CHESSASSISTANTTEST"] = function()
    -- 测试命令本身不检测地点（行为对齐 /镣铐测试）
    -- 仅用于记录当前 Zone/SubZone（调试信息），不作为限制条件
    UpdateZoneStatus()

    -- 你要的测试逻辑：输入一次=开始施法；再输入一次=施法完成
    if not kingWrathTestCasting then
        kingWrathTestCasting = true
        DebugMessage("测试：模拟开始施法 " .. bossSpell)
        -- 若客户端没有 UnitXP：不做视线监测，只提示躲避
        if not UnitXP then
            ShowAlert("|cFFFF0000[测试] " .. bossSpell .. " !!!|r\n（无视线检测）请直接躲避！", 4)
            return
        end

        ShowAlert("|cFFFF0000[测试] " .. bossSpell .. " 开始|r\n正在监测视线遮挡", "king")
        -- 测试不依赖真实读条/日志：强制用“持续监测”，直到你第二次输入命令停止
        StartLOSMonitoring(bossName, bossSpell, true)
        losMonitorFrame.useCastingCheck = false
        losMonitorFrame.sawCasting = true
    else
        kingWrathTestCasting = false
        DebugMessage("测试：模拟施法完成 " .. bossSpell)
        ShowAlert("|cFFFFFF00[测试] " .. bossSpell .. " 施法完成|r\n停止监测", 2)
        StopLOSMonitoring("测试：施法完成")
    end
end
SLASH_CHESSASSISTANTTEST1 = "/国王测试"

-- 下跪测试命令：模拟“黑暗屈从”触发/消失（用于测试白底过渡 + 下跪循环）
SlashCmdList["CHESSASSISTANTKNEELTEST"] = function(msg)
    msg = string.lower(msg or "")
    -- 仅用于记录当前 Zone/SubZone（调试信息），不作为限制条件
    UpdateZoneStatus()

    local wantOn = (msg == "on" or msg == "1" or msg == "apply" or msg == "中" or msg == "开")
    local wantOff = (msg == "off" or msg == "0" or msg == "remove" or msg == "没" or msg == "无" or msg == "关")

    if wantOff then
        submissionTestActive = false
        darkSubmissionActive = false
        StopSubmissionLoop("测试：关闭黑暗屈从", true)
        submissionTestIgnoreZone = false
        if alertFrame and alertFrame.submissionTestPersistent then
            HideAlert()
        end
        return
    end

    -- 无参数：自动切换
    if wantOn or not darkSubmissionActive then
        submissionTestActive = true
        submissionTestIgnoreZone = true
        darkSubmissionActive = true
        ShowAlert("|cFFFF0000[测试] " .. debuffName .. "|r\n已开启下跪循环（任意地点）\n用 /下跪测试 off 结束", "submission", true)
        StartSubmissionLoop()
    else
        submissionTestActive = false
        darkSubmissionActive = false
        StopSubmissionLoop("测试：关闭黑暗屈从", true)
        submissionTestIgnoreZone = false
        if alertFrame and alertFrame.submissionTestPersistent then
            HideAlert()
        end
    end
end
SLASH_CHESSASSISTANTKNEELTEST1 = "/下跪测试"

-- 测试命令：模拟“军团镣铐”获得/消失（不依赖真实debuff与聊天事件）
SlashCmdList["CHESSASSISTANTLOCKTEST"] = function(msg)
    msg = string.lower(msg or "")
    if msg == "on" or msg == "1" or msg == "apply" or msg == "中" then
        DisableMovementKeys()
        return
    end
    if msg == "off" or msg == "0" or msg == "remove" or msg == "没" or msg == "无" then
        RestoreMovementKeys()
        return
    end

    -- 无参数：自动切换
    if shacklesKeysDisabled then
        RestoreMovementKeys()
    else
        DisableMovementKeys()
    end
end
SLASH_CHESSASSISTANTLOCKTEST1 = "/镣铐测试"