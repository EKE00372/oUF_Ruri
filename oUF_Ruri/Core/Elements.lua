local _, ns = ...
local C, F, G, T = unpack(ns)

local UnitAffectingCombat = UnitAffectingCombat
local GetRuneCooldown = GetRuneCooldown
local UnitIsConnected, UnitIsGhost = UnitIsConnected, UnitIsGhost
local CreateFrame = CreateFrame
local C_Timer_After = C_Timer.After
local C_UnitAuras_GetPlayerAuraBySpellID = C_UnitAuras.GetPlayerAuraBySpellID

-- 在施法條等元素的建立函式裡，self.Castbar 中的 self 指的是所屬框架，即頭像本身
-- 而在施法條、光環、副資源等元素的 PostUpdate 中，self 指的是施法條等元素自身
-- 為了防止搞混，PostUpdate 寫為 function(element, unit)
-- 如果在這裡需要調用頭像本身，element.__owner 快取時命名為 parentFrame

--===================================================--
-----------------    [[ General ]]    -----------------
--===================================================--

local function UpdateRaidTargetIndicator(self)
	local indicator = self.RaidTargetIndicator
	if indicator.PreUpdate then indicator:PreUpdate() end

	local unit = self.__unit
	local index = unit and GetRaidTargetIndex(unit)
	if type(index) == "nil" then
		indicator.Icon:SetText("")
		indicator:Hide()
	else
		indicator.Icon:SetFormattedText(indicator.iconFormat, index)
		indicator:Show()
	end

	if indicator.PostUpdate then return indicator:PostUpdate(index) end
end

T.CreateRaidTargetIndicator = function(parent, size, iconSize)
	-- 12.2 起，secret 團隊標記編號不能交給 oUF 的合圖裁切函式。
	if not hassecrettag then
		local texture = parent:CreateTexture(nil, "OVERLAY")
		texture:SetTexture(G.media.raidicon)
		texture:SetSize(size, size)
		return texture
	end

	local indicator = CreateFrame("Frame", nil, parent)
	indicator:SetSize(size, size)
	indicator:SetFrameLevel(parent:GetFrameLevel())
	local icon = indicator:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	icon:SetPoint("CENTER")
	-- 給文字排版留空間，避免內嵌圖示被截成省略號。
	icon:SetSize(size + 10, size + 10)
	icon:SetWordWrap(false)
	indicator.Icon = icon
	iconSize = iconSize or (size - 2)
	indicator.iconFormat = ("|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_%%d.blp:%d:%d|t"):format(iconSize, iconSize)
	indicator.Override = UpdateRaidTargetIndicator
	return indicator
end

-- [[ 通用的 multiplier postupdate ]] -- 

-- 建立著色背景與固定黑色底層
T.CreateMultiplierBG = function(element)
	local bg = element:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetTexture(G.media.blank)
	element.bg = bg

	bg:SetDrawLayer("BACKGROUND", 1)

	local shade = element:CreateTexture(nil, "BACKGROUND", nil, 0)
	shade:SetAllPoints(bg)
	shade:SetColorTexture(0, 0, 0, 1)
	element.bgShade = shade
end

local function UpdateMultiplierBG(element, color, r, g, b)
	if not element.bg then return end

	if color and color.GetRGB then
		element.bg:SetVertexColor(color:GetRGB())
	elseif r then
		element.bg:SetVertexColor(r, g, b)
	else
		return
	end

	-- 固定 alpha 與 RGB 分開設定，不對 secret 顏色做運算。
	element.bg:SetAlpha(.3)
end

local function PostUpdateColor_ElementMultiBGColor(element, color)
	UpdateMultiplierBG(element, color)
end

T.PostUpdateColor_MultiBGColor = function(element, unit, color, r, g, b)
	UpdateMultiplierBG(element, color, r, g, b)
end

--==================================================--
-----------------    [[ Health ]]    -----------------
--==================================================--

-- [[ 在背景更新血量漸變色 ]] --

local bgCurve = C_CurveUtil.CreateColorCurve()
	bgCurve:SetType(Enum.LuaCurveType.Linear)
	bgCurve:AddPoint(0.0, CreateColor(1, 0, 0))
	bgCurve:AddPoint(0.5, CreateColor(1, .8, .1))
	bgCurve:AddPoint(1.0, CreateColor(1, .8, .1))

T.PostUpdateHealth = function(element, unit)
	local disconnected = not UnitIsConnected(unit)
	local isGhost = UnitIsGhost(unit)
	if disconnected or isGhost then
		element.bg:SetVertexColor(0.3, 0.3, 0.3)
	else
		local color = UnitHealthPercent(unit, true, bgCurve)
		element.bg:SetVertexColor(color:GetRGB())
	end
end

-- [[ 戰鬥狀態隱藏休息指示器 ]] --

