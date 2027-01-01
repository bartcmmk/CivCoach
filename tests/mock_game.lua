-- A simulated Civ 5 world around the real mod file.
-- arg: rules.lua, CivCoach.lua, output file, calls file, [previous output]
dofile(arg[1]);                       -- RULES, TEXT
local calls = {};
local outFile, callsFile = arg[3], arg[4];
local FORBIDDEN = "forbidden call: ";
local violations = {};
local function forbid(what) violations[#violations + 1] = what; error(FORBIDDEN .. what); end

local function getterOnly(name)
	return name:match("^Get") or name:match("^Is") or name:match("^Has") or name:match("^Can")
		or name:match("^Calculate") or name:match("TurnsLeft$") or name == "MovesLeft" or name == "MaxMoves"
		or name == "Range" or name == "ExperienceNeeded" or name == "GrowthThreshold"
		or name == "FoodDifferenceTimes100" or name == "UpgradePrice" or name == "Units" or name == "Cities"
		or name == "Plot";
end

-- an object whose methods come from `def`, with harmless defaults by name
local function object(kind, def)
	return setmetatable({}, { __index = function(_, name)
		if type(name) ~= "string" then return nil; end
		if not getterOnly(name) then forbid(kind .. ":" .. name); end
		calls[kind .. ":" .. name] = true;
		local v = def[name];
		if type(v) == "function" then return v; end
		if v ~= nil then return function() return v; end; end
		if name:match("^Is") or name:match("^Has") or name:match("^Can") then return function() return false; end; end
		return function() return 0; end;
	end, __newindex = function() forbid("write to " .. kind); end });
end
local function list(t) return function() local i = 0; return function() i = i + 1; return t[i]; end; end; end

GameInfo = setmetatable({}, { __index = function(_, t)
	local rows = RULES[t] or error("no rules table " .. tostring(t));
	return setmetatable({}, { __call = function() local i = 0; return function() i = i + 1; return rows[i]; end; end,
		__index = function(_, k)
			for _, r in ipairs(rows) do if r.ID == k or r.Type == k then return r; end end
		end });
end });
Locale = { ConvertTextKey = function(k) return TEXT[k] or k; end };
local function id(t, ty) return GameInfo[t][ty].ID; end
GameDefines = { MAX_MAJOR_CIVS = 4, MAX_CIV_PLAYERS = 6, MOVE_DENOMINATOR = 60 };
YieldTypes = { YIELD_FOOD = 0, YIELD_PRODUCTION = 1, YIELD_GOLD = 2, YIELD_SCIENCE = 3, YIELD_CULTURE = 4, YIELD_FAITH = 5 };
ResourceUsageTypes = { RESOURCEUSAGE_BONUS = 0, RESOURCEUSAGE_STRATEGIC = 1, RESOURCEUSAGE_LUXURY = 2 };
DomainTypes = { DOMAIN_SEA = 0, DOMAIN_LAND = 2 };
ButtonPopupTypes = { BUTTONPOPUP_CHOOSEPOLICY = 7 };
CityAIFocusTypes = { NO_CITY_AI_FOCUS_TYPE = -1, CITY_AI_FOCUS_TYPE_FOOD = 0 };
MajorCivApproachTypes = { MAJOR_CIV_APPROACH_WAR = 0, MAJOR_CIV_APPROACH_FRIENDLY = 5, MAJOR_CIV_APPROACH_GUARDED = 3 };
InfluenceLevelTypes = { INFLUENCE_LEVEL_UNKNOWN = 0, INFLUENCE_LEVEL_EXOTIC = 1 };

local TURN = 87;
local W, H = 40, 25;
local cityPlots, plots = {}, {};
local function plotAt(x, y) return plots[(y % H) * W + (x % W) + 1]; end
for y = 0, H - 1 do for x = 0, W - 1 do
	local mineTile = x >= 8 and x <= 14 and y >= 8 and y <= 13;
	plots[#plots + 1] = object("Plot", { GetX = x, GetY = y,
		IsRevealed = x < 30, IsVisible = x < 20,             -- x >= 30 was never explored
		GetTerrainType = (x + y) % 5 == 0 and id("Terrains", "TERRAIN_PLAINS") or id("Terrains", "TERRAIN_GRASS"),
		IsHills = (x * y) % 7 == 3, IsMountain = x == 5 and y == 5, IsRiver = x == 11,
		GetFeatureType = (x + 2 * y) % 9 == 0 and id("Features", "FEATURE_FOREST") or -1,
		GetResourceType = (x == 10 and y == 11) and id("Resources", "RESOURCE_WINE") or (x == 31 and id("Resources", "RESOURCE_IRON")) or -1,
		GetNumResource = 1, GetRevealedOwner = mineTile and 0 or (x == 20 and 1 or -1), GetOwner = mineTile and 0 or -1,
		GetRevealedImprovementType = (x == 12 and y == 10) and id("Improvements", "IMPROVEMENT_FARM") or -1,
		GetRevealedRouteType = -1, CalculateYield = function(_, i) return i == 0 and 2 or (i == 1 and 1 or 0); end,
		IsCity = function() return cityPlots[x .. "," .. y] ~= nil; end,
		GetPlotCity = function() return cityPlots[x .. "," .. y]; end });
