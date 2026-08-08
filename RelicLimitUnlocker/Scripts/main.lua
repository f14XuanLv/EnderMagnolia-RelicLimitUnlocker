-- 生命周期入口：PlayerController 在重新拥有（possess）一个 Pawn 时触发 ClientRestart。
--
-- 目标流程：
--   1. ClientRestart 收到 new_pawn。
--   2. 解包并确认 Pawn 有效，且属于 MAIN_CHARACTER_CLASS。
--   3. 只有确认进入实际游戏角色后，才创建新的 session。
--   4. 当前 session 内每隔 RETRY_DELAY_MS 轮询一次目标对象。
--   5. 再次进入其他存档并识别到新的目标 Pawn 时，新的 session 编号会使旧 session 失效。
local UEHelpers = require("UEHelpers")

local FN_CLIENT_RESTART = "/Script/Engine.PlayerController:ClientRestart"
local MAIN_CHARACTER_CLASS = "/Game/_Zion/Characters/p0000_Lilac/BP_p0000_Lilac.BP_p0000_Lilac_C"
local RETRY_DELAY_MS = 5000

-- 目标对象上的两个属性。
-- 只在当前值与目标值不一致时写入，避免每轮轮询重复写内存。
local USED_SLOT_COUNT = -999 -- 已使用槽位数，原始值 >= 0
local MAX_PASSIVE_COUNT = 150 -- 可佩戴遗物上限，原始值为 10

-- 每次识别到新的目标 Pawn 时递增。
-- 延迟回调携带创建它时的 session 编号；编号不一致时说明该回调已经过期。
local session = 0

-- RegisterHook 的参数可能是 RemoteUnrealParam/LocalUnrealParam，先取出实际 UObject。
local function unwrap(value)
    if not value then return nil end

    local ok, value_type = pcall(function() return value:type() end)
    if ok and (value_type == "RemoteUnrealParam" or value_type == "LocalUnrealParam") then
        return value:get()
    end

    return value
end

-- 内存写入的最小单元：先读属性，只有不符合预期时才调用 SetPropertyValue。
local function set_if_changed(passive, property_name, target_value)
    local current_value = passive:GetPropertyValue(property_name)
    if tostring(current_value) == tostring(target_value) then return end

    passive:SetPropertyValue(property_name, target_value)
    print(string.format("[RelicLimitUnlocker] %s: %s -> %s\n", property_name, tostring(current_value), tostring(target_value)))
end

-- 目标对象查找路径：
--   Pawn -> Controller -> PassiveComponent
--
-- 这里不缓存带动态编号的运行时 UObject，也不依赖对象编号或正则。
-- UEHelpers.GetPlayer() 每轮重新获取当前 Pawn；其内部可能通过 FindAllOf 查找 PlayerController。
-- 获取 Pawn 后，再通过 Pawn -> Controller -> PassiveComponent 直接定位目标组件。
local function patch(pawn)
    local controller = pawn.Controller
    if not controller or not controller:IsValid() then return end

    local passive = controller.PassiveComponent
    if not passive or not passive:IsValid() then return end

    -- 只修改两个目标属性；数值正确时只读不写。
    set_if_changed(passive, "UsedSlotCount", USED_SLOT_COUNT)
    set_if_changed(passive, "MaxPassiveCount", MAX_PASSIVE_COUNT)
end

-- 当前 session 的持续轮询。
-- ExecuteInGameThread 保证 UObject 访问和属性写入发生在游戏线程。
-- 这里只在闭包中保存 session 编号；Pawn 必须在每轮重新获取，避免持有运行时 UObject。
local function patch_session(current_session)
    ExecuteInGameThread(function()
        -- 新的 ClientRestart 已经创建了新 session，当前延迟回调直接作废。
        if current_session ~= session then return end

        local pawn = UEHelpers.GetPlayer()
        if pawn:IsValid() and pawn:IsA(MAIN_CHARACTER_CLASS) then
            patch(pawn)
        end

        -- 无论本轮是否发生写入，都继续维护当前 session。
        ExecuteInGameThreadWithDelay(RETRY_DELAY_MS, function()
            patch_session(current_session)
        end)
    end)
end

-- ClientRestart + 有效的目标 Pawn = 新 session 的生命周期入口。
-- DefaultPawn、标题界面 Pawn 或其他非主角 Pawn 不会创建 session，也不会启动轮询。
local function on_client_restart(_, new_pawn)
    local pawn = unwrap(new_pawn)
    if not pawn or not pawn:IsValid() or not pawn:IsA(MAIN_CHARACTER_CLASS) then return end

    session = session + 1
    patch_session(session)
end

RegisterHook(FN_CLIENT_RESTART, on_client_restart)