T.PostUpdateRestingIndicator = function(self, event, unit)
	if unit and unit ~= self.__unit then return end

	local element = self.RestingIndicator
	if not element then return end

	if IsResting() and (not UnitAffectingCombat(self.__unit)) then
		element:Show()
	else
		element:Hide()
	end
end

-- [[ 吸收盾 ]] --

local function SkinHealthAbsorbBar(bar, texture, r, g, b, a, tiled, blendMode)
	bar:SetStatusBarColor(r, g, b, a)

	local statusTexture = bar:GetStatusBarTexture()
	local addressMode = (tiled and "REPEAT") or "CLAMP"	-- 必須 REPEAT，只設定 SetHorizTile/SetVertTile 只會拉伸材質
	statusTexture:SetTexture(texture, addressMode, addressMode)
	statusTexture:SetHorizTile(tiled)
	statusTexture:SetVertTile(tiled)
	if blendMode then
		statusTexture:SetBlendMode(blendMode)
	end

	bar:SetMinMaxValues(0, 1)
	bar:SetValue(0)
	bar:EnableMouse(false)
end

-- 將 Health.DamageAbsorb 獲取的吸收盾數值同步給自訂的 OverDamageAbsorb，避免重複執行 prediction 查詢，節省資源
local function PostUpdateHealthPrediction(element, unit, cur, max, lossPerc)
	if element.__ruriPostUpdate then
		element.__ruriPostUpdate(element, unit, cur, max, lossPerc)
	end

	-- 限制 oUF Health calculator 取得的盾量上限為最大血量
	local overAbsorb = element.OverDamageAbsorb
	local amount = element.values:GetDamageAbsorbs()
	overAbsorb:SetMinMaxValues(0, max)
	overAbsorb:SetValue(amount)
end

-- [[ 吸收盾 ]] --

--創建時，增加一個是否創建治療吸收盾的判斷值