end end

local function city(cid, name, x, y, pop, owner)
	local lib, gran, mon = id("Buildings", "BUILDING_LIBRARY"), id("Buildings", "BUILDING_GRANARY"), id("Buildings", "BUILDING_MONUMENT");
	local worker = id("Units", "UNIT_WORKER");
	local scientist = id("Specialists", "SPECIALIST_SCIENTIST");
	local c = object("City", { GetID = cid, GetName = name, GetX = x, GetY = y, GetPopulation = pop, GetOwner = owner,
		IsCapital = cid == 1, FoodDifferenceTimes100 = 325, GetFood = 12, GrowthThreshold = 40, GetFoodTurnsLeft = 9,
		GetCurrentProductionDifferenceTimes100 = 1150, GetYieldRateTimes100 = function(_, y2) return 700 + 100 * y2; end,
		IsHasBuilding = function(_, b) return b == mon or (cid == 1 and b == lib); end,
		CanConstruct = function(_, b) return b == gran; end, GetBuildingProductionTurnsLeft = 6,
		CanTrain = function(_, u) return u == worker; end, GetUnitProductionTurnsLeft = 5,
		IsCanPurchase = function(_, _, _, u, b, p, y3) return y3 == 2 and (b == gran or u == worker); end,
		GetBuildingPurchaseCost = 340, GetUnitPurchaseCost = 310,
		GetNumSpecialistsAllowedByBuilding = function(_, b) return b == lib and 2 or 0; end,
		GetProductionNameKey = "TXT_KEY_BUILDING_GRANARY", GetProductionTurnsLeft = 6, GetOrderQueueLength = 1,
		GetNumCityPlots = 37, GetCityIndexPlot = function(_, i) return plotAt(x - 3 + i % 7, y - 3 + math.floor(i / 7)); end,
		IsWorkingPlot = function(_, p) return p:GetX() == x or p:GetY() == y; end,
		CanBuyPlotAt = function(_, px) return px == x - 3; end, GetBuyPlotCost = 85,
		GetReligiousMajority = -1, GetResourceDemanded = id("Resources", "RESOURCE_WINE"), GetStrengthValue = 1450,
		GetMaxHitPoints = 200, GetFocusType = -1, GetJONSCulturePerTurn = 4, Plot = function() return plotAt(x, y); end,
		GetSpecialistGreatPersonProgress = function(_, sp) return cid == 1 and sp == scientist and 33 or 0; end,
		GetSpecialistUpgradeThreshold = 100 });
	cityPlots[x .. "," .. y] = c;
	return c;
end

local function unit(uid, ty, x, y, extra)
	local d = { GetID = uid, GetName = TEXT[GameInfo.Units[ty].Description], GetUnitType = id("Units", ty), GetX = x, GetY = y,
		GetPlot = function() return plotAt(x, y); end, GetCurrHitPoints = 80, GetMaxHitPoints = 100, MovesLeft = 120, MaxMoves = 120,
		GetUpgradeUnitType = -1, GetBuildType = -1 };
	for k, v in pairs(extra or {}) do d[k] = v; end
	return object("Unit", d);
end

