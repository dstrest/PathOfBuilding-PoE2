-- Path of Building
--
-- Module: Guide Import
-- Adds build guides to a build as loadouts. Every variant of a guide becomes its own loadout.
--
-- Guides come from Mobalytics' "Download Build File" button, as a .zip of .build files. These have the
-- passives, skills and gear, but no jewels, runes or anointment, and rolls are at the bottom of their tier.
-- The guide data inside a saved Mobalytics page also works and has everything.
-- Modifiers, passives and gems are matched by game ID or exact text. Anything unknown is reported.
--

local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber
local type = type
local t_insert = table.insert
local t_remove = table.remove
local t_concat = table.concat

local dkjson = require "dkjson"
local BuildExportPoE2 = require("Modules.BuildExportPoE2")

local M = {}

-- Errors are raised without a position, as they are shown to the user.
local function readFile(path)
	local file = io.open(path, "rb")
	if not file then
		error("Couldn't open '" .. path .. "'.", 0)
	end
	local text = file:read("*a")
	file:close()
	return text
end

local function readZip(path)
	local zip = require("lzip").open(path)
	if not zip then
		error("Couldn't open '" .. path .. "' as a zip file.", 0)
	end
	local out = {}
	for index = 1, zip:GetNumFiles() do
		if zip:GetFileName(index):match("%.build$") then
			local file = zip:OpenFile(index)
			t_insert(out, file:Read("*a"))
			file:Close()
		end
	end
	zip:Close()
	if #out == 0 then
		error("There are no .build files in '" .. path .. "'.", 0)
	end
	return out
end

local function decode(text, start)
	local value, _, err = dkjson.decode(text, start or 1, nil)
	if type(value) ~= "table" then
		error("This guide can't be read: " .. tostring(err or "not a JSON object"), 0)
	end
	return value
end

local function trim(text)
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Loadout lists are narrow, so drop what doesn't tell guides apart: brackets, version, "Build Guide".
local MAX_GUIDE_NAME = 36
local function shortGuideName(name)
	local short = name:gsub("%b()", ""):gsub("%b[]", ""):gsub("%f[%w]%d+%.%d+%f[^%w]", "")
	short = trim(short:gsub("%f[%a][Bb]uild%f[%A]", ""):gsub("%f[%a][Gg]uide%f[%A]", ""):gsub("%s+", " "))
	while #short > MAX_GUIDE_NAME and short:find(" ") do
		short = short:gsub(" [^ ]*$", "")
	end
	-- Don't end on punctuation or a joining word
	local previous
	repeat
		previous = short
		short = short:gsub("[%s%-+,:|/&]+$", ""):gsub(" of$", ""):gsub(" the$", ""):gsub(" and$", "")
	until short == previous
	return short ~= "" and short or name
end

-- The query index can change, so search for the document.
local function findGuide(node, depth)
	if type(node) ~= "table" or depth > 14 then
		return
	end
	local document = node.userGeneratedDocumentBySlug
	if type(document) == "table" and document.data and document.data.data and document.data.data.buildVariants then
		return document.data
	end
	for _, child in pairs(node) do
		local found = findGuide(child, depth + 1)
		if found then
			return found
		end
	end
end