T.CreateHealthPrediction = function(self, createHealAbsorb)
	local Health = self.Health
	if not Health then return end

	-- 設定 Health calculator 對傷害吸收與治療吸收的截斷方式，吸收盾最多只到最大血量，治療吸收盾最多只到當前血量
	Health.damageAbsorbClampMode = Enum.UnitDamageAbsorbClampMode.MaximumHealth
	if createHealAbsorb then
		Health.healAbsorbClampMode = Enum.UnitHealAbsorbClampMode.CurrentHealth
	end

	local isVertical = F.IsAny(self.mystyle, "VL", "VR")
	local healthTexture = Health:GetStatusBarTexture()
	local frameLevel = Health:GetFrameLevel()

	-- 傷害吸收盾

	-- 顯示邏輯：
	-- 吸收盾：實際血量未滿時，盾先從血量往前長，形成有效血量條
	-- 溢出傷害吸收盾：有效血量 (血量+盾量) > 最大血量，溢出的盾從當前血量的位置往回長
	-- 舉例：
	-- 目前血量 80%、吸收盾數值為 50% 最大血量
	-- DamageAbsorbClip：由 80% 向 130% 填充，裁切後顯示 80%～100%，顯示長度為最大血量的 20%
	-- OverDamageAbsorbClip：由 100% 反向填充至 50%，裁切後顯示 50%～80%，顯示長度為最大血量的 30%

	local DamageAbsorbClip = CreateFrame("Frame", nil, Health)
	DamageAbsorbClip:SetAllPoints(Health)
	DamageAbsorbClip:SetFrameLevel(frameLevel + 1)
	DamageAbsorbClip:EnableMouse(false)
	DamageAbsorbClip:SetClipsChildren(true)

	local DamageAbsorb = F.CreateStatusbar(DamageAbsorbClip, nil, "ARTWORK")
	DamageAbsorb:SetFrameLevel(DamageAbsorbClip:GetFrameLevel() + 1)
	SkinHealthAbsorbBar(DamageAbsorb, G.media.absorb, .45, .8, .45, .6, true, "ADD")

	local OverDamageAbsorbClip = CreateFrame("Frame", nil, Health)
	OverDamageAbsorbClip:SetFrameLevel(frameLevel + 2)
	OverDamageAbsorbClip:EnableMouse(false)
	OverDamageAbsorbClip:SetClipsChildren(true)

	local OverDamageAbsorb = F.CreateStatusbar(OverDamageAbsorbClip, nil, "ARTWORK")
	OverDamageAbsorb:SetAllPoints(Health)
	OverDamageAbsorb:SetFrameLevel(OverDamageAbsorbClip:GetFrameLevel() + 1)
	OverDamageAbsorb:SetReverseFill(true)
	SkinHealthAbsorbBar(OverDamageAbsorb, G.media.absorb, .5, .9, .6, .5, true, "ADD")

	-- 治療吸收盾

	local HealAbsorb, OverHealAbsorbIndicator
	if createHealAbsorb then
		-- 從目前血量端點反向覆蓋血量
		HealAbsorb = F.CreateStatusbar(Health, nil, "ARTWORK")
		HealAbsorb:SetFrameLevel(frameLevel + 4)
		HealAbsorb:SetReverseFill(true)
		SkinHealthAbsorbBar(HealAbsorb, G.media.blank, 0, .8, 1, .5, false)

		-- 治療吸收大於當前血量時，在零血量端顯示溢出提示
		OverHealAbsorbIndicator = HealAbsorb:CreateTexture(nil, "OVERLAY")
		OverHealAbsorbIndicator:SetTexture("Interface\\RaidFrame\\Absorb-Overabsorb")
		OverHealAbsorbIndicator:SetBlendMode("ADD")
		OverHealAbsorbIndicator:SetDesaturated(true)
		OverHealAbsorbIndicator:SetVertexColor(0, .8, 1)
		OverHealAbsorbIndicator:SetAlpha(0)
	end

	if isVertical then
		DamageAbsorb:SetOrientation("VERTICAL")
		DamageAbsorb:SetPoint("LEFT", Health, "LEFT")
		DamageAbsorb:SetPoint("RIGHT", Health, "RIGHT")
		DamageAbsorb:SetPoint("BOTTOM", healthTexture, "TOP")

		OverDamageAbsorb:SetOrientation("VERTICAL")
		OverDamageAbsorbClip:SetPoint("BOTTOMLEFT", Health, "BOTTOMLEFT")
		OverDamageAbsorbClip:SetPoint("TOPRIGHT", healthTexture, "TOPRIGHT")

		if HealAbsorb then
			HealAbsorb:SetOrientation("VERTICAL")
			HealAbsorb:SetPoint("LEFT", Health, "LEFT")
			HealAbsorb:SetPoint("RIGHT", Health, "RIGHT")
			HealAbsorb:SetPoint("TOP", healthTexture, "TOP")

			-- 用 SetTexCoord 重新映射四角座標，SetRotation 旋轉非正方形材質可能顯示異常
			OverHealAbsorbIndicator:SetTexCoord(0, 1, 1, 1, 0, 0, 1, 0)
			OverHealAbsorbIndicator:SetPoint("BOTTOMLEFT", Health, "BOTTOMLEFT")
			OverHealAbsorbIndicator:SetPoint("BOTTOMRIGHT", Health, "BOTTOMRIGHT")
			OverHealAbsorbIndicator:SetHeight(6)
		end
	else
		DamageAbsorb:SetPoint("TOP", Health, "TOP")
		DamageAbsorb:SetPoint("BOTTOM", Health, "BOTTOM")
		DamageAbsorb:SetPoint("LEFT", healthTexture, "RIGHT")

		OverDamageAbsorbClip:SetPoint("TOPLEFT", Health, "TOPLEFT")
		OverDamageAbsorbClip:SetPoint("BOTTOMRIGHT", healthTexture, "BOTTOMRIGHT")

		if HealAbsorb then
			HealAbsorb:SetPoint("TOP", Health, "TOP")
			HealAbsorb:SetPoint("BOTTOM", Health, "BOTTOM")
			HealAbsorb:SetPoint("RIGHT", healthTexture, "RIGHT")

			OverHealAbsorbIndicator:SetPoint("TOPLEFT", Health, "TOPLEFT")
			OverHealAbsorbIndicator:SetPoint("BOTTOMLEFT", Health, "BOTTOMLEFT")
			OverHealAbsorbIndicator:SetWidth(6)
		end
	end

	Health.DamageAbsorb = DamageAbsorb
	Health.OverDamageAbsorb = OverDamageAbsorb
	if HealAbsorb then
		Health.HealAbsorb = HealAbsorb
		Health.OverHealAbsorbIndicator = OverHealAbsorbIndicator
	end
	-- 自製的溢出吸收盾，顯示精確長度，而非原生只有 Spark
	if Health.PostUpdate ~= PostUpdateHealthPrediction then
		Health.__ruriPostUpdate = Health.PostUpdate
		Health.PostUpdate = PostUpdateHealthPrediction
	end
end

--==================================================================--
------------------    [[ Resource: Post update ]]    -----------------
--==================================================================--

-- [[ 特殊能量文本 ]] --

local function PostUpdateAltPower(element, unit, cur)
	element.value:SetText(cur)
end

-- [[ 酒池文本 ]] --

local function PostUpdateStagger(element, cur)
	element.value:SetText(F.NumberAbbrValue(cur))
end

-- [[ 玩家資源布局更新 ]] --