local techsKnown = {};
for _, t in ipairs(RULES.Technologies) do if t.GridX <= 2 then techsKnown[t.ID] = true; end end
local teamTechs = object("TeamTechs", { HasTech = function(_, t) return techsKnown[t] == true; end });
Teams = {};
for n = 0, 6 do
	Teams[n] = object("Team", { GetID = n, GetTeamTechs = teamTechs, IsHasMet = function(_, o) return o ~= 2; end,
		IsAtWar = function(_, o) return o == 5 or (n == 1 and o == 3) or (n == 3 and o == 1); end });
end

local rome = city(1, "Rome", 11, 10, 9, 0);
local port = city(2, "Antium's \"Port\" 100%", 14, 12, 4, 0);        -- awkward characters on purpose
local athens = city(1, "Athens", 20, 10, 11, 1);
local wine = id("Resources", "RESOURCE_WINE");

local function major(n, civType, leaderType, extra)
	local civ, leader = GameInfo.Civilizations[civType], GameInfo.Leaders[leaderType];
	local d = { GetID = n, GetTeam = n, IsAlive = true, GetCivilizationShortDescriptionKey = civ.ShortDescription,
		GetCivilizationType = civ.ID, GetLeaderType = leader.ID, GetHandicapType = id("HandicapInfos", "HANDICAP_EMPEROR"),
		GetScore = 300 + 40 * n, GetCurrentEra = 1, GetGold = 512, CalculateGoldRate = 7, GetMilitaryMight = 100 + 50 * n,
		GetRealPopulation = 100000 * (n + 1), CalculateTotalYield = 20 + n, CalculateGrossGold = 15, GetNumPlots = 30,
		GetLateGamePolicyTree = -1, GetCapitalCity = athens, GetApproachTowardsUsGuess = 3, GetInfluenceLevel = 1,
		Cities = list({}), Units = list({}), GetNumResourceAvailable = function(_, r) return r == wine and 2 or 0; end };
	for k, v in pairs(extra or {}) do d[k] = v; end
	return object("Player", d);
end

local pol = {};
for _, p in ipairs(RULES.Policies) do if p.Type == "POLICY_ARISTOCRACY" then pol[p.ID] = true; end end
local civilService, tradition = id("Technologies", "TECH_CIVIL_SERVICE"), id("PolicyBranchTypes", "POLICY_BRANCH_TRADITION");
local myUnits = {
	unit(10, "UNIT_WORKER", 11, 11),
	unit(11, "UNIT_ARCHER", 12, 10, { IsCombatUnit = true, GetBaseCombatStrength = 5, GetBaseRangedCombatStrength = 7, Range = 2,
		GetExperience = 12, ExperienceNeeded = 10, GetLevel = 1, IsPromotionReady = true,
		GetUpgradeUnitType = id("Units", "UNIT_COMPOSITE_BOWMAN"), UpgradePrice = 80 }),
};
Players = {
	[0] = major(0, "CIVILIZATION_ROME", "LEADER_AUGUSTUS", { GetCapitalCity = rome, GetNumCities = 2,
		GetCityByID = function(_, i) return i == 1 and rome or port; end, Cities = list({ rome, port }), Units = list(myUnits),
		GetExcessHappiness = -2, GetScience = 41, GetJONSCulture = 90, GetNextPolicyCost = 145, GetTotalJONSCulturePerTurn = 11,
		CanResearch = function(_, t) return not techsKnown[t]; end, GetResearchCost = 300, GetResearchTurnsLeft = 8,
		GetCurrentResearch = civilService, GetQueuePosition = function(_, t) return t == civilService and 0 or -1; end,
		HasPolicy = function(_, p) return pol[p] == true; end, CanAdoptPolicy = function(_, p) return not pol[p] and p < 6; end,
		IsPolicyBranchUnlocked = function(_, b) return b == tradition; end, IsTurnActive = true,
		GetStartingPlot = plotAt(11, 10), GetNumNotifications = 2, GetNotificationTurn = function(_, i) return TURN - i; end,
		GetNotificationStr = "Your workers can [COLOR_POSITIVE_TEXT]build[ENDCOLOR][NEWLINE]something",
		GetEspionageSpies = function() return { { Name = "Marcus", Rank = "TXT_KEY_SPY_RANK_0", State = "TXT_KEY_SPY_STATE_UNASSIGNED",
			CityX = -1, CityY = -1, TurnsLeft = -1 } }; end,
		GetTradeRoutes = function() return { { FromID = 0, ToID = 1, FromCityName = "Rome", ToCityName = "Athens", Domain = 2,
			FromGPT = 650, ToGPT = 300, FromScience = 200, TurnsLeft = 11 } }; end,
		GetTradeRoutesAvailable = function() return {}; end, GetTradeRoutesToYou = function() return {}; end,
		GetNumResourceTotal = function(_, r) return r == wine and 2 or 0; end }),
	[1] = major(1, "CIVILIZATION_GREECE", "LEADER_ALEXANDER", { Units = list({
		unit(1, "UNIT_WARRIOR", 16, 10), unit(2, "UNIT_SETTLER", 25, 10) }) }),      -- the settler stands in the fog
	[2] = major(2, "CIVILIZATION_EGYPT", "LEADER_RAMESSES"),                         -- not met
	[3] = major(3, "CIVILIZATION_CHINA", "LEADER_WU_ZETIAN"),
	[4] = object("Player", { GetID = 4, GetTeam = 4, IsAlive = true, IsMinorCiv = true, GetCivilizationShortDescriptionKey = "Zurich",
		GetAlly = 2, GetMinorCivFriendshipWithMajor = 22, GetFriendshipChangePerTurnTimes100 = -100, GetCapitalCity = athens, Units = list({}) }),
	[5] = object("Player", { GetID = 5, GetTeam = 5, IsAlive = true, GetCivilizationShortDescriptionKey = "Barbarians", IsBarbarian = true, Units = list({}) }),
};

