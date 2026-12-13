// Native Windows entry point. This file intentionally does not use the CLR.
// The embedded WinForms UI is started only after a read-only runtime check.
#define NOMINMAX
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <bcrypt.h>
#include <string>
#include <vector>
#include <sstream>
#include <algorithm>
#include <stdexcept>

#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "bcrypt.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "gdi32.lib")

namespace {
bool EnglishPreference() {
    wchar_t path[32768] = {};
    DWORD n = GetModuleFileNameW(nullptr,path,32768);
    if (!n || n>=32768) return false;
    std::wstring p(path,n);
    size_t i=p.find_last_of(L"\\/");
    if(i==std::wstring::npos)return false;
    p=p.substr(0,i)+L"\\save\\language.txt";
    HANDLE h=CreateFileW(p.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE,nullptr,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr);
    if(h==INVALID_HANDLE_VALUE)return false;
    char bytes[8]={};DWORD read=0;BOOL ok=ReadFile(h,bytes,7,&read,nullptr);CloseHandle(h);
    return ok&&read>=2&&bytes[0]=='e'&&bytes[1]=='n';
}
const wchar_t* Lang(const wchar_t* zh,const wchar_t* en){return EnglishPreference()?en:zh;}
const wchar_t* Title(){return Lang(L"Codex 上下文调整助手 · 环境检测",L"Codex Context Helper - Environment");}


const wchar_t* kHelp = L"https://learn.microsoft.com/dotnet/framework/install/";
HINSTANCE gInstance = nullptr;
HWND gDetail = nullptr;
HFONT gFont = nullptr;
bool gSimulate = false;
std::vector<std::wstring> gManagedArgs;
std::wstring gLastError;

std::wstring ErrorText(DWORD code) {
    wchar_t* value = nullptr;
    DWORD n = FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
        FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, code, 0, reinterpret_cast<wchar_t*>(&value), 0, nullptr);
    std::wstring text = n && value ? value : Lang(L"无法取得 Windows 错误说明。", L"Windows error description unavailable.");
    if (value) LocalFree(value);
    while (!text.empty() && (text.back() == L'\r' || text.back() == L'\n' || text.back() == L' ')) text.pop_back();
    return text + Lang(L"（Windows 错误 ", L" (Windows error ") + std::to_wstring(code) + Lang(L"）", L")");
}