-- 獲得職業資源排序
local function GetPlayerResourceOffsets(self)
	-- 坦克資源判斷
	local tankResource = self.TankResource
	local rows = tankResource and tankResource.rechargeBar:IsShown() and 1 or 0

	-- 職業資源判斷
	local classPower = self.ClassPower or self.Runes or self.Essence
	local hasClassResource =
		(classPower and classPower[1]:IsShown()) or
		(self.Stagger and self.Stagger:IsShown()) or
		(self.AdditionalPower and self.AdditionalPower:IsShown())

	-- 資源總數
	if hasClassResource then
		rows = rows + 1
	end

	-- 位置偏移
	local firstOffset = C.PPOffset
	local classOffset = (rows == 2 and C.PPOffset*2 + C.PPHeight) or firstOffset
	local auraOffset = C.PPOffset*(rows + 1) + C.PPHeight*rows

	return firstOffset, classOffset, auraOffset
end

-- 視目前副資源的顯示層數，更新玩家減益光環位置
T.UpdatePlayerDebuffsPosition = function(element, auraOffset)
	local parentFrame = element.__owner

	auraOffset = auraOffset or select(3, GetPlayerResourceOffsets(parentFrame))

	element:ClearAllPoints()

	-- AuraButton 背景向外擴 1px；分隔軸補足間距，另一軸則對齊狀態條邊緣。
	if parentFrame.mystyle == "VL" then
		element:SetPoint("BOTTOMLEFT", parentFrame.Health, "BOTTOMRIGHT", auraOffset + 1, 1)
	else
		element:SetPoint("BOTTOMLEFT", parentFrame.Health, "TOPLEFT", 1, auraOffset + 1)
	end
end

-- 更新職業資源位置
local function UpdateClassPowerPosition(element, classPowerOffset)
	local parentFrame = element.__owner
	local bar = element[1]
	local style = parentFrame.mystyle

	bar:ClearAllPoints()
	if style == "BPP" then
		bar:SetPoint("TOPLEFT", parentFrame.Power, "BOTTOMLEFT", 0, -4)
		return
	end

	classPowerOffset = classPowerOffset or select(2, GetPlayerResourceOffsets(parentFrame))
	if style == "VL" then
		bar:SetPoint("BOTTOMLEFT", parentFrame, "BOTTOMRIGHT", classPowerOffset, 0)
	else
		bar:SetPoint("BOTTOMLEFT", parentFrame, "TOPLEFT", 0, classPowerOffset)
	end
end

-- 更新職業資源內部豆子排列
local function UpdateClassPowerBars(element, max)
	if max <= 0 then return end

	local parentFrame = element.__owner
	local style = parentFrame.mystyle

	for i = 1, max do
		local bar = element[i]

		bar:ClearAllPoints()

		if style == "VL" then
			bar:SetOrientation("VERTICAL")
			bar:SetSize(C.PPHeight, (C.PWidth - (max-1)*C.PPOffset)/max)

			if i > 1 then
				bar:SetPoint("BOTTOM", element[i-1], "TOP", 0, C.PPOffset)
			end
		elseif style == "BPP" then
			bar:SetSize((C.PlayerPlateWidth - (max-1)*C.PPOffset)/max, C.PPHeight)

			if i > 1 then
				bar:SetPoint("LEFT", element[i-1], "RIGHT", C.PPOffset, 0)
			end
		else
			bar:SetSize((C.PWidth - (max-1)*C.PPOffset)/max, C.PPHeight)

			if i > 1 then
				bar:SetPoint("LEFT", element[i-1], "RIGHT", C.PPOffset, 0)
			end
		end
	end

	UpdateClassPowerPosition(element)
end

-- 更新坦克資源位置
local function UpdateTankResourcePosition(element, tankResourceOffset)
	local parentFrame = element.__owner
	local bar = element[1]
	local style = parentFrame.mystyle
	tankResourceOffset = tankResourceOffset or GetPlayerResourceOffsets(parentFrame)

	bar:ClearAllPoints()

	if style == "VL" then
		bar:SetPoint("BOTTOMLEFT", parentFrame, "BOTTOMRIGHT", tankResourceOffset, 0)
	else
		bar:SetPoint("BOTTOMLEFT", parentFrame, "TOPLEFT", 0, tankResourceOffset)
	end
end

-- 坦克資源兩個充能格與恢復條固定按 1:1:2 排列
local function UpdateTankResourceBars(element)
	local parentFrame = element.__owner
	local charge1 = element[1]
	local charge2 = element[2]
	local rechargeBar = element.rechargeBar
	local unitLength = (C.PWidth - 2*C.PPOffset) / 4

	charge1:ClearAllPoints()
	charge2:ClearAllPoints()
	rechargeBar:ClearAllPoints()

	if parentFrame.mystyle == "VL" then
		charge1:SetOrientation("VERTICAL")
		charge2:SetOrientation("VERTICAL")
		rechargeBar:SetOrientation("VERTICAL")

		charge1:SetSize(C.PPHeight, unitLength)
		charge2:SetSize(C.PPHeight, unitLength)
		rechargeBar:SetSize(C.PPHeight, unitLength*2)

		charge2:SetPoint("BOTTOM", charge1, "TOP", 0, C.PPOffset)
		rechargeBar:SetPoint("BOTTOM", charge2, "TOP", 0, C.PPOffset)
	else
		charge1:SetSize(unitLength, C.PPHeight)
		charge2:SetSize(unitLength, C.PPHeight)
		rechargeBar:SetSize(unitLength*2, C.PPHeight)

		charge2:SetPoint("LEFT", charge1, "RIGHT", C.PPOffset, 0)
		rechargeBar:SetPoint("LEFT", charge2, "RIGHT", C.PPOffset, 0)
	end

	UpdateTankResourcePosition(element)
