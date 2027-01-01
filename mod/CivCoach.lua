-- Civ Coach: read-only exporter.
--
-- Reads what the active player can see and stores it as text in this mod's own
-- user-data file (ModUserData). A separate program (server/civ_coach_mcp.py)
-- reads that file. Nothing here issues orders or changes the game: every call
-- on a game object goes through q()/s() and must be a getter; the test suite
-- fails the build if any other call appears.

local DATA_ID = "c1f0c0ac-5e0b-4b7e-9d1a-7a3f52d9e6b1";
local DATA_VERSION = 1;      -- names the data file, independent of the mod version
local SCHEMA = 1;
local CHUNK = 8000;          -- characters per stored value
local MIN_INTERVAL = 3;      -- seconds between refreshes while things change
local MAP_INTERVAL = 20;     -- seconds between map refreshes within one turn
local PLOTS_PER_STEP = 250;
local QUIET = 3;             -- seconds the game must have been at rest before anything is read
local AI_WAIT = 45;          -- seconds to wait for an AI player that never reports it is done

----------------------------------------------------------------
-- Safe getters. A failing call is noted and yields nil.
----------------------------------------------------------------
local problems, problemCount = {}, 0;
local function note(msg)
	msg = tostring(msg);
	if problems[msg] == nil and problemCount < 40 then
		problems[msg] = true;
		problemCount = problemCount + 1;
	end
end

-- method call: q(object, "GetSomething", args...)
local function q(o, m, ...)
	if o == nil then return nil; end
	local f = o[m];
	if f == nil then note("missing " .. m); return nil; end
	local ok, a, b = pcall(f, o, ...);
	if ok then return a, b; end
	note(m .. ": " .. tostring(a));
	return nil;
end

-- static call: s(Game, "GetSomething", args...)
local function s(t, m, ...)
	if t == nil then return nil; end
	local f = t[m];
	if f == nil then note("missing " .. m); return nil; end
	local ok, a, b = pcall(f, ...);
	if ok then return a, b; end
	note(m .. ": " .. tostring(a));
	return nil;
end

