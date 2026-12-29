-- Path of Building
--
-- Module: Open File Dialog
-- Shows the standard Windows "Open" dialog. The host program has no function for this, so it is
-- called through LuaJIT's FFI.
--

local t_insert = table.insert

local M = {}

local OFN_NOCHANGEDIR = 0x8 -- PoB relies on its working directory
local OFN_HIDEREADONLY = 0x4
local OFN_ALLOWMULTISELECT = 0x200
local OFN_PATHMUSTEXIST = 0x800
local OFN_FILEMUSTEXIST = 0x1000
local OFN_EXPLORER = 0x80000
local CP_ACP = 0 -- the encoding io.open expects
local BUFFER_SIZE = 32768

local declared = false
local function declare(ffi)
	if declared then return end
	ffi.cdef[[
		typedef struct {
			uint32_t lStructSize;
			void *hwndOwner;
			void *hInstance;
			const uint16_t *lpstrFilter;
			uint16_t *lpstrCustomFilter;
			uint32_t nMaxCustFilter;
			uint32_t nFilterIndex;
			uint16_t *lpstrFile;
			uint32_t nMaxFile;
			uint16_t *lpstrFileTitle;
			uint32_t nMaxFileTitle;
			const uint16_t *lpstrInitialDir;
			const uint16_t *lpstrTitle;
			uint32_t Flags;
			uint16_t nFileOffset;
			uint16_t nFileExtension;
			const uint16_t *lpstrDefExt;
			intptr_t lCustData;
			void *lpfnHook;
			const uint16_t *lpTemplateName;
			void *pvReserved;
			uint32_t dwReserved;
			uint32_t FlagsEx;
		} PoB_OPENFILENAMEW;
		int GetOpenFileNameW(PoB_OPENFILENAMEW *);
		uint32_t CommDlgExtendedError(void);
		void *GetForegroundWindow(void);
		int MultiByteToWideChar(uint32_t, uint32_t, const char *, int, uint16_t *, int);
		int WideCharToMultiByte(uint32_t, uint32_t, const uint16_t *, int, char *, int, const char *, int *);
	]]
	declared = true
end

function M.IsAvailable()
	local ok, ffi = pcall(require, "ffi")
	return ok and ffi.os == "Windows"
end

--- Asks the user for one or more files.
--- @param title string
--- @param filterName string Shown in the file type list, e.g. "Build guides"
--- @param patterns string Semicolon separated, e.g. "*.zip;*.build"
--- @param initialDir string?
--- @return table? paths nil if the user cancelled or the dialog failed
--- @return string? errMsg Only set when the dialog failed
function M.Open(title, filterName, patterns, initialDir)
	local ffi = require("ffi")
	declare(ffi)
	local comdlg32, kernel32, user32 = ffi.load("comdlg32"), ffi.load("kernel32"), ffi.load("user32")

	local function toWide(text)
		text = text .. "\0"
		local length = kernel32.MultiByteToWideChar(CP_ACP, 0, text, #text, nil, 0)
		local buffer = ffi.new("uint16_t[?]", length)
		kernel32.MultiByteToWideChar(CP_ACP, 0, text, #text, buffer, length)
		return buffer
	end
	local function fromWide(pointer, length)
		local size = kernel32.WideCharToMultiByte(CP_ACP, 0, pointer, length, nil, 0, nil, nil)
		local buffer = ffi.new("char[?]", size)
		kernel32.WideCharToMultiByte(CP_ACP, 0, pointer, length, buffer, size, nil, nil)
		return ffi.string(buffer, size)
	end

	-- Keep the buffers in locals so they aren't collected while the dialog is open
	local wideTitle = toWide(title)
	local wideFilter = toWide(filterName .. " (" .. patterns .. ")\0" .. patterns .. "\0All files (*.*)\0*.*\0")
	local wideDir = initialDir and toWide(initialDir)
	local files = ffi.new("uint16_t[?]", BUFFER_SIZE)
	local request = ffi.new("PoB_OPENFILENAMEW")
	request.lStructSize = ffi.sizeof("PoB_OPENFILENAMEW")
	request.hwndOwner = user32.GetForegroundWindow()
	request.lpstrFilter = wideFilter
	request.nFilterIndex = 1
	request.lpstrFile = files
	request.nMaxFile = BUFFER_SIZE
	request.lpstrInitialDir = wideDir
	request.lpstrTitle = wideTitle
	request.Flags = OFN_NOCHANGEDIR + OFN_HIDEREADONLY + OFN_ALLOWMULTISELECT + OFN_PATHMUSTEXIST + OFN_FILEMUSTEXIST + OFN_EXPLORER

	if comdlg32.GetOpenFileNameW(request) == 0 then
		local code = comdlg32.CommDlgExtendedError()
		if code ~= 0 then
			return nil, string.format("Windows couldn't show the file dialog (error 0x%X).", code)
		end
		return nil
	end

	-- One file gives its full path. Several give the folder, then each file name. A blank entry ends the list.
	local parts = {}
	local start = 0
	while start < BUFFER_SIZE and files[start] ~= 0 do
		local finish = start
		while files[finish] ~= 0 do
			finish = finish + 1
		end
		t_insert(parts, fromWide(files + start, finish - start))
		start = finish + 1
	end
	if #parts == 1 then
		return parts
	end
	local paths = {}
	for i = 2, #parts do
		t_insert(paths, parts[1]:gsub("\\$", "") .. "\\" .. parts[i])
	end
	return paths
end

-- PoB's window can call back into Lua while the dialog is open, which compiled FFI calls don't allow
jit.off(M.Open)

return M