end

-- 更新單條職業資源位置
local function UpdateSingleResourceLayout(element, resourceOffset)
	local parentFrame = element.__owner

	resourceOffset = resourceOffset or select(2, GetPlayerResourceOffsets(parentFrame))

	element:ClearAllPoints()

	if parentFrame.mystyle == "VL" then
		element:SetWidth(C.PPHeight)
		element:SetOrientation("VERTICAL")
		element:SetPoint("BOTTOMLEFT", parentFrame.Health, "BOTTOMRIGHT", resourceOffset, 0)
		element:SetPoint("TOPLEFT", parentFrame.Health, "TOPRIGHT", resourceOffset, 0)
	else
		element:SetHeight(C.PPHeight)
		element:SetOrientation("HORIZONTAL")
		element:SetPoint("BOTTOMLEFT", parentFrame.Health, "TOPLEFT", 0, resourceOffset)
		element:SetPoint("BOTTOMRIGHT", parentFrame.Health, "TOPRIGHT", 0, resourceOffset)
	end
end

local function ForceUpdateResource(element)
	if element and element.ForceUpdate then
		element:ForceUpdate()
	end
end

-- 同步 element 狀態後，使用同一份 offset 更新全部資源與光環位置。
local function UpdateResourceLayout(self)
	ForceUpdateResource(self.TankResource)
	ForceUpdateResource(self.ClassPower)
	ForceUpdateResource(self.AdditionalPower)
	ForceUpdateResource(self.Runes)
	ForceUpdateResource(self.Essence)
	ForceUpdateResource(self.Stagger)

	local tankResourceOffset, classPowerOffset, auraOffset = GetPlayerResourceOffsets(self)

	if self.TankResource then UpdateTankResourcePosition(self.TankResource, tankResourceOffset) end
	if self.ClassPower then UpdateClassPowerPosition(self.ClassPower, classPowerOffset) end
	if self.AdditionalPower then UpdateSingleResourceLayout(self.AdditionalPower, classPowerOffset) end
	if self.Runes then UpdateClassPowerPosition(self.Runes, classPowerOffset) end
	if self.Essence then UpdateClassPowerPosition(self.Essence, classPowerOffset) end
	if self.Stagger then UpdateSingleResourceLayout(self.Stagger, classPowerOffset) end
	if self.Debuffs then T.UpdatePlayerDebuffsPosition(self.Debuffs, auraOffset) end
end

-- 合併同一批 visibility callback，並避免 ForceUpdate 期間重入
local playerResourceLayoutQueued
local function QueueResourceLayoutUpdate(self)
	if playerResourceLayoutQueued then return end
	playerResourceLayoutQueued = true

	C_Timer_After(0.1, function()
		UpdateResourceLayout(self)
		playerResourceLayoutQueued = nil
	end)
end

local function PostResourceVisibility(element)
	QueueResourceLayoutUpdate(element.__owner)
end

T.InitializeResourceLayout = QueueResourceLayoutUpdate

-- [[ 職業資源顏色 ]] --

-- 分段資源共用背景染色；連擊點可在同一輪覆寫普通／滿豆前景色。
local function PostUpdateClassResourceColor(element, color, overrideForeground)
	if not color then return end

	local r, g, b = color:GetRGB()
	for i = 1, #element do
		local bar = element[i]
		if overrideForeground then
			bar:SetStatusBarColor(r, g, b)
		end
		local bg = bar.bg
		local mu = bg.multiplier
		bg:SetVertexColor(r * mu, g * mu, b * mu)
	end
end

-- 連擊點顏色
local cpColor = {
	CreateColor(1, .7, .1),
	CreateColor(1, .95, .4), -- 滿豆
}

-- 更新連擊點顏色
local function PostUpdateClassPowerColor(element, color)
	if not color then return end

	-- oUF 先換色再更新數值，以公開配色物件識別連擊點，避免載具切換沿用舊資源狀態。
	local isComboPoints = (color == element.__owner.colors.power.COMBO_POINTS)
	if isComboPoints then
		color = element.__comboPointColor or cpColor[1]
		element.__comboPointColor = color
	else
		element.__comboPointColor = nil
	end

	PostUpdateClassResourceColor(element, color, isComboPoints)