local function each(o, m)
	local out = {};
	if o == nil or o[m] == nil then return out; end
	local ok, err = pcall(function() for x in o[m](o) do out[#out + 1] = x; end end);
	if not ok then note(m .. ": " .. tostring(err)); end
	return out;
end

local function h(v) if v == nil then return nil; end return v / 100; end
local function yes(v) if v then return true; end return nil; end      -- omit false
local function nz(v) if v == 0 then return nil; end return v; end      -- omit zero

----------------------------------------------------------------
-- JSON. Quotes and percent signs are escaped so that the text is
-- safe however the game stores it.
----------------------------------------------------------------
local ESC = { ['"'] = '\\"', ['\\'] = '\\\\', ["'"] = "\\u0027", ["%"] = "\\u0025" };
local function jstr(v)
	return '"' .. string.gsub(v, "[%c\"\\'%%]", function(c)
		return ESC[c] or string.format("\\u%04x", string.byte(c));
	end) .. '"';
end

local function jnum(v)
	if v ~= v or v == math.huge or v == -math.huge then return "null"; end
	if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%.0f", v); end
	return (string.gsub(string.format("%.2f", v), ",", "."));
end

local encode;
encode = function(v)
	local t = type(v);
	if t == "string" then return jstr(v);
	elseif t == "number" then return jnum(v);
	elseif t == "boolean" then return v and "true" or "false";
	elseif t == "table" then
		local out = {};
		if v[1] ~= nil or next(v) == nil then
			for i = 1, #v do out[i] = encode(v[i]); end
			return "[" .. table.concat(out, ",") .. "]";
		end
		local keys = {};
		for k in pairs(v) do keys[#keys + 1] = tostring(k); end
		table.sort(keys);
		for i, k in ipairs(keys) do out[i] = jstr(k) .. ":" .. encode(v[k]); end
		return "{" .. table.concat(out, ",") .. "}";
	end
	return "null";
end

----------------------------------------------------------------
-- Names, read once from the rules database
----------------------------------------------------------------
local function L(key, ...)
	if key == nil then return nil; end
	local ok, r = pcall(Locale.ConvertTextKey, key, ...);
	return ok and r or tostring(key);
end

local function loadNames(tableName, field)
	local byId, list = {}, {};
	local ok, err = pcall(function()
		for row in GameInfo[tableName]() do
			local name = L(row[field or "Description"]) or row.Type;
			byId[row.ID] = name;
			list[#list + 1] = { id = row.ID, name = name, type = row.Type, row = row };
		end
	end);
	if not ok then note(tableName .. ": " .. tostring(err)); end
	return byId, list;
end

local N, LIST = {}, {};
local function loadAllNames()
	for _, t in ipairs({ "Buildings", "Units", "Technologies", "Policies", "PolicyBranchTypes",
		"Resources", "Improvements", "Terrains", "Features", "Eras", "Projects", "Processes",
		"Builds", "UnitPromotions", "Specialists", "Religions", "HandicapInfos", "GameSpeeds",
		"Worlds", "Routes" }) do
		N[t], LIST[t] = loadNames(t);
	end
	N.Beliefs, LIST.Beliefs = loadNames("Beliefs", "ShortDescription");
end

local function civName(id)
	local p = Players[id];
	if p == nil then return nil; end
	local key = q(p, "GetCivilizationShortDescriptionKey");
	return key and L(key) or ("Player " .. tostring(id));
end

local function inverse(enum)
	local out = {};
	if type(enum) == "table" then
		pcall(function() for k, v in pairs(enum) do out[v] = tostring(k); end end);
	end
	return out;
end

----------------------------------------------------------------
-- Storage: "<section>.<n>" = "<seq>|<text>", "<section>" = "<seq>|<chunks>"
----------------------------------------------------------------
local store = nil;
local written, writeQueue, seq = {}, {}, 0;

local function openStore()
	local ok, r = pcall(Modding.OpenUserData, DATA_ID, DATA_VERSION);
	if not ok then print("CivCoach: cannot open user data: " .. tostring(r)); return; end
	store = r;
	-- keep sequence numbers rising across sessions so old chunks never match a new header
	for _, k in ipairs({ "focus", "empire", "progress", "cities", "units", "rivals", "city_states", "trade",
		"world", "history", "map", "meta" }) do
		local got, v = pcall(store.GetValue, k);
		seq = math.max(seq, got and tonumber(string.match(tostring(v), "^(%d+)|")) or 0);
	end
end

local function emit(section, value)
	local text = encode(value);
	if written[section] == text then return; end
	written[section] = text;
	seq = seq + 1;
	local n = 0;
	for i = 1, #text, CHUNK do
		n = n + 1;
		writeQueue[#writeQueue + 1] = { section, section .. "." .. n,
			seq .. "|" .. string.sub(text, i, i + CHUNK - 1) };
	end
	writeQueue[#writeQueue + 1] = { section, section, seq .. "|" .. n };
end

local function writeOne()
	local w = table.remove(writeQueue, 1);
	local ok, err = pcall(store.SetValue, w[2], w[3]);
	if not ok then
		note("write " .. w[1] .. ": " .. tostring(err));
		written[w[1]] = nil;     -- try this section again on the next refresh
	end
end

local function readBack(section)
	local ok, text = pcall(function()
		local id, n = string.match(tostring(store.GetValue(section)), "^(%d+)|(%d+)$");
		if id == nil then return nil; end
		local parts = {};
		for i = 1, tonumber(n) do
			local cid, body = string.match(tostring(store.GetValue(section .. "." .. i)), "^(%d+)|(.*)$");
			if cid ~= id then return nil; end
			parts[i] = body;
		end
		return table.concat(parts);
	end);
	return ok and text or nil;
end

----------------------------------------------------------------
-- Context for one refresh
----------------------------------------------------------------
local me, meId, team, teamId;
local function bind()
	meId = s(Game, "GetActivePlayer");
	me = Players[meId];
	teamId = s(Game, "GetActiveTeam");
	team = Teams[teamId];
end

local function met(p)
	return q(team, "IsHasMet", q(p, "GetTeam"));
end

-- calls fn(id, player) for living, met major civs other than the player
local function rivals(fn)
	for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local p = Players[id];
		if p ~= nil and id ~= meId and q(p, "IsAlive") and met(p) then fn(id, p); end
	end
end

-- full = own empire; otherwise only what the trade screen shows
local function resources(p, full)
	local out = {};
	for _, r in ipairs(LIST.Resources) do
		local usage = s(Game, "GetResourceUsageType", r.id);
		if usage == ResourceUsageTypes.RESOURCEUSAGE_LUXURY or usage == ResourceUsageTypes.RESOURCEUSAGE_STRATEGIC then
			local avail = q(p, "GetNumResourceAvailable", r.id, true);
			local own = full and q(p, "GetNumResourceTotal", r.id, false) or nil;
			if (avail or 0) ~= 0 or (own or 0) ~= 0 then
				out[#out + 1] = {
					name = r.name, available = avail, own_total = own,
					used = full and nz(q(p, "GetNumResourceUsed", r.id)) or nil,
					imported = full and nz(q(p, "GetResourceImport", r.id)) or nil,
					exported = full and nz(q(p, "GetResourceExport", r.id)) or nil,
					kind = usage == ResourceUsageTypes.RESOURCEUSAGE_LUXURY and "luxury" or "strategic",
				};
			end
		end
	end
	return out;
end

----------------------------------------------------------------
-- Sections
----------------------------------------------------------------
local openPopup = nil;
local popupNames = {};

local function buildFocus()
	local out = { open_popup = openPopup };
	local c = s(UI, "GetHeadSelectedCity");
	if c ~= nil then out.selected_city = q(c, "GetName"); end
	local u = s(UI, "GetHeadSelectedUnit");
	if u ~= nil then
		out.selected_unit = { id = q(u, "GetID"), name = q(u, "GetName"), x = q(u, "GetX"), y = q(u, "GetY") };
	end
	emit("focus", out);
end

local function gameKey()
	local w, ht = s(Map, "GetGridSize");
	local start = q(me, "GetStartingPlot");
	return table.concat({ tostring(q(me, "GetCivilizationType")), tostring(q(me, "GetHandicapType")),
		tostring(s(Game, "GetGameSpeedType")), tostring(w) .. "x" .. tostring(ht),
		tostring(q(start, "GetX")) .. "," .. tostring(q(start, "GetY")) }, "/");
end

local function buildEmpire()
	local leader = GameInfo.Leaders[q(me, "GetLeaderType")];
	local w, ht = s(Map, "GetGridSize");
	local victories = {};
	for row in GameInfo.Victories() do
		if s(PreGame, "IsVictory", row.ID) then victories[#victories + 1] = L(row.Description); end
	end
	local out = {
		game = gameKey(),     -- "meta" is written last with the same key, so a reader can tell when both match
		civ = civName(meId), leader = leader and L(leader.Description),
		difficulty = N.HandicapInfos[q(me, "GetHandicapType")],
		speed = N.GameSpeeds[s(Game, "GetGameSpeedType")],
		map_size = N.Worlds[s(Map, "GetWorldSize")], map_width = w, map_height = ht,
		map_wraps_x = s(Map, "IsWrapX"),
		victories = victories, multiplayer = yes(s(Game, "IsNetworkMultiPlayer")),
		turn = s(Game, "GetGameTurn"), year = s(Game, "GetTurnString"),
		era = N.Eras[q(me, "GetCurrentEra")], score = q(me, "GetScore"),
		at_anarchy = yes(q(me, "IsAnarchy")),
		cities = q(me, "GetNumCities"),
		gold = {
			treasury = q(me, "GetGold"), per_turn = q(me, "CalculateGoldRate"),
			from_cities = h(q(me, "GetGoldFromCitiesMinusTradeRoutesTimes100")),
			city_connections = h(q(me, "GetCityConnectionGoldTimes100")),
			deals = q(me, "GetGoldPerTurnFromDiplomacy"),
			religion = q(me, "GetGoldPerTurnFromReligion"),
			unit_maintenance = q(me, "CalculateUnitCost"),
			unit_supply_cost = nz(q(me, "CalculateUnitSupply")),
			building_maintenance = q(me, "GetBuildingGoldMaintenance"),
			improvement_maintenance = q(me, "GetImprovementGoldMaintenance"),
		},
		science = {
			per_turn = q(me, "GetScience"),
			lost_to_deficit = nz(h(q(me, "GetScienceFromBudgetDeficitTimes100"))),
			city_count_tech_cost_percent = s(Game, "GetNumCitiesTechCostMod"),
		},
		happiness = {
			net = q(me, "GetExcessHappiness"), total_happy = q(me, "GetHappiness"),
			total_unhappy = q(me, "GetUnhappiness"),
			from_policies = q(me, "GetHappinessFromPolicies"), from_luxuries = q(me, "GetHappinessFromResources"),
			from_city_buildings_local = q(me, "GetHappinessFromCities"),
			from_buildings = q(me, "GetHappinessFromBuildings"),
			from_connections = q(me, "GetHappinessFromTradeRoutes"),
			from_religion = q(me, "GetHappinessFromReligion"),
			from_natural_wonders = q(me, "GetHappinessFromNaturalWonders"),
			from_city_states = q(me, "GetHappinessFromMinorCivs"),
			unhappy_city_count = h(q(me, "GetUnhappinessFromCityCount")),
			unhappy_captured_cities = nz(h(q(me, "GetUnhappinessFromCapturedCityCount"))),
			unhappy_population = q(me, "GetUnhappinessFromCityPopulation"),
			unhappy_occupied = nz(h(q(me, "GetUnhappinessFromOccupiedCities"))),
			unhappy_ideology_pressure = nz(q(me, "GetUnhappinessFromPublicOpinion")),
		},
		golden_age = {
			turns_left = q(me, "GetGoldenAgeTurns"), progress = q(me, "GetGoldenAgeProgressMeter"),
			needed = q(me, "GetGoldenAgeProgressThreshold"),
		},
		culture = {
			stored = q(me, "GetJONSCulture"), per_turn = q(me, "GetTotalJONSCulturePerTurn"),
			next_policy_cost = q(me, "GetNextPolicyCost"),
		},
		faith = {
			stored = q(me, "GetFaith"), per_turn = q(me, "GetTotalFaithPerTurn"),
			next_prophet_at = q(me, "GetMinimumFaithNextGreatProphet"),
		},
		tourism_per_turn = q(me, "GetTourism"),
		trade_routes = { used = q(me, "GetNumInternationalTradeRoutesUsed"),
			slots = q(me, "GetNumInternationalTradeRoutesAvailable") },
		unit_supply = { limit = q(me, "GetNumUnitsSupplied"), over_limit = nz(q(me, "GetNumUnitsOutOfSupply")) },
		resources = resources(me, true),
	};

	-- same figures as the in-game Demographics screen: rank, best, average, worst
	local measures = {
		population = function(p) return q(p, "GetRealPopulation"); end,
		food = function(p) return q(p, "CalculateTotalYield", YieldTypes.YIELD_FOOD); end,
		production = function(p) return q(p, "CalculateTotalYield", YieldTypes.YIELD_PRODUCTION); end,
		gold = function(p) return q(p, "CalculateGrossGold"); end,
		land = function(p) return q(p, "GetNumPlots"); end,
		soldiers = function(p) return math.sqrt(q(p, "GetMilitaryMight") or 0) * 2000; end,
		literacy_percent = function(p)
			local techs, n = q(Teams[q(p, "GetTeam")], "GetTeamTechs"), 0;
			for _, t in ipairs(LIST.Technologies) do if q(techs, "HasTech", t.id) then n = n + 1; end end
			return 100 * n / math.max(1, #LIST.Technologies);
		end,
	};
	local demo = {};
	for name, fn in pairs(measures) do
		local mine, best, worst, sum, n, rank = fn(me) or 0, nil, nil, 0, 0, 1;
		for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
			local p = Players[id];
			if p ~= nil and q(p, "IsAlive") and not q(p, "IsMinorCiv") then
				local v = fn(p) or 0;
				if best == nil or v > best then best = v; end
				if worst == nil or v < worst then worst = v; end
				if v > mine then rank = rank + 1; end
				sum = sum + v; n = n + 1;
			end
		end
		demo[name] = { value = mine, rank = rank, best = best, average = sum / math.max(1, n), worst = worst };
	end
	out.demographics = demo;
	emit("empire", out);
end

local function buildProgress()
	-- technologies
	local techs = q(team, "GetTeamTechs");
	local known, can, queue = {}, {}, {};
	for _, t in ipairs(LIST.Technologies) do
		if q(techs, "HasTech", t.id) then
			known[#known + 1] = t.name;
		else
			if q(me, "CanResearch", t.id) then
				can[#can + 1] = { name = t.name, cost = q(me, "GetResearchCost", t.id),
					progress = nz(q(me, "GetResearchProgress", t.id)),
					turns = q(me, "GetResearchTurnsLeft", t.id, true) };
			end
			local pos = q(me, "GetQueuePosition", t.id);
			if pos ~= nil and pos >= 0 then queue[#queue + 1] = { pos = pos, name = t.name }; end
		end
	end
	table.sort(queue, function(a, b) return a.pos < b.pos; end);
	for i, x in ipairs(queue) do queue[i] = x.name; end

	-- policies
	local branches, adoptable = {}, {};
	for _, b in ipairs(LIST.PolicyBranchTypes) do
		local mine = {};
		for _, p in ipairs(LIST.Policies) do
			if p.row.PolicyBranchType == b.type and q(me, "HasPolicy", p.id) then mine[#mine + 1] = p.name; end
		end
		local unlocked = q(me, "IsPolicyBranchUnlocked", b.id);
		local canUnlock = q(me, "CanUnlockPolicyBranch", b.id);
		if unlocked or canUnlock or #mine > 0 then
			branches[#branches + 1] = { name = b.name, opened = yes(unlocked), can_open_now = yes(canUnlock),
				blocked = yes(q(me, "IsPolicyBranchBlocked", b.id)), adopted = mine };
		end
	end
	for _, p in ipairs(LIST.Policies) do
		-- second argument: ignore the culture cost, i.e. "could be next"
		if p.row.PolicyBranchType ~= nil and not q(me, "HasPolicy", p.id) and q(me, "CanAdoptPolicy", p.id, true) then
			adoptable[#adoptable + 1] = p.name;
		end
	end
	local ideology = q(me, "GetLateGamePolicyTree");
	emit("progress", {
		techs_known = known, techs_available = can, research_queue = queue,
		current_research = N.Technologies[q(me, "GetCurrentResearch")],
		free_techs = nz(q(me, "GetNumFreeTechs")),
		policy_branches = branches, policies_adoptable_next = adoptable,
		free_policies = nz(q(me, "GetNumFreePolicies")), free_tenets = nz(q(me, "GetNumFreeTenets")),
		ideology = ideology and ideology >= 0 and N.PolicyBranchTypes[ideology] or nil,
	});
end

local FOCUS = nil;
local function yieldsOf(plot)
	local y = {};
	for i = 0, 5 do y[i + 1] = tostring(q(plot, "CalculateYield", i, true) or 0); end
	return table.concat(y, "/");
end

local function buildCity(c)
	local buildings, specialists, options, gp = {}, {}, {}, {};
	for _, b in ipairs(LIST.Buildings) do
		if q(c, "IsHasBuilding", b.id) then
			buildings[#buildings + 1] = b.name;
			local slots = q(c, "GetNumSpecialistsAllowedByBuilding", b.id) or 0;
			if slots > 0 then
				specialists[#specialists + 1] = { building = b.name, slots = slots,
					filled = q(c, "GetNumSpecialistsInBuilding", b.id) };
			end
		elseif q(c, "CanConstruct", b.id) then
			options[#options + 1] = { name = b.name, kind = "building",
				turns = q(c, "GetBuildingProductionTurnsLeft", b.id),
				gold = q(c, "IsCanPurchase", false, false, -1, b.id, -1, YieldTypes.YIELD_GOLD)
					and q(c, "GetBuildingPurchaseCost", b.id) or nil,
				faith = q(c, "IsCanPurchase", false, false, -1, b.id, -1, YieldTypes.YIELD_FAITH)
					and q(c, "GetBuildingFaithPurchaseCost", b.id) or nil };
		elseif q(c, "IsCanPurchase", false, false, -1, b.id, -1, YieldTypes.YIELD_FAITH) then
			options[#options + 1] = { name = b.name, kind = "building",
				faith = q(c, "GetBuildingFaithPurchaseCost", b.id) };
		end
	end
	for _, u in ipairs(LIST.Units) do
		local train = q(c, "CanTrain", u.id);
		local faith = q(c, "IsCanPurchase", false, false, u.id, -1, -1, YieldTypes.YIELD_FAITH);
		if train or faith then
			options[#options + 1] = { name = u.name, kind = "unit",
				turns = train and q(c, "GetUnitProductionTurnsLeft", u.id) or nil,
				gold = q(c, "IsCanPurchase", false, false, u.id, -1, -1, YieldTypes.YIELD_GOLD)
					and q(c, "GetUnitPurchaseCost", u.id) or nil,
				faith = faith and q(c, "GetUnitFaithPurchaseCost", u.id, true) or nil };
		end
	end
	for _, p in ipairs(LIST.Projects) do
		if q(c, "CanCreate", p.id) then
			options[#options + 1] = { name = p.name, kind = "project", turns = q(c, "GetProjectProductionTurnsLeft", p.id) };
		end
	end
	for _, sp in ipairs(LIST.Specialists) do
		local progress = q(c, "GetSpecialistGreatPersonProgress", sp.id) or 0;
		if progress > 0 and sp.row.GreatPeopleUnitClass ~= nil then
			local cls = GameInfo.UnitClasses[sp.row.GreatPeopleUnitClass];
			if cls ~= nil then
				gp[#gp + 1] = { name = L(cls.Description), progress = progress,
					needed = q(c, "GetSpecialistUpgradeThreshold", cls.ID) };
			end
		end
	end

	local worked, buyable = {}, {};
	for i = 0, (q(c, "GetNumCityPlots") or 37) - 1 do
		local plot = q(c, "GetCityIndexPlot", i);
		if plot ~= nil then
			local x, y = q(plot, "GetX"), q(plot, "GetY");
			if q(c, "IsWorkingPlot", plot) then
				worked[#worked + 1] = x .. "," .. y .. ":" .. yieldsOf(plot);
			elseif q(c, "CanBuyPlotAt", x, y, true) then
				buyable[#buyable + 1] = x .. "," .. y .. ":" .. tostring(q(c, "GetBuyPlotCost", x, y));
			end
		end
	end

	local religion = q(c, "GetReligiousMajority");
	local wants = q(c, "GetResourceDemanded", true);
	local queueLength = q(c, "GetOrderQueueLength") or 0;
	local key = q(c, "GetProductionNameKey");
	return {
		name = q(c, "GetName"), id = q(c, "GetID"), x = q(c, "GetX"), y = q(c, "GetY"),
		capital = yes(q(c, "IsCapital")), puppet = yes(q(c, "IsPuppet")), occupied = yes(q(c, "IsOccupied")),
		razing = yes(q(c, "IsRazing")), resistance_turns = nz(q(c, "GetResistanceTurns")),
		coastal = yes(q(c, "IsCoastal")), blockaded = yes(q(c, "IsBlockaded")),
		connected_to_capital = yes(q(me, "IsCapitalConnectedToCity", c)),
		population = q(c, "GetPopulation"),
		food_stored = q(c, "GetFood"), food_needed = q(c, "GrowthThreshold"),
		food_surplus = h(q(c, "FoodDifferenceTimes100")), turns_to_grow = q(c, "GetFoodTurnsLeft"),
		avoid_growth = yes(q(c, "IsForcedAvoidGrowth")), citizen_focus = FOCUS[q(c, "GetFocusType")],
		production = h(q(c, "GetCurrentProductionDifferenceTimes100", false, false)),
		gold = h(q(c, "GetYieldRateTimes100", YieldTypes.YIELD_GOLD)),
		science = h(q(c, "GetYieldRateTimes100", YieldTypes.YIELD_SCIENCE)),
		culture = q(c, "GetJONSCulturePerTurn"), faith = q(c, "GetFaithPerTurn"), tourism = nz(q(c, "GetBaseTourism")),
		border_culture = q(c, "GetJONSCultureStored"), border_needed = q(c, "GetJONSCultureThreshold"),
		local_happiness = q(c, "GetLocalHappiness"),
		building_now = key and key ~= "" and L(key) or nil, building_turns_left = q(c, "GetProductionTurnsLeft"),
		queue_length = queueLength,
		building_maintenance = q(c, "GetTotalBaseBuildingMaintenance"),
		defense = math.floor((q(c, "GetStrengthValue") or 0) / 100),
		damage = nz(q(c, "GetDamage")), max_hp = q(c, "GetMaxHitPoints"),
		religion = religion and religion >= 0 and N.Religions[religion] or nil,
		religion_followers = religion and religion >= 0 and q(c, "GetNumFollowers", religion) or nil,
		wants_luxury = wants and wants >= 0 and N.Resources[wants] or nil,
		we_love_the_king_turns = nz(q(c, "GetWeLoveTheKingDayCounter")),
		buildings = buildings, specialist_slots = specialists, great_people = gp,
		can_build = options, worked_tiles = worked, buyable_tiles = buyable,
	};
end

local function unitInfo(u, mine)
	local out = {
		name = q(u, "GetName"), x = q(u, "GetX"), y = q(u, "GetY"),
		hp = q(u, "GetCurrHitPoints"), max_hp = q(u, "GetMaxHitPoints"),
		strength = nz(q(u, "GetBaseCombatStrength")), ranged = nz(q(u, "GetBaseRangedCombatStrength")),
		embarked = yes(q(u, "IsEmbarked")),
	};
	if out.ranged then out.range = q(u, "Range"); end
	if not mine then return out; end
	local denominator = GameDefines.MOVE_DENOMINATOR or 60;
	out.id = q(u, "GetID");
	out.moves_left = (q(u, "MovesLeft") or 0) / denominator;
	out.max_moves = (q(u, "MaxMoves") or 0) / denominator;
	if q(u, "IsTrade") then out.trade_unit = true; return out; end
	if q(u, "IsCombatUnit") then
		out.xp = q(u, "GetExperience"); out.xp_needed = q(u, "ExperienceNeeded"); out.level = q(u, "GetLevel");
		out.promotion_ready = yes(q(u, "IsPromotionReady"));
	end
	local promos = {};
	for _, p in ipairs(LIST.UnitPromotions) do
		if q(u, "IsHasPromotion", p.id) then promos[#promos + 1] = p.name; end
	end
	out.promotions = promos;
	local to = q(u, "GetUpgradeUnitType");
	if to ~= nil and to >= 0 and N.Units[to] ~= nil then
		out.upgrades_to = N.Units[to]; out.upgrade_gold = q(u, "UpgradePrice", to);
		out.can_upgrade_now = yes(q(u, "CanUpgradeRightNow"));
	end
	local build = q(u, "GetBuildType");
	if build ~= nil and build >= 0 then out.building = N.Builds[build]; end
	out.automated = yes(q(u, "IsAutomated"));
	out.garrisoned = yes(q(u, "IsGarrisoned"));
	out.great_person = yes(q(u, "IsGreatPerson"));
	out.spreads_left = nz(q(u, "GetSpreadsLeft"));
	return out;
end

local function buildUnits()
	local mine, others = {}, {};
	for _, u in ipairs(each(me, "Units")) do mine[#mine + 1] = unitInfo(u, true); end
	for id = 0, GameDefines.MAX_CIV_PLAYERS do
		local p = Players[id];
		if p ~= nil and id ~= meId and q(p, "IsAlive") then
			local owner = q(p, "IsBarbarian") and "Barbarians" or (met(p) and civName(id) or "Unmet civ");
			for _, u in ipairs(each(p, "Units")) do
				local plot = q(u, "GetPlot");
				-- only units standing on tiles the player currently sees
				if plot ~= nil and q(plot, "IsVisible", teamId, false) and not q(u, "IsInvisible", teamId, false) then
					local info = unitInfo(u, false);
					info.owner = owner;
					info.at_war = yes(q(team, "IsAtWar", q(p, "GetTeam")));
					others[#others + 1] = info;
				end
			end
		end
	end
	emit("units", { mine = mine, visible_others = others });
end

local APPROACH, INFLUENCE = nil, nil;
local function buildRivals()
	local out = {};
	rivals(function(id, p)
		local t = q(p, "GetTeam");
		local other = Teams[t];
		local wars, friends, denounced = {}, {}, {};
		rivals(function(id2, p2)
			if id2 ~= id then
				if q(other, "IsAtWar", q(p2, "GetTeam")) then wars[#wars + 1] = civName(id2); end
				if q(p, "IsDoF", id2) then friends[#friends + 1] = civName(id2); end
				if q(p, "IsDenouncedPlayer", id2) then denounced[#denounced + 1] = civName(id2); end
			end
		end);
		local leader = GameInfo.Leaders[q(p, "GetLeaderType")];
		local ideology = q(p, "GetLateGamePolicyTree");
		local created = q(p, "HasCreatedReligion") and q(p, "GetReligionCreatedByPlayer");
		out[#out + 1] = {
			civ = civName(id), leader = leader and L(leader.Description), human = yes(q(p, "IsHuman")),
			score = q(p, "GetScore"), era = N.Eras[q(p, "GetCurrentEra")],
			score_parts = { cities = q(p, "GetScoreFromCities"), population = q(p, "GetScoreFromPopulation"),
				land = q(p, "GetScoreFromLand"), wonders = q(p, "GetScoreFromWonders"),
				techs = q(p, "GetScoreFromTechs"), policies = q(p, "GetScoreFromPolicies") },
			at_war_with_you = yes(q(team, "IsAtWar", t)),
			attitude_shown = q(p, "IsHuman") and "human" or APPROACH[q(me, "GetApproachTowardsUsGuess", id)],
			friendship_declared = yes(q(me, "IsDoF", id)),
			you_denounced_them = yes(q(me, "IsDenouncedPlayer", id)),
			they_denounced_you = yes(q(p, "IsDenouncedPlayer", meId)),
			defensive_pact = yes(q(team, "IsDefensivePact", t)),
			research_agreement = yes(q(team, "IsHasResearchAgreement", t)),
			you_have_embassy = yes(q(team, "HasEmbassyAtTeam", t)),
			they_have_embassy = yes(q(other, "HasEmbassyAtTeam", teamId)),
			their_borders_open_to_you = yes(q(other, "IsAllowsOpenBordersToTeam", teamId)),
			your_borders_open_to_them = yes(q(team, "IsAllowsOpenBordersToTeam", t)),
			at_war_with = wars, friends_with = friends, has_denounced = denounced,
			-- the trade screen shows these
			treasury = q(p, "GetGold"), gold_per_turn = q(p, "CalculateGoldRate"), resources = resources(p),
			ideology = ideology and ideology >= 0 and N.PolicyBranchTypes[ideology] or nil,
			founded_religion = created and created > 0 and s(Game, "GetReligionName", created) and L(s(Game, "GetReligionName", created)) or nil,
			culture = {
				your_influence = INFLUENCE[q(me, "GetInfluenceLevel", id)],
				your_tourism_total = q(me, "GetInfluenceOn", id), your_tourism_per_turn = q(me, "GetInfluencePerTurn", id),
				their_culture_total = q(p, "GetJONSCultureEverGenerated"),
				their_influence_on_you = INFLUENCE[q(p, "GetInfluenceLevel", meId)],
			},
		};
	end);
	emit("rivals", out);
end

local function buildCityStates()
	local out = {};
	for id = GameDefines.MAX_MAJOR_CIVS, GameDefines.MAX_CIV_PLAYERS - 1 do
		local p = Players[id];
		if p ~= nil and q(p, "IsAlive") and q(p, "IsMinorCiv") and met(p) then
			local ally = q(p, "GetAlly");
			local allyName = nil;
			if ally ~= nil and ally >= 0 then
				if ally == meId then allyName = "you";
				elseif met(Players[ally]) then allyName = civName(ally);
				else allyName = "an unmet civ"; end
			end
			local cap = q(p, "GetCapitalCity");
			local plot = cap and q(cap, "Plot");
			local seen = plot and q(plot, "IsRevealed", teamId, false);
			local trait, quests = nil, nil;
			-- helpers from the game's own CityStateStatusHelper.lua; they return display text
			if GetCityStateTraitText then local ok, r = pcall(GetCityStateTraitText, id); trait = ok and r or nil; end
			if GetActiveQuestToolTip then local ok, r = pcall(GetActiveQuestToolTip, meId, id); quests = ok and r or nil; end
			local exports = {};
			for _, r in ipairs(LIST.Resources) do
				local usage = s(Game, "GetResourceUsageType", r.id);
				if usage ~= ResourceUsageTypes.RESOURCEUSAGE_BONUS and (q(p, "GetResourceExport", r.id) or 0) > 0 then
					exports[#exports + 1] = r.name;
				end
			end
			out[#out + 1] = {
				name = civName(id), type = trait, x = seen and q(cap, "GetX") or nil, y = seen and q(cap, "GetY") or nil,
				influence = q(p, "GetMinorCivFriendshipWithMajor", meId),
				influence_per_turn = h(q(p, "GetFriendshipChangePerTurnTimes100", meId)),
				resting_point = nz(q(p, "GetMinorCivFriendshipAnchorWithMajor", meId)),
				friends = yes(q(p, "IsFriends", meId)), allied_to_you = yes(q(p, "IsAllies", meId)),
				ally = allyName,
				ally_influence = ally and ally >= 0 and ally ~= meId and q(p, "GetMinorCivFriendshipWithMajor", ally) or nil,
				at_war = yes(q(team, "IsAtWar", q(p, "GetTeam"))),
				can_bully_gold = yes(q(p, "CanMajorBullyGold", meId)),
				quests = quests, gives_resources = exports,
			};
		end
	end
	emit("city_states", out);
end

local function routes(method)
	local out = {};
	for _, v in ipairs(q(me, method) or {}) do
		out[#out + 1] = {
			from = v.FromCityName, from_civ = civName(v.FromID), to = v.ToCityName, to_civ = civName(v.ToID),
			by = v.Domain == DomainTypes.DOMAIN_SEA and "sea" or "land",
			gold_to_origin = nz(h(v.FromGPT)), gold_to_destination = nz(h(v.ToGPT)),
			food_to_destination = nz(h(v.ToFood)), production_to_destination = nz(h(v.ToProduction)),
			science_to_origin = nz(h(v.FromScience)), science_to_destination = nz(h(v.ToScience)),
			turns_left = v.TurnsLeft,
		};
	end
	return out;
end

-- The list of possible routes needs a path search to every city in reach, the heaviest thing
-- read here, so it is read once a turn. The game's own screen also asks only when it is opened.
local possibleRoutes, possibleTurn, possiblePlayer, aiDone = nil, nil, nil, false;
local function readPossibleRoutes()
	local turn, player = s(Game, "GetGameTurn"), s(Game, "GetActivePlayer");
	if player ~= possiblePlayer then                -- hotseat: never show one player's list to the next
		possibleRoutes, possibleTurn, possiblePlayer = nil, nil, player;
	end
	if aiDone and possibleTurn ~= turn then
		possibleRoutes, possibleTurn = routes("GetTradeRoutesAvailable"), turn;
	end
end

local function buildTrade()
	emit("trade", { yours = routes("GetTradeRoutes"), possible = possibleRoutes, possible_turn = possibleTurn,
		incoming = routes("GetTradeRoutesToYou") });
end

local function beliefNames(list)
	local out = {};
	for _, id in ipairs(list or {}) do out[#out + 1] = N.Beliefs[id]; end
	return out;
end

local function buildWorld()
	-- religion
	local rel = { status = "none", religions_left_to_found = s(Game, "GetNumReligionsStillToFound"),
		faith_for_next_pantheon = s(Game, "GetMinimumFaithNextPantheon") };
	if q(me, "HasCreatedReligion") then
		local r = q(me, "GetReligionCreatedByPlayer");
		rel.status = "founded"; rel.name = L(s(Game, "GetReligionName", r));
		rel.beliefs = beliefNames(s(Game, "GetBeliefsInReligion", r));
	elseif q(me, "HasCreatedPantheon") then
		rel.status = "pantheon"; rel.beliefs = { N.Beliefs[q(me, "GetBeliefInPantheon")] };
	end
	if rel.status == "none" then rel.available_pantheons = beliefNames(s(Game, "GetAvailablePantheonBeliefs")); end
	rel.available_founder = beliefNames(s(Game, "GetAvailableFounderBeliefs"));
	rel.available_follower = beliefNames(s(Game, "GetAvailableFollowerBeliefs"));
	rel.available_enhancer = beliefNames(s(Game, "GetAvailableEnhancerBeliefs"));

	-- spies
	local spies = {};
	for _, a in ipairs(q(me, "GetEspionageSpies") or {}) do
		local city = nil;
		if a.CityX ~= nil and a.CityX >= 0 then
			city = q(q(s(Map, "GetPlot", a.CityX, a.CityY), "GetPlotCity"), "GetName");
		end
		spies[#spies + 1] = { name = L(a.Name), rank = L(a.Rank), state = L(a.State), city = city, turns_left = a.TurnsLeft };
	end

	-- World Congress
	local congress = nil;
	if (s(Game, "GetNumActiveLeagues") or 0) > 0 then
		local lg = s(Game, "GetActiveLeague");
		local function name(r) return q(lg, "GetResolutionName", r.Type, r.ID or -1, r.ProposerDecision or -1, false); end
		local function names(list)
			local o = {};
			for _, r in ipairs(list or {}) do
				local who = r.ProposalPlayer;
				local by = "";
				if who ~= nil and who >= 0 and Players[who] ~= nil then
					by = " (proposed by " .. (who == meId and "you" or (met(Players[who]) and civName(who) or "an unmet civ")) .. ")";
				end
				o[#o + 1] = tostring(name(r)) .. by;
			end
			return o;
		end
		congress = {
			name = q(lg, "GetName"), in_session = q(lg, "IsInSession"), turns_until_session = q(lg, "GetTurnsUntilSession"),
			your_votes = q(lg, "CalculateStartingVotesForMember", meId),
			your_proposals_left = q(lg, "GetRemainingProposalsForMember", meId), you_can_propose = q(lg, "CanPropose", meId),
			active_resolutions = names(q(lg, "GetActiveResolutions")),
			proposals_to_enact = names(q(lg, "GetEnactProposals")), proposals_to_repeal = names(q(lg, "GetRepealProposals")),
			united_nations = s(Game, "IsUnitedNationsActive"),
		};
	end

	-- messages of the last few turns
	local notes, turn = {}, s(Game, "GetGameTurn") or 0;
	local n = q(me, "GetNumNotifications") or 0;
	for i = n - 1, math.max(0, n - 40), -1 do
		local t = q(me, "GetNotificationTurn", i);
		if t ~= nil and t >= turn - 5 then
			notes[#notes + 1] = { turn = t, text = q(me, "GetNotificationStr", i),
				dismissed = yes(q(me, "GetNotificationDismissed", i)) };
		end
	end
	emit("world", { religion = rel, spies = spies, congress = congress, notifications = notes });
end

----------------------------------------------------------------
-- Map: one line per revealed tile
-- x,y|terrain|feature|resource|improvement|route|owner|yields|flags
----------------------------------------------------------------
local mapRows, mapCities = {}, {};
local function mapStep(first)
	if first == 0 then mapRows, mapCities = {}, {}; end
	local total = s(Map, "GetNumPlots") or 0;
	for i = first, math.min(total, first + PLOTS_PER_STEP) - 1 do
		local p = s(Map, "GetPlotByIndex", i);
		if p ~= nil and q(p, "IsRevealed", teamId, false) then
			local x, y = q(p, "GetX"), q(p, "GetY");
			local flags = "";
			if q(p, "IsVisible", teamId, false) then flags = flags .. "v"; end
			if q(p, "IsRiver") then flags = flags .. "r"; end
			if q(p, "IsFreshWater") then flags = flags .. "f"; end
			if q(p, "IsImprovementPillaged") then flags = flags .. "p"; end
			if q(p, "IsBeingWorked") and q(p, "GetOwner") == meId then flags = flags .. "w"; end
			local terrain;
			if q(p, "IsMountain") then terrain = "Mountain";
			elseif q(p, "IsLake") then terrain = "Lake";
			else
				terrain = N.Terrains[q(p, "GetTerrainType")] or "?";
				if q(p, "IsHills") then terrain = terrain .. " hill"; end
			end
			local res = q(p, "GetResourceType", teamId);
			local resName = res and res >= 0 and N.Resources[res] or "";
			local count = q(p, "GetNumResource") or 0;
			if resName ~= "" and count > 1 then resName = resName .. " x" .. count; end
			local owner = q(p, "GetRevealedOwner", teamId, false);
			local ownerName = "";
			if owner ~= nil and owner >= 0 then
				if owner == meId then ownerName = "you";
				else ownerName = met(Players[owner]) and civName(owner) or "Unmet civ"; end
			end
			mapRows[#mapRows + 1] = table.concat({ x .. "," .. y, terrain,
				N.Features[q(p, "GetFeatureType")] or "", resName,
				N.Improvements[q(p, "GetRevealedImprovementType", teamId, false)] or "",
				N.Routes[q(p, "GetRevealedRouteType", teamId, false)] or "",
				ownerName, yieldsOf(p), flags }, "|");
			if owner ~= meId and q(p, "IsCity") then
				local c = q(p, "GetPlotCity");
				if c ~= nil then
					mapCities[#mapCities + 1] = { name = q(c, "GetName"), owner = ownerName, x = x, y = y,
						population = q(c, "GetPopulation"), defense = math.floor((q(c, "GetStrengthValue") or 0) / 100),
						damage = nz(q(c, "GetDamage")), capital = yes(q(c, "IsCapital")),
						seen_now = yes(q(p, "IsVisible", teamId, false)) };
				end
			end
		end
	end
	return total;
end

----------------------------------------------------------------
-- History: one numeric row per turn
----------------------------------------------------------------
local COLS = { "turn", "score", "cities", "population", "gold", "gold_per_turn", "science", "culture", "faith",
	"happiness", "tourism", "techs", "best_met_rival_score" };
local history, historyKey, historySection = {}, nil, nil;

local function loadHistory()
	-- every game keeps its own history section, so switching between games loses nothing
	history, historyKey = {}, gameKey();
	historySection = "history_" .. string.gsub(historyKey, "%W", "_");
	local got, head = pcall(store.GetValue, historySection);
	seq = math.max(seq, got and tonumber(string.match(tostring(head), "^(%d+)|")) or 0);
	local text = readBack(historySection) or readBack("history");     -- "history": written by earlier versions
	if type(text) ~= "string" then return; end
	-- the stored key went through jstr, so compare it in encoded form
	if string.find(text, '"game":' .. jstr(historyKey), 1, true) == nil then return; end
	local now = s(Game, "GetGameTurn") or 0;
	for row in string.gmatch(text, "%[([%d%.,%-]+)%]") do
		local t = tonumber(string.match(row, "^(%-?%d+)"));
		if t ~= nil and t < now then       -- rows after a reloaded turn are dropped
			local cells = {};
			for v in string.gmatch(row, "[^,]+") do cells[#cells + 1] = tonumber(v) or 0; end
			history[t] = cells;
		end
	end
end

local function buildHistory()
	local turn = s(Game, "GetGameTurn") or 0;
	local pop, techs, best = 0, 0, 0;
	for _, c in ipairs(each(me, "Cities")) do pop = pop + (q(c, "GetPopulation") or 0); end
	local known = q(team, "GetTeamTechs");
	for _, t in ipairs(LIST.Technologies) do if q(known, "HasTech", t.id) then techs = techs + 1; end end
	rivals(function(_, p) best = math.max(best, q(p, "GetScore") or 0); end);
	if history[turn] == nil then
		history[turn] = { turn, q(me, "GetScore") or 0, q(me, "GetNumCities") or 0, pop, q(me, "GetGold") or 0,
			q(me, "CalculateGoldRate") or 0, q(me, "GetScience") or 0, q(me, "GetTotalJONSCulturePerTurn") or 0,
			q(me, "GetTotalFaithPerTurn") or 0, q(me, "GetExcessHappiness") or 0, q(me, "GetTourism") or 0, techs, best };
	end
	local turns, rows = {}, {};
	for t in pairs(history) do turns[#turns + 1] = t; end
	table.sort(turns);
	for i, t in ipairs(turns) do rows[i] = history[t]; end
	emit(historySection, { game = historyKey, columns = COLS, rows = rows });
end

----------------------------------------------------------------
-- Is the game at rest?
--
-- Civ works out turns on one thread and runs scripts on another, and has no lock for scripts.
-- Reading while it calculates can crash it: on 2 January 2027 the game and this file searched
-- for trade routes at the same moment. So nothing is read unless it is the player's turn, every
-- AI player is done, no messages are being processed, the player has not ended the turn, and all
-- of that has held for QUIET seconds.
----------------------------------------------------------------
local clock, quietSince, lastCheck = 0, 0, -1000;
local seenTurn, aiBusy, aiSince = nil, "", 0;

local function atRest()
	lastCheck = clock;
	local id = s(Game, "GetActivePlayer");
	local p = Players[id];
	local resting = p ~= nil and q(p, "IsTurnActive") and not s(Game, "IsProcessingMessages");
	if resting and s(Game, "IsNetworkMultiPlayer") then
		resting = not s(Network, "HasSentNetTurnComplete") and not q(p, "HasReceivedNetTurnComplete");
	end
	local turn = s(Game, "GetGameTurn");
	if turn ~= seenTurn then seenTurn = turn; resting = false; end

	local busy = "";
	for other = 0, GameDefines.MAX_CIV_PLAYERS do
		local o = Players[other];
		if o ~= nil and other ~= id and q(o, "IsAlive") and not q(o, "IsHuman") and q(o, "IsTurnActive") then
			busy = busy .. other .. ",";
		end
	end
	if busy ~= aiBusy then aiBusy = busy; aiSince = clock; end
	aiDone = busy == "";
	if not aiDone and clock - aiSince < AI_WAIT then resting = false; end

	if not resting then quietSince = clock; end
	return resting and clock - quietSince >= QUIET;
end

----------------------------------------------------------------
-- Scheduler: one small job or one write per frame
----------------------------------------------------------------
local jobs = {};
local dirty, lastStart, lastMap, lastTurn = true, -1000, -1000, nil;
local cycle, ready = 0, false;

local function planCycle()
	bind();
	if me == nil then return; end
	dirty = false;
	lastStart = clock;
	local turn = s(Game, "GetGameTurn");
	local newTurn = turn ~= lastTurn;
	if newTurn then
		written = {};                       -- once a turn rewrite everything
		lastTurn = turn;
		if historyKey ~= gameKey() then loadHistory(); end
	end
	jobs = { buildFocus, buildEmpire, buildProgress };
	local cities = {};
	for _, c in ipairs(each(me, "Cities")) do
		local id = q(c, "GetID");
		jobs[#jobs + 1] = function()
			local city = q(me, "GetCityByID", id);
			if city ~= nil then cities[#cities + 1] = buildCity(city); end
		end;
	end
	jobs[#jobs + 1] = function() emit("cities", cities); end;
	for _, f in ipairs({ buildUnits, buildRivals, buildCityStates, readPossibleRoutes, buildTrade, buildWorld, buildHistory }) do
		jobs[#jobs + 1] = f;
	end
	if newTurn or clock - lastMap >= MAP_INTERVAL then
		lastMap = clock;
		for first = 0, (s(Map, "GetNumPlots") or 0) - 1, PLOTS_PER_STEP do
			jobs[#jobs + 1] = function() mapStep(first); end;
		end
		jobs[#jobs + 1] = function() emit("map", { tiles = mapRows, foreign_cities = mapCities }); end;
	end
	jobs[#jobs + 1] = function()
		cycle = cycle + 1;
		local list = {};
		for m in pairs(problems) do list[#list + 1] = m; end
		table.sort(list);
		emit("meta", { schema = SCHEMA, cycle = cycle, turn = turn, game = historyKey, problems = list });
	end;
end

local function step(dt)
	-- after a hitch one frame can last seconds; that must not count as seconds of rest
	clock = clock + math.min(type(dt) == "number" and dt or 0.03, 0.25);
	if store == nil then return; end
	local wanted = #jobs > 0 or (dirty and clock - lastStart >= MIN_INTERVAL);
	if not wanted and #writeQueue == 0 and clock - lastCheck < 0.2 then return; end
	local rest = atRest();                       -- checked again before every single step
	if #writeQueue > 0 then writeOne(); return; end      -- only touches this mod's own file
	if not wanted or not rest then return; end
	if #jobs > 0 and s(Game, "GetGameTurn") ~= lastTurn then jobs = {}; dirty = true; end
	if #jobs > 0 then
		local job = table.remove(jobs, 1);
		local ok, err = pcall(job);
		if not ok then note("job: " .. tostring(err)); end
		return;
	end
	if clock - lastStart >= MIN_INTERVAL then planCycle(); end
end

local function markDirty() dirty = true; end

local function listen(name, fn)
	local ok = pcall(function() Events[name].Add(fn or markDirty); end);
	if not ok then note("no event " .. name); end
end

local function start()
	loadAllNames();
	popupNames = inverse(ButtonPopupTypes);
	FOCUS = inverse(CityAIFocusTypes);
	APPROACH = inverse(MajorCivApproachTypes);
	INFLUENCE = inverse(InfluenceLevelTypes);
	pcall(include, "CityStateStatusHelper");
	openStore();
	for _, e in ipairs({ "ActivePlayerTurnStart", "SerialEventGameDataDirty", "SerialEventCityInfoDirty",
		"SerialEventUnitInfoDirty", "SerialEventResearchDirty", "UnitSelectionChanged", "SerialEventEnterCityScreen",
		"SerialEventExitCityScreen", "SerialEventCityScreenDirty", "NotificationAdded", "SerialEventUnitCreated",
		"SerialEventUnitDestroyed", "SerialEventCityCreated", "SerialEventCityCaptured", "GameplaySetActivePlayer" }) do
		listen(e);
	end
	listen("SerialEventGameMessagePopupShown", function(info)
		openPopup = info and popupNames[info.Type] or nil; dirty = true;
	end);
	listen("SerialEventGameMessagePopupProcessed", function() openPopup = nil; dirty = true; end);
	ContextPtr:SetUpdate(step);
	print("CivCoach: ready");
end

start();