std::wstring ExePath() {
    std::vector<wchar_t> buffer(32768);
    DWORD n = GetModuleFileNameW(nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (!n || n >= buffer.size()) throw std::runtime_error("Cannot read launcher path.");
    return std::wstring(buffer.data(), n);
}

std::wstring Parent(const std::wstring& path) {
    size_t pos = path.find_last_of(L"\\/");
    return pos == std::wstring::npos ? L"." : path.substr(0, pos);
}

bool FilePresent(const std::wstring& path) {
    DWORD a = GetFileAttributesW(path.c_str());
    return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

std::wstring Environment(const wchar_t* name) {
    DWORD n = GetEnvironmentVariableW(name, nullptr, 0);
    if (!n) return L"";
    std::vector<wchar_t> text(n);
    if (!GetEnvironmentVariableW(name, text.data(), n)) return L"";
    return text.data();
}

DWORD RegistryDword(const wchar_t* valueName, bool* found) {
    HKEY key = nullptr;
    DWORD data = 0, type = 0, size = sizeof(data);
    *found = false;
    LSTATUS status = RegOpenKeyExW(HKEY_LOCAL_MACHINE,
        L"SOFTWARE\\Microsoft\\NET Framework Setup\\NDP\\v4\\Full", 0,
        KEY_QUERY_VALUE | KEY_WOW64_64KEY, &key);
    if (status == ERROR_SUCCESS) {
        status = RegQueryValueExW(key, valueName, nullptr, &type, reinterpret_cast<BYTE*>(&data), &size);
        RegCloseKey(key);
        *found = status == ERROR_SUCCESS && type == REG_DWORD && size == sizeof(data);
    }
    return data;
}

struct Payload {
    const BYTE* bytes = nullptr;
    DWORD size = 0;
    std::wstring sha256;
    std::wstring error;
};

Payload ReadPayload() {
    Payload out;
    HRSRC resource = FindResourceW(gInstance, MAKEINTRESOURCEW(101), RT_RCDATA);
    if (!resource) { out.error = Lang(L"未找到内嵌主界面。", L"Embedded UI not found."); return out; }
    HGLOBAL loaded = LoadResource(gInstance, resource);
    out.size = SizeofResource(gInstance, resource);
    out.bytes = loaded ? static_cast<const BYTE*>(LockResource(loaded)) : nullptr;
    if (!out.bytes || !out.size) { out.error = Lang(L"内嵌主界面读取失败。", L"Cannot read embedded UI."); return out; }
    BCRYPT_ALG_HANDLE algorithm = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    NTSTATUS status = BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0);
    DWORD objectLength = 0, resultLength = 0;
    if (status >= 0) status = BCryptGetProperty(algorithm, BCRYPT_OBJECT_LENGTH,
        reinterpret_cast<PUCHAR>(&objectLength), sizeof(objectLength), &resultLength, 0);
    std::vector<BYTE> object(objectLength), digest(32);
    if (status >= 0) status = BCryptCreateHash(algorithm, &hash, object.data(), objectLength, nullptr, 0, 0);
    if (status >= 0) status = BCryptHashData(hash, const_cast<PUCHAR>(out.bytes), out.size, 0);
    if (status >= 0) status = BCryptFinishHash(hash, digest.data(), static_cast<ULONG>(digest.size()), 0);
    if (hash) BCryptDestroyHash(hash);
    if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
    if (status < 0) { out.error = Lang(L"内嵌主界面 SHA-256 校验计算失败。", L"Embedded UI SHA-256 calculation failed."); return out; }
    const wchar_t* hex = L"0123456789abcdef";
    for (BYTE b : digest) { out.sha256.push_back(hex[b >> 4]); out.sha256.push_back(hex[b & 15]); }
    return out;
}

struct Checks {
    std::wstring launcher;
    std::wstring os;
    std::wstring clr;
    bool registryInstalled = false;
    DWORD release = 0;
    bool clrPresent = false;
    bool runtimeReady = false;
    bool simulated = false;
    Payload payload;
};

Checks Scan() {
    Checks checks;
    checks.launcher = ExePath();
    typedef LONG (WINAPI* RtlGetVersionFn)(OSVERSIONINFOW*);
    OSVERSIONINFOW version = {}; version.dwOSVersionInfoSize = sizeof(version);
    auto getVersion = reinterpret_cast<RtlGetVersionFn>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion"));
    if (getVersion && getVersion(&version) == 0)
        checks.os = L"Windows " + std::to_wstring(version.dwMajorVersion) + L"." +
            std::to_wstring(version.dwMinorVersion) + Lang(L"，内部版本 ", L" build ") + std::to_wstring(version.dwBuildNumber) + Lang(L"（x64 启动入口）", L" (x64 launcher)");
    else checks.os = Lang(L"Windows（x64 启动入口；版本读取不可用）", L"Windows (x64 launcher; version unavailable)");
    bool found = false;
    checks.registryInstalled = RegistryDword(L"Install", &found) == 1 && found;
    checks.release = RegistryDword(L"Release", &found);
    if (!found) checks.release = 0;
    wchar_t windowsDir[32768] = {};
    UINT n = GetWindowsDirectoryW(windowsDir, 32768);
    if (n && n < 32768) checks.clr = std::wstring(windowsDir) + L"\\Microsoft.NET\\Framework64\\v4.0.30319\\clr.dll";
    checks.clrPresent = !checks.clr.empty() && FilePresent(checks.clr);
    checks.simulated = gSimulate;
    checks.runtimeReady = checks.registryInstalled && checks.clrPresent && !checks.simulated;
    checks.payload = ReadPayload();
    return checks;
}

std::string Utf8(const std::wstring& text) {
    if (text.empty()) return "";
    int n = WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
    if (!n) throw std::runtime_error("Cannot encode text.");
    std::string out(n, '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), &out[0], n, nullptr, nullptr);
    return out;
}

std::string Json(const std::wstring& text) {
    std::string escaped = "\"";
    for (unsigned char ch : Utf8(text)) {
        if (ch == '"') escaped += "\\\"";
        else if (ch == '\\') escaped += "\\\\";
        else if (ch == '\n') escaped += "\\n";
        else if (ch == '\r') escaped += "\\r";
        else if (ch == '\t') escaped += "\\t";
        else if (ch < 32) { const char* hex = "0123456789abcdef"; escaped += "\\u00"; escaped += hex[ch >> 4]; escaped += hex[ch & 15]; }
        else escaped.push_back(static_cast<char>(ch));
    }
    return escaped + "\"";
}

bool WriteReport(const std::wstring& path, const Checks& checks) {
    std::ostringstream text;
    text << "{\n  \"schema\": 1,\n  \"native_entry\": true,\n  \"launcher\": " << Json(checks.launcher)
        << ",\n  \"windows\": " << Json(checks.os) << ",\n  \"runtime_registry_installed\": " << (checks.registryInstalled ? "true" : "false")
        << ",\n  \"runtime_release\": " << checks.release << ",\n  \"clr_path\": " << Json(checks.clr)
        << ",\n  \"clr_present\": " << (checks.clrPresent ? "true" : "false") << ",\n  \"simulated_missing_runtime\": " << (checks.simulated ? "true" : "false")
        << ",\n  \"runtime_ready\": " << (checks.runtimeReady ? "true" : "false")
        << ",\n  \"payload_present\": " << (checks.payload.bytes && checks.payload.size ? "true" : "false")
        << ",\n  \"payload_bytes\": " << checks.payload.size << ",\n  \"payload_sha256\": " << Json(checks.payload.sha256)
        << ",\n  \"payload_error\": " << Json(checks.payload.error)
        << ",\n  \"managed_started\": false,\n  \"codex_authentication_checked\": false,\n  \"system_settings_modified\": false\n}\n";
    std::string out = text.str();
    HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    bool ok = WriteFile(file, out.data(), static_cast<DWORD>(out.size()), &written, nullptr) && written == out.size();
    CloseHandle(file);
    return ok;
}

bool SameBytes(const std::wstring& path, const Payload& payload) {
    HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    BY_HANDLE_FILE_INFORMATION info = {};
    bool same = GetFileInformationByHandle(file, &info) && !(info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) &&
        info.nFileSizeHigh == 0 && info.nFileSizeLow == payload.size;
    std::vector<BYTE> buffer(65536);
    DWORD offset = 0;
    while (same && offset < payload.size) {
        DWORD chunk = std::min<DWORD>(static_cast<DWORD>(buffer.size()), payload.size - offset), read = 0;
        same = ReadFile(file, buffer.data(), chunk, &read, nullptr) && read == chunk &&
            memcmp(buffer.data(), payload.bytes + offset, chunk) == 0;
        offset += read;
    }
    CloseHandle(file);
    return same;
}

void EnsureDirectory(const std::wstring& path) {
    int result = SHCreateDirectoryExW(nullptr, path.c_str(), nullptr);
    if (result != ERROR_SUCCESS && result != ERROR_ALREADY_EXISTS && result != ERROR_FILE_EXISTS)
        throw std::runtime_error("Cannot create UI cache directory.");
    DWORD attributes = GetFileAttributesW(path.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES || !(attributes & FILE_ATTRIBUTE_DIRECTORY) || (attributes & FILE_ATTRIBUTE_REPARSE_POINT))
        throw std::runtime_error("UI cache directory is unavailable or is a reparse point.");
}

std::wstring Extract(const Payload& payload) {
    if (!payload.error.empty() || !payload.bytes || payload.sha256.empty()) throw std::runtime_error("Embedded UI is unavailable.");
    wchar_t localAppData[32768] = {};
    if (FAILED(SHGetFolderPathW(nullptr, CSIDL_LOCAL_APPDATA, nullptr, SHGFP_TYPE_CURRENT, localAppData)))
        throw std::runtime_error("Cannot locate LocalAppData.");
    const std::wstring base = std::wstring(localAppData) + L"\\CodexContextHelper";
    EnsureDirectory(base);
    const std::wstring directory = base + L"\\" + payload.sha256;
    EnsureDirectory(directory);
    const std::wstring executable = directory + L"\\CodexContextHelper-ui.exe";
    if (SameBytes(executable, payload)) return executable;
    const std::wstring temporary = executable + L".tmp-" + std::to_wstring(GetCurrentProcessId()) + L"-" + std::to_wstring(GetTickCount64());
    HANDLE file = CreateFileW(temporary.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) throw std::runtime_error("Cannot extract embedded UI.");
    DWORD written = 0;
    bool ok = WriteFile(file, payload.bytes, payload.size, &written, nullptr) && written == payload.size && FlushFileBuffers(file);
    CloseHandle(file);
    if (!ok || !SameBytes(temporary, payload)) { DeleteFileW(temporary.c_str()); throw std::runtime_error("Extracted UI verification failed."); }
    if (!MoveFileExW(temporary.c_str(), executable.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        DeleteFileW(temporary.c_str()); throw std::runtime_error("Cannot save embedded UI cache.");
    }
    if (!SameBytes(executable, payload)) throw std::runtime_error("Saved UI verification failed.");
    return executable;
}

// Windows CRT quoting: preserve literal quotes, trailing backslashes and Unicode.
std::wstring Quote(const std::wstring& argument) {
    std::wstring out = L"\"";
    size_t slashes = 0;
    for (wchar_t ch : argument) {
        if (ch == L'\\') { ++slashes; continue; }
        if (ch == L'\"') { out.append(slashes * 2 + 1, L'\\'); out += ch; }
        else { out.append(slashes, L'\\'); out += ch; }
        slashes = 0;
    }
    out.append(slashes * 2, L'\\');
    return out + L"\"";
}

std::vector<wchar_t> ChildEnvironment(const std::wstring& directory) {
    LPWCH inherited = GetEnvironmentStringsW();
    if (!inherited) throw std::runtime_error("Cannot read process environment.");
    std::vector<std::wstring> entries;
    for (const wchar_t* item = inherited; *item; item += wcslen(item) + 1) {
        if (_wcsnicmp(item, L"CODEX_CONTEXT_HELPER_DIR=", 25) != 0) entries.push_back(item);
    }
    FreeEnvironmentStringsW(inherited);
    entries.push_back(L"CODEX_CONTEXT_HELPER_DIR=" + directory);
    std::sort(entries.begin(), entries.end(), [](const std::wstring& a, const std::wstring& b) { return _wcsicmp(a.c_str(), b.c_str()) < 0; });
    std::vector<wchar_t> block;
    for (const auto& item : entries) { block.insert(block.end(), item.begin(), item.end()); block.push_back(0); }
    block.push_back(0);
    return block;
}

int Launch(const Checks& checks) {
    try {
        const std::wstring exe = Extract(checks.payload);
        std::wstring command = Quote(exe);
        for (const auto& argument : gManagedArgs) command += L" " + Quote(argument);
        std::vector<wchar_t> mutableCommand(command.begin(), command.end()); mutableCommand.push_back(0);
        auto environment = ChildEnvironment(Parent(checks.launcher));
        STARTUPINFOW startup = {}; startup.cb = sizeof(startup);
        PROCESS_INFORMATION process = {};
        if (!CreateProcessW(exe.c_str(), mutableCommand.data(), nullptr, nullptr, FALSE,
            CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW, environment.data(), Parent(checks.launcher).c_str(), &startup, &process)) {
            gLastError = Lang(L"无法打开主界面：", L"Cannot open main UI: ") + ErrorText(GetLastError()); return 20;
        }
        CloseHandle(process.hThread);
        DWORD wait = WaitForSingleObject(process.hProcess, INFINITE), exitCode = 21;
        if (wait == WAIT_OBJECT_0) GetExitCodeProcess(process.hProcess, &exitCode);
        CloseHandle(process.hProcess);
        if (exitCode != 0) gLastError = Lang(L"主界面未能正常运行，返回错误码 ", L"Main UI exited with code ") + std::to_wstring(exitCode) + Lang(L"。请重新检测运行环境或重新下载完整便携版。", L". Recheck runtime or download the complete portable app.");
        return static_cast<int>(exitCode);
    } catch (const std::exception&) {
        gLastError = Lang(L"无法提取或启动内嵌主界面。请检查本地应用资料目录是否可写，并重新下载完整便携版。", L"Cannot extract or start embedded UI. Check local app data access and download the complete portable app.");
        return 22;
    }
}

std::wstring Detail(const Checks& checks) {
    std::wstring text = Lang(L"主界面需要 .NET Framework 4.x，本检测窗口仍可打开。\r\n\r\n", L"The main UI requires .NET Framework 4.x; this check window remains available.\r\n\r\n");
    if (!gLastError.empty()) text += Lang(L"启动结果：", L"Launch result: ") + gLastError + L"\r\n\r\n";
    text += Lang(L"Windows 系统：", L"Windows system: ") + checks.os + L"\r\n";
    text += Lang(L".NET Framework v4 Full：", L".NET Framework v4 Full: ") + std::wstring(checks.registryInstalled ? Lang(L"已发现安装记录", L"Installation record found") : Lang(L"未发现有效安装记录", L"No valid installation record")) + L"\r\n";
    if (checks.release) text += Lang(L".NET Release：", L".NET Release: ") + std::to_wstring(checks.release) + L"\r\n";
    text += Lang(L"CLR 文件：", L"CLR file: ") + std::wstring(checks.clrPresent ? Lang(L"存在", L"Present") : Lang(L"未找到", L"Not found")) + L"\r\n" + checks.clr + L"\r\n";
    if (checks.simulated) text += Lang(L"检测模式：模拟运行库缺失；未打开主界面。\r\n", L"Test mode: simulated missing runtime; main UI not opened.\r\n");
    text += Lang(L"内嵌主界面：", L"Embedded UI: ") + (checks.payload.error.empty() && checks.payload.bytes ? std::to_wstring(checks.payload.size) + Lang(L" 字节，已读取", L" bytes read") : checks.payload.error) + L"\r\n";
    text += Lang(L"软件位置：", L"App location: ") + checks.launcher + L"\r\n\r\n";
    text += Lang(L"处理建议：\r\n", L"Recommended action:\r\n");
    if (!checks.runtimeReady && !checks.simulated)
        text += Lang(L"• 在 Windows 功能中检查 .NET Framework 4.x；缺少时请按 Microsoft 官方说明安装受系统支持的版本。\r\n", L"- Check .NET Framework 4.x in Windows features; if missing, install a supported version using Microsoft instructions.\r\n");
    else if (checks.simulated) text += Lang(L"• 这是测试分支。关闭本窗口，正常打开程序即可使用已安装的运行库。\r\n", L"- Test mode. Close this window and reopen normally to use the installed runtime.\r\n");
    else text += Lang(L"• 运行库资料存在。若主界面启动失败，请检查本地应用资料目录权限，或修复 Windows 的 .NET Framework。\r\n", L"- Runtime data is present. If launch fails, check local app data permissions or repair .NET Framework.\r\n");
    text += Lang(L"• 本助手不会自动安装运行库、启动后台服务或修改 Codex 配置。\r\n", L"- The helper does not install runtimes, start services or modify Codex config automatically.\r\n");
    text += Lang(L"• 检测结果仅反映本地运行条件，不代表 Codex 已登录或具有模型使用权限。\r\n\r\n", L"- Local checks do not establish Codex login or model access.\r\n\r\n");
    text += Lang(L"Microsoft 官方安装说明：\r\n", L"Microsoft installation instructions:\r\n") + std::wstring(kHelp);
    return text;
}

LRESULT CALLBACK WindowProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message == WM_CREATE) {
        gFont = CreateFontW(-18, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Microsoft YaHei UI");
        gDetail = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", L"", WS_CHILD | WS_VISIBLE | ES_MULTILINE |
            ES_READONLY | ES_AUTOVSCROLL | WS_VSCROLL, 22, 22, 820, 526, window, nullptr, gInstance, nullptr);
        HWND retry = CreateWindowExW(0, L"BUTTON", Lang(L"重新检测", L"Recheck"), WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_DEFPUSHBUTTON,
            534, 568, 150, 46, window, reinterpret_cast<HMENU>(1001), gInstance, nullptr);
        HWND close = CreateWindowExW(0, L"BUTTON", Lang(L"关闭", L"Close"), WS_CHILD | WS_VISIBLE | WS_TABSTOP,
            702, 568, 140, 46, window, reinterpret_cast<HMENU>(1002), gInstance, nullptr);
        SendMessageW(gDetail, WM_SETFONT, reinterpret_cast<WPARAM>(gFont), TRUE);
        SendMessageW(retry, WM_SETFONT, reinterpret_cast<WPARAM>(gFont), TRUE);
        SendMessageW(close, WM_SETFONT, reinterpret_cast<WPARAM>(gFont), TRUE);
        SetWindowTextW(gDetail, Detail(Scan()).c_str());
        return 0;
    }
    if (message == WM_COMMAND && LOWORD(wParam) == 1002) { DestroyWindow(window); return 0; }
    if (message == WM_COMMAND && LOWORD(wParam) == 1001) {
        Checks checks = Scan();
        gLastError.clear();
        SetWindowTextW(gDetail, Detail(checks).c_str());
        if (checks.runtimeReady && checks.payload.error.empty()) {
            ShowWindow(window, SW_HIDE);
            int result = Launch(checks);
            if (!result) { DestroyWindow(window); return 0; }
            ShowWindow(window, SW_SHOW); SetForegroundWindow(window);
            SetWindowTextW(gDetail, Detail(checks).c_str());
        }
        return 0;
    }
    if (message == WM_CLOSE) { DestroyWindow(window); return 0; }
    if (message == WM_DESTROY) { if (gFont) { DeleteObject(gFont); gFont = nullptr; } PostQuitMessage(0); return 0; }
    return DefWindowProcW(window, message, wParam, lParam);
}

int ShowDiagnostics() {
    WNDCLASSW klass = {}; klass.lpfnWndProc = WindowProcedure; klass.hInstance = gInstance;
    klass.hCursor = LoadCursorW(nullptr, IDC_ARROW); klass.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    klass.lpszClassName = L"CodexContextHelperNativeCheck";
    if (!RegisterClassW(&klass) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return 30;
    RECT rectangle = { 0, 0, 864, 638 };
    const DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
    AdjustWindowRect(&rectangle, style, FALSE);
    HWND window = CreateWindowExW(0, klass.lpszClassName, Title(), style,
        CW_USEDEFAULT, CW_USEDEFAULT, rectangle.right - rectangle.left, rectangle.bottom - rectangle.top,
        nullptr, nullptr, gInstance, nullptr);
    if (!window) return 31;
    // ShowWindow's first call can be overridden by a hidden parent launch.
    // A required dependency prompt must remain visible even in that case.
    ShowWindow(window, SW_SHOWNORMAL); ShowWindow(window, SW_SHOW); UpdateWindow(window);
    MSG message = {};
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        if (!IsDialogMessageW(window, &message)) { TranslateMessage(&message); DispatchMessageW(&message); }
    }
    return static_cast<int>(message.wParam);
}
} // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
    gInstance = instance;
    try {
        int count = 0;
        LPWSTR* args = CommandLineToArgvW(GetCommandLineW(), &count);
        if (!args) return 2;
        std::wstring report;
        bool preview = false;
        for (int i = 1; i < count; ++i) {
            std::wstring argument = args[i];
            if (argument == L"--simulate-missing-runtime") gSimulate = true;
            else if (argument == L"--native-check-report") {
                if (++i >= count) { LocalFree(args); return 2; }
                report = args[i];
            } else { if (argument == L"--preview") preview = true; gManagedArgs.push_back(argument); }
        }
        LocalFree(args);
        Checks checks = Scan();
        if (!report.empty()) return WriteReport(report, checks) ? 0 : 3;
        if (checks.runtimeReady && checks.payload.error.empty()) {
            int result = Launch(checks);
            if (!result || preview) return result;
        } else if (preview) return 12;
        return ShowDiagnostics();
    } catch (const std::exception&) {
        MessageBoxW(nullptr, Lang(L"无法读取原生环境检测资料。请重新下载完整便携版并检查本地目录权限。", L"Cannot read native check data. Download the complete portable app and check local folder permissions."), Title(), MB_OK | MB_ICONERROR);
        return 32;
    }
}