end

-- 更新連擊點狀態與排列
local function PostUpdateClassPower(element, cur, max, hasCurChanged, hasMaxChanged, powerType)
	if not max or not cur then return end

	-- oUF 回傳順序為 cur, max, hasCurChanged, hasMaxChanged, powerType。
	-- 只在最大豆子數變化時重排，避免登入後等到數量變化才修正位置。
	if hasMaxChanged then
		UpdateClassPowerBars(element, max)
	end

	if powerType == "COMBO_POINTS" then
		local color = cpColor[(max > 0 and cur == max) and 2 or 1]
		if color ~= element.__comboPointColor then
			element.__comboPointColor = color
			PostUpdateClassPowerColor(element, element.__owner.colors.power.COMBO_POINTS)
		end
	end
end

-- 靈魂碎片
local function PostUpdateSoulFragments(element, cur, max, hasCurChanged, hasMaxChanged, powerType)
	PostUpdateClassPower(element, cur, max, hasCurChanged, hasMaxChanged, powerType)

	local value = element.value
	if powerType ~= "SOUL_FRAGMENTS" then
		value:SetText(nil)
		return
	end

	-- 從光環層數取得靈魂碎片數量
	local auraInfo
	if C_UnitAuras_GetPlayerAuraBySpellID(Constants.UnitPowerSpellIDs.VOID_METAMORPHOSIS_SPELL_ID) then
		auraInfo = C_UnitAuras_GetPlayerAuraBySpellID(Constants.UnitPowerSpellIDs.SILENCE_THE_WHISPERS_SPELL_ID)
	else
		auraInfo = C_UnitAuras_GetPlayerAuraBySpellID(Constants.UnitPowerSpellIDs.DARK_HEART_SPELL_ID)
	end

	value:SetText((auraInfo and auraInfo.applications) or 0)
	value:SetTextColor(element[1]:GetStatusBarColor())
end

-- [[ 符文 ]] --

local function OnUpdateRunes(element, elapsed)
	local duration = element.duration + elapsed
	element.duration = duration
	element:SetValue(duration)

	local timerElapsed = element.timerElapsed + elapsed
	if timerElapsed < .1 then
		element.timerElapsed = timerElapsed
		return
	end

	element.timerElapsed = 0
	local timer = element.timer
	local remain = element.runeDuration - duration
	if remain > 0 then
		timer:SetFormattedText("%d", remain + .5)
	else
		timer:SetText(nil)
	end
end

-- [[ 符文更新 ]] --

local function PostUpdateRunes(element, runemap)
	for index, runeID in next, runemap do
		-- 把符文整段搬過來
		local rune = element[index]
		local start, duration, runeReady = GetRuneCooldown(runeID)
		if rune:IsShown() then
			if runeReady then
				--rune:SetAlpha(1)
				rune:SetScript("OnUpdate", nil)
				rune.timerElapsed = nil
				rune.timer:SetText(nil)
			elseif start then
				--rune:SetAlpha(.6)
				rune.runeDuration = duration
				rune.timerElapsed = .5
				rune:SetScript("OnUpdate", OnUpdateRunes)
				OnUpdateRunes(rune, 0)
			end
		end
	end

	local parentFrame = element.__owner
	if parentFrame.mystyle ~= "BPP" then
		-- oUF Runes 沒有 PostVisibility；只在整組顯隱改變時重排玩家資源與減益。
		local isShown = element[1]:IsShown()
		if element.__ruriShown ~= isShown then
			element.__ruriShown = isShown
			QueueResourceLayoutUpdate(parentFrame)
		end
	end
end

--======================================================================--
------------------    [[ Resource: Create elements ]]    -----------------
--======================================================================--

-- [[ 職業資源 ]] --