local function addBuildFile(variants, text, guideName)
	local buildFile = decode((text:gsub("^\239\187\191", "")))
	if type(buildFile.passives) ~= "table" and type(buildFile.skills) ~= "table" and type(buildFile.inventory_slots) ~= "table" then
		error("This is not a .build file.", 0)
	end
	local name = tostring(buildFile.name or "Guide")
	-- Mobalytics names each file "variant - guide", cut to a fixed length. File names lose characters
	-- such as *, so only letters and digits are compared.
	local function plain(value)
		return (value:lower():gsub("[^%w]", ""))
	end
	local variantName = name
	local from = 1
	while guideName do
		local first, last = name:find(" - ", from, true)
		if not first then
			break
		end
		local rest = plain(name:sub(last + 1))
		if rest ~= "" and plain(guideName):sub(1, #rest) == rest then
			variantName = name:sub(1, first - 1)
			break
		end
		from = first + 1
	end
	t_insert(variants, { guide = guideName, name = variantName, buildFile = buildFile })
end

local function addPage(variants, text)
	local start = 1
	if not text:match("^%s*{") then
		_, start = text:find("window.__PRELOADED_STATE__=", 1, true)
		if not start then
			error("This file has no guide in it.", 0)
		end
		start = start + 1
	end
	local guide = findGuide(decode(text, start).poe2State, 0)
	if not guide then
		error("This is not a Path of Exile 2 build guide.", 0)
	end
	local names = {}
	for _, section in ipairs(guide.content or {}) do
		for _, child in ipairs(section.data and section.data.childrenVariants or {}) do
			names[child.id] = child.title or child.name
		end
	end
	for _, variant in ipairs(guide.data.buildVariants.values) do
		t_insert(variants, { guide = trim(guide.data.name), name = names[variant.id] or "Variant " .. variant.id, variant = variant })
	end
end
--- Reads every variant in the given files, in order.
--- @param paths table Full paths of .zip, .build or saved guide page files
--- @return table? variants For M.Import, or nil on failure
--- @return string? errMsg
function M.ReadGuides(paths)
	local variants = {}
	local ok, errMsg = pcall(function()
		for _, path in ipairs(paths) do
			local fileName = path:match("([^/\\]+)$")
			local extension = fileName:match("%.(%w+)$")
			extension = extension and extension:lower()
			if extension == "zip" then
				-- Browsers add " (1)" when the same guide is downloaded twice
				-- Windows file names aren't UTF-8, so accented letters would make the saved build unreadable
				local guideName = trim((fileName:gsub("%.%w+$", ""):gsub("[\128-\255]", ""):gsub(" %(%d+%)$", "")))
				for _, text in ipairs(readZip(path)) do
					addBuildFile(variants, text, guideName)
				end
			elseif extension == "build" then
				addBuildFile(variants, readFile(path))
			else
				addPage(variants, readFile(path))
			end
		end
	end)
	if not ok then
		return nil, errMsg
	end
	return variants
end

--- Adds each variant to the build as a loadout. The active loadout stays active and is not changed,
--- except that an unnamed one is given a name.
--- @param build table
--- @param variants table From M.ReadGuides
--- @return table results One { loadout, ascendancy, counts, disconnected, unresolved } per variant
function M.Import(build, variants)
	local unresolved, counts
	local function missing(kind, id, where)
		t_insert(unresolved, { kind = kind, id = id, where = where })
	end
	local function slug(name)
		return (name:lower():gsub("['’,:]", ""):gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", ""))
	end
	-- Looks up entries by their name, or keys when no name function is given.
	local function bySlug(list, name)
		local out = {}
		for key, value in pairs(list) do
			out[slug(name and name(value) or key)] = name and value or key
		end
		return out
	end

	-- The character keeps its own loadout. Name it, unless the build already uses names.
	local ownSpec, ownGroup = build.spec, build.mainSocketGroup
	if #build.treeTab.specList == 1 and (ownSpec.title or "Default") == "Default" then
		build:RenameLoadout("Default", "My character (level " .. build.characterLevel .. " " .. ownSpec.curAscendClassName .. ")")
	end
	local ownName = ownSpec.title
	local ownConfig = build.configTab.activeConfigSetId

	local ascendancies = {}
	for id, ascendancy in pairs(ownSpec.tree.internalAscendNameMap) do
		ascendancies[ascendancy.ascendClass.name] = id
	end
	local gems = bySlug(data.gems, function(gem) return gem.name end)
	-- PoB drops the numeral from some first-tier supports, such as Remnant Potency.
	local function findGem(id)
		return gems[id] or gems[id:gsub("%-i$", "")]
	end
	-- Items. The guide names a base and modifier tiers. Rolls use PoB's default item affix quality.
	local tab = build.itemsTab
	local bases = bySlug(data.itemBasesByName)
	local uniques = bySlug(main.uniqueDB.list, function(item) return item.title or item.name end)
	local runes = bySlug(data.itemMods.Runes)
	local anointments = {}
	for _, node in pairs(ownSpec.tree.nodes) do
		if node.stringId then
			anointments[node.stringId] = node
		end
	end
	local function findMod(id, base)
		local kind = (base.type == "Jewel" or base.type == "Charm" or base.type == "Flask") and base.type
		if kind and data.itemMods[kind] and data.itemMods[kind][id] then
			return data.itemMods[kind][id]
		end
		if data.itemMods.Item[id] then
			return data.itemMods.Item[id]
		end
		for _, group in pairs(data.itemMods) do
			if type(group[id]) == "table" and group[id].affix then
				return group[id]
			end
		end
	end
	local function makeItem(entry, prefixes, suffixes, where)
		if entry.isUnique then
			local unique = uniques[entry.slug]
			if not unique then
				missing("unique", entry.slug, where)
				return
			end
			-- The guide's IDs for a unique's own rolls are not the game's, so PoB's default version is used.
			for _, list in ipairs({ prefixes or {}, suffixes or {} }) do
				for _, affix in ipairs(list) do
					local id = type(affix) == "table" and affix.slug or affix
					if type(id) == "string" and id ~= "" then
						missing("unique modifier", id, where)
					end
				end
			end
			return new("Item"):Item(unique:BuildRaw())
		end
		local baseName = bases[entry.slug]
		local base = baseName and data.itemBasesByName[baseName][1]
		if not base then
			missing("base", entry.slug, where)
			return
		end
		local lines = {}
		for _, list in ipairs({ prefixes or {}, suffixes or {} }) do
			for _, affix in ipairs(list) do
				local id = type(affix) == "table" and affix.slug or affix
				if type(id) == "string" and id ~= "" then
					local mod = findMod(id, base)
					if mod then
						counts.modifiers = counts.modifiers + 1
						for _, line in ipairs(mod) do
							t_insert(lines, "{range:" .. (main.defaultItemAffixQuality or 0.5) .. "}" .. line)
						end
					else
						missing("modifier", id, where)
					end
				end
			end
		end
		local isMagicOnly = base.type == "Flask" or base.type == "Charm"
		local implicit = {}
		for line in (base.implicit or ""):gmatch("[^\n]+") do
			t_insert(implicit, "{range:0.5}" .. line)
		end
		local header = isMagicOnly and { "Rarity: MAGIC", baseName } or { "Rarity: RARE", "Guide " .. where, baseName }
		t_insert(header, "Implicits: " .. #implicit)
		return new("Item"):Item(t_concat(header, "\n") .. "\n" .. t_concat(implicit, "\n") .. (#implicit > 0 and "\n" or "") .. t_concat(lines, "\n"))
	end

	local fileSlots = {}
	for slotName, place in pairs(data.buildFileInventorySlotMap) do
		fileSlots[place.id .. ":" .. (place.slot_x or 0)] = slotName
	end

	local function importVariant(title, variant, buildFile)
		unresolved, counts = {}, { items = 0, modifiers = 0, passives = 0, gems = 0, jewels = 0 }
		-- An empty variant, so the page-only steps below have nothing to do for a build file.
		variant = variant or { passiveTree = {}, skillGems = { gems = {} }, equipment = {} }
		-- Passive tree, through the importer PoB already has for .build files.
		local spec = new("PassiveSpec"):PassiveSpec(build, latestTreeVersion)
		spec.title = title
		local planner = buildFile or { passives = {}, skills = {} }
		local seen = {}
		local function addPassive(nodeSlug, weaponSet, attribute)
			local node = spec.tree.nodes[tonumber(nodeSlug:match("^node%-(%d+)$"))]
			if node and node.stringId then
				-- This is the wording PoB's importer recognises as an attribute choice.
				t_insert(planner.passives, { id = node.stringId, weapon_set = weaponSet, additional_text = attribute and "Allocate " .. attribute })
				planner.ascendancy = planner.ascendancy or ascendancies[node.ascendancyName]
			else
				missing("passive", nodeSlug, "tree")
			end
		end
		local function addPassives(tree, weaponSet)
			for _, nodeSlug in ipairs(type(tree) == "table" and tree.selectedSlugs or {}) do
				addPassive(nodeSlug, weaponSet)
			end
		end
		addPassives(variant.passiveTree.mainTree)
		addPassives(variant.passiveTree.ascendancyTree)
		addPassives(variant.passiveTree.set1Tree, 1)
		addPassives(variant.passiveTree.set2Tree, 2)
		-- Attribute passives are listed separately, and only some of them are repeated in the trees above.
		for _, entry in ipairs(variant.passiveTree.attributeNodes or {}) do
			addPassive(entry.nodeSlug, nil, entry.attribute ~= "any" and entry.attribute or nil)
		end
		for _, passive in ipairs(planner.passives) do
			if not seen[passive.id] then
				seen[passive.id] = true
				counts.passives = counts.passives + 1
			end
		end
		-- Campaign rewards are passives too. Keep the ones this character has earned.
		local rewards = {}
		for id, node in pairs(ownSpec.allocNodes) do
			if node.isQuestReward and spec.tree.nodes[id] and not seen[spec.tree.nodes[id].stringId] then
				t_insert(rewards, id)
				t_insert(planner.passives, { id = spec.tree.nodes[id].stringId })
			end
		end
		counts.campaignRewards = #rewards
		spec:SelectClass(ownSpec.curClassId)
		local unknown, disconnected = BuildExportPoE2.ImportTree(spec, planner)
		for _, id in ipairs(rewards) do
			local choice = ownSpec.hashOverrides[id]
			if choice and choice.variantEffectId then
				assert(spec:SwitchVariantNode(id, choice.variantEffectId), "Could not copy the choice for " .. choice.dn)
				spec:ReplaceNode(spec.nodes[id], spec.hashOverrides[id])
			end
		end
		for _, id in ipairs(unknown) do
			missing("passive", id, "tree")
		end
		t_insert(build.treeTab.specList, spec)

		-- Skills, through the same importer.
		local levels = {}
		for _, gem in ipairs(variant.skillGems.gems) do
			local active = gem.activeSkill and findGem(gem.activeSkill.gemSlug)
			if active then
				local skill = { id = active.gameId, support_skills = {} }
				for _, entry in ipairs(gem.subSkills or {}) do
					local support = findGem(entry.gemSlug)
					if support then
						t_insert(skill.support_skills, support.gameId)
					else
						missing("gem", entry.gemSlug, gem.activeSkill.gemSlug)
					end
				end
				t_insert(planner.skills, skill)
				t_insert(levels, gem.activeSkill.level or false)
			else
				missing("gem", gem.activeSkill and gem.activeSkill.gemSlug or "none", "skills")
			end
		end
		local skillSet = build.skillsTab:NewSkillSet(nil, title)
		for _, id in ipairs(BuildExportPoE2.ImportSkills(build.skillsTab, skillSet, planner)) do
			missing("gem", id, "skills")
		end
		for i, group in ipairs(skillSet.socketGroupList) do
			counts.gems = counts.gems + #group.gemList
			if levels[i] then
				group.gemList[1].level = levels[i]
			end
		end
		tab:NewItemSet(nil, title)
		build.configTab:CopyConfigSet(ownConfig, title)
		-- Items and jewels go into whichever loadout is active.
		build:SyncLoadouts(true)
		build:SetActiveLoadout(assert(build:GetLoadoutByName(title), "Could not create loadout " .. title))
		assert(build.spec == spec, "The wrong tree became active for " .. title)

		local function equip(item, slotName)
			tab:AddItem(item, true)
			assert(tab.slots[slotName], "Unknown slot " .. slotName):SetSelItemId(item.id)
			counts.items = counts.items + 1
		end
		local slotMap = { amulet = "Amulet", belt = "Belt", body = "Body Armour", boots = "Boots", gloves = "Gloves", helmet = "Helmet",
			leftRing = "Ring 1", rightRing = "Ring 2", flask1 = "Flask 1", flask2 = "Flask 2", charm1 = "Charm 1", charm2 = "Charm 2", charm3 = "Charm 3" }
		local function addSlot(source, slotName)
			if type(source) ~= "table" or type(source.commonItem) ~= "table" then
				return
			end
			local entry = source.commonItem
			local item = makeItem(entry, entry.prefixes, entry.suffixes, slotName)
			if not item then
				return
			end
			if source.anointment then
				local node = anointments[source.anointment.slug:gsub("^anointment%-", "")]
				if node then
					t_insert(item.enchantModLines, { enchant = true, line = "Allocates " .. node.dn })
					item:BuildAndParseRaw()
				else
					missing("anointment", source.anointment.slug, slotName)
				end
			end
			local socketed = {}
			for _, rune in ipairs(source.runes or {}) do
				if runes[rune.slug] then
					t_insert(socketed, runes[rune.slug])
				else
					missing("rune", rune.slug, slotName)
				end
			end
			if #socketed > 0 then
				item.itemSocketCount = #socketed
				for i = 1, #socketed do
					item.sockets[i] = { group = i - 1 }
					item.runes[i] = socketed[i]
				end
				item:UpdateRunes()
				item:BuildAndParseRaw()
			end
			equip(item, slotName)
		end
		for key, slotName in pairs(slotMap) do
			addSlot(variant.equipment[key], slotName)
		end
		for key, slotName in pairs({ mainHand = "Weapon 1", offHand = "Weapon 2" }) do
			local hand = variant.equipment[key] or {}
			addSlot(hand.set1, slotName)
			addSlot(hand.set2, slotName .. " Swap")
		end
		for _, jewel in ipairs(variant.passiveTree.jewels or {}) do
			local nodeId = tonumber(jewel.nodeSlug:match("%d+"))
			local item = makeItem({ slug = jewel.jewelSlug, isUnique = jewel.isUnique }, jewel.prefixSlugs, jewel.suffixSlugs, "Jewel " .. nodeId)
			if item and tab.slots["Jewel " .. nodeId] then
				equip(item, "Jewel " .. nodeId)
				counts.jewels = counts.jewels + 1
			elseif item then
				missing("jewel socket", tostring(nodeId), jewel.jewelSlug)
			end
		end

		-- The build file describes an item as its base, then numbered modifier lines.
		for _, entry in ipairs(buildFile and buildFile.inventory_slots or {}) do
			local slotX = entry.slot_x or 0
			-- Mobalytics numbers charms from Charm1. PoB's own files continue from the flasks.
			local slotName = entry.inventory_id == "Charm1" and "Charm " .. slotX + 1 or fileSlots[entry.inventory_id .. ":" .. slotX]
			if not slotName then
				missing("slot", entry.inventory_id .. ":" .. slotX, "gear")
			elseif entry.unique_name then
				local item = makeItem({ slug = slug(entry.unique_name), isUnique = true }, nil, nil, slotName)
				if item then
					equip(item, slotName)
				end
			else
				local lines = {}
				for line in (entry.additional_text or ""):gmatch("[^\r\n]+") do
					t_insert(lines, (line:gsub("^%d+%.%s+", "")))
				end
				local item = makeItem({ slug = slug(t_remove(lines, 1) or "") }, nil, nil, slotName)
				if item then
					for _, line in ipairs(lines) do
						t_insert(item.explicitModLines, { line = line })
					end
					item:BuildAndParseRaw()
					for _, modLine in ipairs(item.explicitModLines) do
						if modLine.extra or not modLine.modList or #modLine.modList == 0 then
							missing("modifier", modLine.line, slotName)
						else
							counts.modifiers = counts.modifiers + 1
						end
					end
					equip(item, slotName)
				end
			end
		end

		return { loadout = title, ascendancy = spec.curAscendClassName, counts = counts, disconnected = disconnected, unresolved = unresolved }
	end

	local used = {}
	for _, spec in ipairs(build.treeTab.specList) do
		used[spec.title or "Default"] = true
	end
	local results = {}
	for _, entry in ipairs(variants) do
		-- PoB gives braces and colour codes in a loadout name a special meaning.
		local title = trim(((entry.name .. (entry.guide and " - " .. shortGuideName(entry.guide) or "")):gsub("[{}%^]", "")))
		local unique, number = title, 1
		while used[unique] do
			number = number + 1
			unique = title .. " (" .. number .. ")"
		end
		used[unique] = true
		t_insert(results, importVariant(unique, entry.variant, entry.buildFile))
	end

	build:SyncLoadouts(true)
	build:SetActiveLoadout(assert(build:GetLoadoutByName(ownName), "The build's own loadout is missing"))
	build.mainSocketGroup = ownGroup
	-- In automatic mode PoB works out a level for each loadout from its passives. Leave a level the user
	-- set alone if automatic mode would change it.
	if not build.characterLevelAutoMode then
		local ownLevel = build.characterLevel
		build.characterLevelAutoMode = true
		build:EstimatePlayerProgress()
		if build.characterLevel ~= ownLevel then
			build.characterLevelAutoMode = false
			build.characterLevel = ownLevel
			build.controls.characterLevel:SetText(ownLevel)
			build.configTab:BuildModList()
		end
		build.controls.levelScalingButton.label = build.characterLevelAutoMode and "Auto" or "Manual"
	end
	build.modFlag = true
	build.buildFlag = true
	return results
end

return M