local function none() return {}; end
Game = object("Game", { GetActivePlayer = 0, GetActiveTeam = 0, GetGameTurn = function() return TURN; end, GetTurnString = "360 BC",
	GetGameSpeedType = id("GameSpeeds", "GAMESPEED_STANDARD"), GetNumCitiesTechCostMod = 5,
	GetResourceUsageType = function(r) return GameInfo.Resources[r].ResourceUsage; end,
	GetAvailablePantheonBeliefs = function() return { 0, 1 }; end, GetAvailableFounderBeliefs = none,
	GetAvailableFollowerBeliefs = none, GetAvailableEnhancerBeliefs = none });
Map = object("Map", { GetNumPlots = W * H, GetPlotByIndex = function(i) return plots[i + 1]; end, GetPlot = plotAt,
	GetGridSize = function() return W, H; end, GetWorldSize = 3, IsWrapX = true });
UI = object("UI", { GetHeadSelectedCity = function() return nil; end, GetHeadSelectedUnit = function() return nil; end });
PreGame = object("PreGame", { IsVictory = true });
GetCityStateTraitText = function() return "Mercantile"; end;
GetActiveQuestToolTip = function() return "[ICON_BULLET]Wants [ICON_RES_WINE] Wine"; end;
include = function() end;

local handlers = {};
Events = setmetatable({}, { __index = function(_, n)
	return setmetatable({ Add = function(f) handlers[n] = f; end }, { __call = function() forbid("fired Events." .. n); end });
end });
Network = setmetatable({}, { __index = function(_, n) if n == "HasSentNetTurnComplete" then return function() return false; end; end forbid("Network." .. n); end });

local data, writes = {}, 0;
if arg[5] then dofile(arg[5]); data = STORE; end
Modding = { OpenUserData = function() return { GetValue = function(k) return data[k]; end,
	SetValue = function(k, v) assert(type(v) == "string"); writes = writes + 1; data[k] = v; end }; end };
local update;
ContextPtr = { SetUpdate = function(_, f) update = f; end };
print = function() end;

dofile(arg[2]);
local function run(frames) for _ = 1, frames do update(0.02); end end
run(600);
local first = writes;
handlers.SerialEventGameDataDirty(); run(600);        -- nothing changed: only bookkeeping may be rewritten
local second = writes - first;
TURN = TURN + 1; handlers.ActivePlayerTurnStart(); run(600);

if #violations > 0 then error("NOT READ-ONLY: " .. table.concat(violations, ", ")); end
local f = io.open(outFile, "wb");
f:write("STORE = {\n");
for k, v in pairs(data) do f:write(string.format("[%q] = %q,\n", k, v)); end
f:write("};\nWRITES = {", first, ",", second, "};\n");
f:close();
f = io.open(callsFile, "wb");
for k in pairs(calls) do f:write(k, "\n"); end
f:close();