T.CreateClassPower = function(self, unit)
	if not F.IsAny(G.myClass, "DEATHKNIGHT", "DEMONHUNTER", "DRUID", "EVOKER", "HUNTER", "MAGE", "MONK", "PALADIN", "ROGUE", "SHAMAN", "WARLOCK") then return end
	
	local isDK = G.myClass == "DEATHKNIGHT"
	local isDemonHunter = G.myClass == "DEMONHUNTER"
	local isEVOKER = G.myClass == "EVOKER"
	-- 同一個 player 可同時顯示在主玩家框與 BPP，後者需要獨立的全域框體名。
	local namePrefix = G.addon..unit..(self.mystyle == "BPP" and "_PlayerPlate" or "")
	-- DK 與自製 Essence 固定建立六格；官方 ClassPower 需要十格容納漩渦武器。
	local maxPoint = ((isDK or isEVOKER) and 6) or 10
	
	local ClassPower = {}
	
	for i = 1, maxPoint do
		ClassPower[i] = F.CreateStatusbar(self, namePrefix.."_ClassPowerBar"..i, "ARTWORK", nil, nil, 1, 1, 0, 1)
		ClassPower[i].border = F.CreateSD(ClassPower[i], ClassPower[i], 4)
		ClassPower[i]:SetFrameLevel(self:GetFrameLevel() + 2)
		
		-- 背景
		ClassPower[i].bg = ClassPower[i]:CreateTexture(nil, "BACKGROUND")
		ClassPower[i].bg:SetAllPoints()
		ClassPower[i].bg:SetTexture(G.media.blank)
		ClassPower[i].bg.multiplier = .3
		
		-- 只有 DK 符文需要在資源條上顯示冷卻秒數。
		if isDK then
			ClassPower[i].timer = F.CreateText(ClassPower[i], "OVERLAY", G.Font, G.NameFS, G.FontFlag, "CENTER")
			ClassPower[i].timer:SetPoint("CENTER", 0, 0)
		end
	end
	
	ClassPower.__owner = self
	ClassPower.PostUpdateColor = PostUpdateClassResourceColor
	UpdateClassPowerBars(ClassPower, maxPoint)
	
	if isDK then
		ClassPower.colorSpec = true
		ClassPower.sortOrder = "asc"
		self.Runes = ClassPower
		self.Runes.PostUpdate = PostUpdateRunes
	elseif isEVOKER then
		self.Essence = ClassPower
		self.Essence.color = CreateColor(0.02, 0.9, 0.9)
		self.Essence.updateInterval = .1
		self.Essence.MaxChangeUpdate = UpdateClassPowerBars
		if self.mystyle ~= "BPP" then
			self.Essence.PostVisibility = PostResourceVisibility
		end
	else
		self.ClassPower = ClassPower
		self.ClassPower.PostUpdateColor = PostUpdateClassPowerColor
		if self.mystyle ~= "BPP" then
			self.ClassPower.PostVisibility = PostResourceVisibility
		end

		if isDemonHunter and self.mystyle ~= "BPP" then
			ClassPower.value = F.CreateText(ClassPower[1], "OVERLAY", G.Font, G.NameFS, G.FontFlag, "RIGHT")
			ClassPower.value:SetPoint("RIGHT", self.Power.value, "LEFT", -C.PPOffset, 0)
			self.ClassPower.PostUpdate = PostUpdateSoulFragments
		else
			self.ClassPower.PostUpdate = PostUpdateClassPower
		end
	end
end

-- [[ 額外能量：暗牧鳥德元薩的法力 ]] --

T.CreateAddPower = function(self, unit)
	if not F.IsAny(G.myClass, "DRUID", "SHAMAN", "PRIEST") then return end
	
	-- 創建一個條
	local AddPower = F.CreateStatusbar(self, G.addon..unit.."_AddPowerBar", "ARTWORK", nil, nil, 1, 1, 0, 1)
	AddPower:SetFrameLevel(self:GetFrameLevel() + 2)
	AddPower.__owner = self
	UpdateSingleResourceLayout(AddPower)
	
	-- 選項
	AddPower.colorPower = true
	-- 背景
	T.CreateMultiplierBG(AddPower)
	-- 陰影
	AddPower.border = F.CreateSD(AddPower, AddPower, 4)
	-- 註冊到ouf
	self.AdditionalPower = AddPower
	self.AdditionalPower.PostUpdateColor = PostUpdateColor_ElementMultiBGColor
	self.AdditionalPower.PostVisibility = PostResourceVisibility
	-- 文本
	self.AdditionalPower.value = F.CreateText(self.AdditionalPower, "OVERLAY", G.Font, G.NameFS, G.FontFlag, "LEFT")
end

-- [[ 特殊能量 ]] --

T.CreateAltPowerBar = function(self, unit)
	local AltPower = F.CreateStatusbar(self, G.addon..unit.."_AltPowerBar", "ARTWORK", nil, nil, 1, 1, 0, 1)
	AltPower:SetFrameLevel(self:GetFrameLevel() + 2)
	
	-- 根據樣式創建條
	if self.mystyle == "H" then
		AltPower:SetHeight(C.PPHeight)
		AltPower:SetPoint("TOPLEFT", self.Power, "BOTTOMLEFT", 0, -C.PPOffset)
		AltPower:SetPoint("TOPRIGHT", self.Power, "BOTTOMRIGHT", 0, -C.PPOffset)
	else
		AltPower:SetWidth(C.PPHeight)
		AltPower:SetOrientation("VERTICAL")
		-- 垂直模式分別在左右兩側
		if self.mystyle == "VL" then
			AltPower:SetPoint("TOPRIGHT", self.Power, "TOPLEFT", -C.PPOffset, 0)
			AltPower:SetPoint("BOTTOMRIGHT", self.Power, "BOTTOMLEFT", -C.PPOffset, (C.PWidth - C.TOTWidth))
		elseif  self.mystyle == "VR" then
			AltPower:SetPoint("TOPLEFT", self.Power, "TOPRIGHT", C.PPOffset, 0)
			AltPower:SetPoint("BOTTOMLEFT", self.Power, "BOTTOMRIGHT", C.PPOffset, (C.PWidth - C.TOTWidth))
		end
	end
	
	-- 背景
	AltPower.bg = F.CreateBD(AltPower, AltPower, 1, .15, .15, .15, .6, 1)
	-- 陰影
	AltPower.border = F.CreateSD(AltPower, AltPower, 4)
	-- 註冊到ouf
	self.AlternativePower = AltPower
	self.AlternativePower.PostUpdate = PostUpdateAltPower
	-- 文本
	self.AlternativePower.value = F.CreateText(self.AlternativePower, "OVERLAY", G.Font, G.NameFS, G.FontFlag, "CENTER")
