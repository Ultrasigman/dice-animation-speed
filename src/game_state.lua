-- Mod Name: Animation Speed
local supported_build = "2026.11.30-aa562bc"
local entry_path = "src/game_state.lua"
local save_key = "animation_speed_multiplier"
local animation_speed = {minimum = 1, maximum = 8}
local labels = {
	en = "Animation Speed", ru = "Скорость анимаций", pl = "Szybkość animacji",
	zh = "动画速度", sv = "Animationshastighet", de = "Animationstempo",
	fr = "Vitesse des animations",
}

function animation_speed.get()
	local value = SAVE:get_var(save_key)
	if type(value) ~= "number" or value ~= value then return animation_speed.minimum end
	return math.clamp(math.floor(value + 0.5), animation_speed.minimum, animation_speed.maximum)
end

function animation_speed.set(value)
	SAVE:set_var(save_key, value)
end

function animation_speed.label()
	return labels[require("locale").get_code()] or labels.en
end

-- The save directory shadows game_state.lua. Read that entry from the original
-- source directly. The fused EXE uses an ordinary ZIP after its executable stub.
local function little_endian(bytes, position, size)
	local number = 0
	for index = position + size - 1, position, -1 do
		number = number * 256 + bytes:byte(index)
	end
	return number
end

local function read_zip_entry(file)
	local size = assert(file:seek("end"))
	local tail_start = math.max(0, size - 65557)
	assert(file:seek("set", tail_start))
	local tail = assert(file:read("*a"))
	local eocd
	for position = #tail - 21, 1, -1 do
		if tail:sub(position, position + 3) == "PK\5\6"
			and little_endian(tail, position + 20, 2) == #tail - position - 21
		then
			eocd = position
			break
		end
	end
	assert(eocd, "installed game ZIP directory is missing")

	local directory_size = little_endian(tail, eocd + 12, 4)
	local directory_start = tail_start + eocd - 1 - directory_size
	local zip_start = directory_start - little_endian(tail, eocd + 16, 4)
	assert(file:seek("set", directory_start))
	local directory = assert(file:read(directory_size))
	local position = 1
	while position + 45 <= #directory do
		assert(directory:sub(position, position + 3) == "PK\1\2", "invalid game ZIP directory entry")
		local name_length = little_endian(directory, position + 28, 2)
		local extra_length = little_endian(directory, position + 30, 2)
		local comment_length = little_endian(directory, position + 32, 2)
		local name_start = position + 46
		if directory:sub(name_start, name_start + name_length - 1) == entry_path then
			local offset = little_endian(directory, position + 42, 4)
			local compressed_size = little_endian(directory, position + 20, 4)
			local method = little_endian(directory, position + 10, 2)
			assert(file:seek("set", zip_start + offset))
			local header = assert(file:read(30))
			assert(header:sub(1, 4) == "PK\3\4", "invalid game ZIP entry")
			assert(file:seek("cur", little_endian(header, 27, 2) + little_endian(header, 29, 2)))
			local content = assert(file:read(compressed_size))
			if method == 0 then return content end
			assert(method == 8, "unsupported compression in game ZIP entry")
			return love.data.decompress("string", "deflate", content)
		end
		position = name_start + name_length + extra_length + comment_length
	end
	error("missing game file: " .. entry_path)
end

local function original_entry()
	local source = love.filesystem.getSource()
	local file = io.open(source .. "/" .. entry_path, "rb")
	if file then
		local content = file:read("*a")
		file:close()
		return content
	end

	file = assert(io.open(source, "rb"))
	local ok, result = pcall(read_zip_entry, file)
	file:close()
	assert(ok, result)
	return result
end

local function patch_once(source, marker, replacement)
	local first, last = source:find(marker, 1, true)
	assert(first and not source:find(marker, last + 1, true), "game source structure changed: " .. marker)
	return source:sub(1, first - 1) .. replacement .. source:sub(last + 1)
end

local function patch_options(source)
	source = patch_once(source, 'local value = ("%d%%"):format(args.get() / (self.range[2] - self.range[1]) * 100)',
		'local value = args.format_value and args.format_value(args.get())\n'
		.. '\t\t\t\t\tor ("%d%%"):format(args.get() / (self.range[2] - self.range[1]) * 100)')
	source = patch_once(source, "local gamepad_steps = 10", "local gamepad_steps = args.gamepad_steps or 10")
	source = patch_once(source, "SAVE.accessibility = {}", "SAVE.accessibility = {}\n\t\t\t\t\tanimation_speed.set(animation_speed.minimum)")
	local scroll_option = '\tadd_button({\n\t\tlabel = function(b) return TS("scroll bgs") end,'
	return patch_once(source, scroll_option, [[
	add_slider({
		label = animation_speed.label,
		range = {animation_speed.minimum, animation_speed.maximum},
		step = 1,
		gamepad_steps = animation_speed.maximum - animation_speed.minimum,
		format_value = function(value) return ("%d×"):format(value) end,
		get = animation_speed.get,
		set = animation_speed.set,
	})
]] .. scroll_option)
end