end

-- [[ 酒池 ]] --

T.CreateStagger = function(self, unit)
	if G.myClass ~= "MONK" then return end
	
	local Stagger = F.CreateStatusbar(self, G.addon..unit.."_StaggerBar", "ARTWORK", nil, nil, 1, 1, 0, 1)
	Stagger:SetFrameLevel(self:GetFrameLevel() + 2)
	Stagger.__owner = self
	UpdateSingleResourceLayout(Stagger)
	
	-- 背景
	T.CreateMultiplierBG(Stagger)
	-- 陰影
	Stagger.border = F.CreateSD(Stagger, Stagger, 4)
	-- 文本
	Stagger.value = F.CreateText(Stagger, "OVERLAY", G.Font, G.NameFS, G.FontFlag, nil)
	if self.mystyle == "VL" then
		Stagger.value:SetPoint("BOTTOMRIGHT", self.Power, "BOTTOMLEFT", -C.PPOffset, (G.NameFS + 2)*2)
		Stagger.value:SetJustifyH("RIGHT")
	else
		Stagger.value:SetPoint("CENTER", Stagger, 0, 0)
		Stagger.value:SetJustifyH("CENTER")
	end
	
	self.Stagger = Stagger
	self.Stagger.PostUpdate = PostUpdateStagger
	self.Stagger.PostUpdateColor = PostUpdateColor_ElementMultiBGColor
	self.Stagger.PostVisibility = PostResourceVisibility
end

-- [[ 坦克資源 ]] --

T.CreateTankResource = function(self, unit)
	-- 只為可能擁有坦克資源的職業建立框架，是否顯示交給 oUF_TankResource 判斷
	if not F.IsAny(G.myClass, "MONK", "PALADIN", "DEMONHUNTER", "WARRIOR", "DRUID") then return end

	local TankResource = {}
	local maxLength = 3

    for i = 1, maxLength do
		TankResource[i] = F.CreateStatusbar(self, G.addon..unit.."_TankResourceBar"..i, "ARTWORK", nil, nil, 1, 1, 0, 1)
		TankResource[i].border = F.CreateSD(TankResource[i], TankResource[i], 4)
		TankResource[i]:SetFrameLevel(self:GetFrameLevel() + 2)
		
		-- 背景
		TankResource[i].bg = TankResource[i]:CreateTexture(nil, "BACKGROUND")
		TankResource[i].bg:SetAllPoints()
		TankResource[i].bg:SetTexture(G.media.blank)
		TankResource[i].bg.multiplier = .3

	end
	TankResource.rechargeBar = TankResource[maxLength]

	-- 四捨五入與符文一致；9.5 秒起會取整為 10 或以上，因此不顯示。
	local formatter = C_StringUtil.CreateNumericRuleFormatter()
	formatter:AddBreakpoint({threshold = 0, step = 1, rounding = Enum.NumericRuleFormatRounding.Nearest, format = "%d"})
	formatter:AddBreakpoint({threshold = 9.5, format = ""})

	local time = F.CreateText(TankResource.rechargeBar, "OVERLAY", G.Font, G.NameFS, G.FontFlag, "CENTER")
	time:SetPoint("CENTER", 0, 0)
	time:SetText("")
	time.binding = C_DurationUtil.CreateDurationTextBinding()
	time.binding:SetFontString(time)
	time.binding:SetFormatter(formatter)
	time.binding:SetExpiredText("")
	time.binding:SetZeroDurationText("")
	time.binding:SetUpdateInterval(.1)
	time.binding:SetEnabled(false)
	TankResource.Time = time

	TankResource.__owner = self
	TankResource.PostVisibility = PostResourceVisibility
	UpdateTankResourceBars(TankResource)

	-- 建立後先隱藏，等 oUF_TankResource 接管顯示
	for i = 1, #TankResource do
		TankResource[i]:Hide()
	end

    -- 註冊到 oUF
    self.TankResource = TankResource
end