local function patch_dice(source)
	local state_import = 'local state = require("src.states.game")'
	source = patch_once(source, state_import, state_import .. [[

local function roll_multiplier(kernel)
	return kernel == state.k and animation_speed.get() or 1
end
]])
	local update_start = "update = function(self, dt)\n\t\t\t--keep shader updated"
	source = patch_once(source, update_start, [[update = function(self, dt)
			local roll_steps = self.rolling and roll_multiplier(k) or 1
			--keep shader updated]])
	source = patch_once(source, "TIME() + 0.1)", "TIME() + 0.1 / roll_steps)")
	source = patch_once(source, "state.roll_end_time = TIME() + 1.2",
		"state.roll_end_time = TIME() + 1.2 / roll_multiplier(k)")
	source = patch_once(source, "hop = function(self, z_vel)\n", [[hop = function(self, z_vel, motion_speed)
			self._hop_motion_speed = motion_speed
]])

	-- Advance the flight in fixed-size steps so fast rolls can land sooner.
	-- Keep the ordinary horizontal movement and collision update once per tick.
	local flight_start = "\t\t\t--handling z position"
	local flight_end = "\t\t\t-- lift a bit when held"
	local first = assert(source:find(flight_start, 1, true))
	local last = assert(source:find(flight_end, first, true))
	local flight = source:sub(first, last - 1):gsub("(\t[^\n]+)", "\t%1")
	return source:sub(1, first - 1) .. [[
			local flight_steps = math.max(roll_steps, self._hop_motion_speed or 1)
			for _ = 1, flight_steps do
]] .. flight .. [[
			end
			if self.z_vel == 0 then self._hop_motion_speed = nil end

]] .. source:sub(last)
end

local function patch_item(source)
	local publish = "\tlocal function publish_points_and_text_if_any(points, multiplier)"
	source = patch_once(source, publish, [[
	local function passive_roll_speed()
		local machine = k.state and k.state.machine
		if item.usage == "passive" and machine and machine:in_state("player_turn_roll_wait") then
			return animation_speed.get()
		end
		return 1
	end

]] .. publish)
	source = patch_once(source, "local wait_between_items = 0.5", "local wait_between_items = 0.5 / passive_roll_speed()")
	return patch_once(source, '\n\t\t\td:hop()\n\t\tend\n\t\taudio:play_now(table.pick_random({"roll_click_1", "roll_click_2", "roll_click_3"}), activate_var',
		'\n\t\t\td:hop(nil, passive_roll_speed())\n\t\tend\n\t\taudio:play_now(table.pick_random({"roll_click_1", "roll_click_2", "roll_click_3"}), activate_var')
end

local function patch_game(source)
	source = patch_once(source, "local wait_time = 0.5 * (SAVE.accessibility.fast_anim and 0.5 or 1)",
		"local wait_time = (SAVE.accessibility.fast_anim and 0.25 or 0.5) / animation_speed.get()")
	source = patch_once(source, "wait_or_button(wait_time or 1.0)",
		"wait_or_button((wait_time or 1.0) / animation_speed.get())")
	local start = assert(source:find("\t\tplayer_turn_play = {", 1, true))
	local stop = assert(source:find("\t\tplayer_turn_roll_wait = {", start, true))
	local scoring, replaced = source:sub(start, stop - 1):gsub(
		"wait_or_button%(0%.3%)", "wait_or_button(0.3 / animation_speed.get())")
	assert(replaced == 3, "score animation waits changed")
	return source:sub(1, start - 1) .. scoring .. source:sub(stop)
end

local function patch_timeline(source)
	local chunk = "local chunk = math.max(1, math.ceil((player_target - start) / (SAVE.accessibility.fast_anim and 20 or 240)))"
	if source:find(chunk, 1, true) then
		source = patch_once(source, chunk, [[local steps = (SAVE.accessibility.fast_anim and 20 or 240) / animation_speed.get()
					local chunk = math.max(1, math.ceil((player_target - start) / steps))]])
	else
		local points_per_pause = "local to_take = math.max(1, math.ceil(self.points.points / (SAVE.accessibility.fast_anim and 10 or 120)))"
		source = patch_once(source, points_per_pause, [[local speed = animation_speed.get()
				local to_take = math.max(1, math.ceil(self.points.points * speed / (SAVE.accessibility.fast_anim and 10 or 120)))
				local splashes = 0]])
		source = patch_once(source, "async.yield()", [[splashes = splashes + 1
						if splashes % speed == 0 then async.yield() end]])
	end
	return patch_once(source, "local frames = SAVE.accessibility.fast_anim and 10 or 90",
		"local frames = (SAVE.accessibility.fast_anim and 10 or 90) / animation_speed.get()")
end

local function prepare_loaders()
	local patches = {
		["src.states.options"] = patch_options,
		["src.entities.dice"] = patch_dice,
		["src.entities.item"] = patch_item,
		["src.states.game"] = patch_game,
		["src.entities.encounter_timeline"] = patch_timeline,
	}
	local loaders = {}
	for module_name, patch in pairs(patches) do
		assert(not package.loaded[module_name] and not package.preload[module_name], "module already registered: " .. module_name)
		local path = module_name:gsub("%.", "/") .. ".lua"
		local source = assert(love.filesystem.read(path))
		local patched = patch((source:gsub("\r\n", "\n")))
		local load_module = assert(loadstring("local animation_speed = select(2, ...)\n" .. patched, "@" .. path))
		loaders[module_name] = function(name) return load_module(name, animation_speed) end
	end
	return loaders
end

local boot = assert(loadstring(original_entry(), "@" .. entry_path))
if BUILD_ID ~= supported_build then
	print("Animation Speed was tested on " .. supported_build .. ", running on " .. tostring(BUILD_ID))
end
local ok, loaders = pcall(prepare_loaders)
if ok then
	for name, loader in pairs(loaders) do
		package.preload[name] = loader
	end
	print("Animation Speed enabled for " .. tostring(BUILD_ID))
else
	print("Animation Speed skipped: " .. tostring(loaders))
end
return boot(...)
