#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <propkey.h>
#include <propvarutil.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <windows.h>
#include <wrl/client.h>

#include <string>

#include "flutter_window.h"
#include "utils.h"
#include "window_geometry.h"

namespace {

/// 应用名。必须与 Dart 侧 `SystemNotifications._appName`、`Runner.rc` 的 ProductName
/// 保持一致：通知的 AUMID 与开始菜单快捷方式都用它命名（`local_notifier` 的约定）。
constexpr wchar_t kAppName[] = L"ComfyHub";

// 这个文件能不能建出来并写进去（用完即删）。
bool FileWritable(const std::wstring& path) {
  HANDLE handle = ::CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                                CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, nullptr);
  if (handle == INVALID_HANDLE_VALUE) {
    return false;
  }
  ::CloseHandle(handle);
  ::DeleteFileW(path.c_str());
  return true;
}

std::wstring ExecutableDir() {
  wchar_t buffer[MAX_PATH + 1] = {0};
  const DWORD len = ::GetModuleFileNameW(nullptr, buffer, MAX_PATH);
  std::wstring path(buffer, len);
  const size_t slash = path.find_last_of(L"\\/");
  return slash == std::wstring::npos ? std::wstring() : path.substr(0, slash);
}

bool FileExists(const std::wstring& path) {
  return ::GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES;
}

// 现象："flutter run -d windows 打开应用后调试连接断开"：
// 受限会话（AI 助手的文件沙箱）会把"映像在工作区内"的进程整个关在工作区里 ——
// 工作区之外一个字节都写不了，连自己的 `%TEMP%` 都写不了。而 debug 版的
// VM service 要在 temp 里建 DevFS 目录，于是 flutter run 当场崩：
//
//   _createDevFS: Unexpected exception: PathAccessException: Creation of temporary
//   directory failed, path = 'C:\Users\...\AppData\Local\Temp' (OS Error: 拒绝访问。, errno = 5)
//
// Dart 侧救不了：DevFS 是 VM service 直接用 `Directory.systemTemp` 建的，而
// systemTemp 取自**本进程的 TMP/TEMP** —— 只有在引擎（Dart VM）起来之前设才有效，
// 所以这一步必须在这里、`FlutterWindow` 之前做（放在 Dart 的 main() 里已经晚了）。
//
// ⚠ 2026-09-29 把方向反过来了：原来"默认 temp 建得出文件就什么都不做、不可用才退到
// `<根>\.run\tmp`"。那个探针判据不可靠（能不能写取决于**进程的映像位置**，见 AGENTS §12），
// 而且方向本身错了 —— 临时文件也是 ComfyHub 自己产生的内容，按"自己产生的内容存在自身
// 文件夹内"这条，它默认就该在 `<根>\.run\tmp`。所以现在**无条件**指过去；
// 认不出工作区根时保持原样（不猜路径），让上层照旧报错。
/// 往上找运行根目录，判据与 Dart 侧 `lib/core/backend_paths.dart` 的
/// `detectRoot` 保持一致：先认源码树（`server-rs\Cargo.toml`，或不是发布包的
/// `db\schema.sqlite.sql`），整条链都没有源码树时才回退到发布包根（旁边带
/// `backend\comfyhub-server-rs.exe`）。不能只认旧的 `scripts\comfyhub.ps1`：
/// 这个脚本在当前仓库里已经不存在，会认不出工作区，窗口位置就无处可存。
std::wstring WorkspaceRoot() {
  std::wstring dir = ExecutableDir();
  std::wstring bundle_root;
  for (int depth = 0; depth < 8 && !dir.empty(); depth++) {
    const bool bundle =
        FileExists(dir + L"\\backend\\comfyhub-server-rs.exe");
    if (FileExists(dir + L"\\server-rs\\Cargo.toml") ||
        (FileExists(dir + L"\\db\\schema.sqlite.sql") && !bundle)) {
      return dir;
    }
    if (bundle && bundle_root.empty()) {
      bundle_root = dir;
    }
    const size_t slash = dir.find_last_of(L"\\/");
    if (slash == std::wstring::npos) {
      break;
    }
    const std::wstring parent = dir.substr(0, slash);
    if (parent == dir) {
      break;
    }
    dir = parent;
  }
  return bundle_root;
}

void EnsureWritableTempDir() {
  const std::wstring root = WorkspaceRoot();
  if (root.empty()) {
    return;  // 认不出工作区：保持原样，让上层照旧报错（不猜路径）
  }

  const std::wstring run_dir = root + L"\\.run";
  const std::wstring tmp_dir = run_dir + L"\\tmp";
  ::CreateDirectoryW(run_dir.c_str(), nullptr);
  ::CreateDirectoryW(tmp_dir.c_str(), nullptr);
  const std::wstring probe = tmp_dir + L"\\comfyhub-temp-probe-" +
                             std::to_wstring(::GetCurrentProcessId()) + L".tmp";
  if (!FileWritable(probe)) {
    return;  // 连工作区里的 temp 都写不了：别把 TMP 指到一个更坏的地方
  }
  ::SetEnvironmentVariableW(L"TMP", tmp_dir.c_str());
  ::SetEnvironmentVariableW(L"TEMP", tmp_dir.c_str());
}

/// 把通知 / 任务栏图标依赖的 AUMID 快捷方式修回**当前这个 exe**。
///
/// 任务栏按 AUMID 找应用图标。`local_notifier`（WinToast）把 AUMID 登记在
/// `%APPDATA%\Microsoft\Windows\Start Menu\Programs\ComfyHub.lnk`，但它只校验
/// 快捷方式里的 AUMID、**不校验它指向哪个 exe**：在 `build\...\Debug` 里跑过一次之后，
/// 这份快捷方式就固定指着那个 Debug exe。Debug 产物被 `flutter clean` 清掉以后，
/// Windows 仍按 AUMID 把运行中的窗口归到这份"目标已不存在"的快捷方式上 ——
/// 任务栏画成空白页图标（2026-12-06 用户报的「发行版图标丢失」）。
/// ⚠ 这一路**只影响任务栏**：exe 自己的图标资源、窗口类图标、标题栏都是好的，
/// 所以修完 `app_icon.ico` 只看标题栏会以为已经好了。
///
/// 在建窗之前修：任务栏按钮一出现拿到的就是正确图标。失败按 best-effort 处理
/// （通知本身是顺带提醒，不能拦住启动），只打一行调试输出。
void RepairAppShortcut() {
  wchar_t appdata[MAX_PATH] = {0};
  if (::GetEnvironmentVariableW(L"APPDATA", appdata, MAX_PATH) == 0) {
    return;
  }

  wchar_t exe[MAX_PATH] = {0};
  const DWORD exe_length = ::GetModuleFileNameW(nullptr, exe, MAX_PATH);
  if (exe_length == 0 || exe_length >= MAX_PATH) {
    return;
  }

  std::wstring link_path(appdata);
  link_path += L"\\Microsoft\\Windows\\Start Menu\\Programs\\";
  link_path += kAppName;
  link_path += L".lnk";

  // 1) 先只读地看一眼现有快捷方式：目标 / 图标 / AUMID 三样都对就什么都不做。
  //    读和写用两份独立对象 —— `IPersistFile::Load(..., STGM_READ)` 之后同一个对象
  //    再 `Save` 不可靠（本次实测：Load 过的那份 Save 静默失败，快捷方式原地不动）。
  bool current = false;
  {
    Microsoft::WRL::ComPtr<IShellLinkW> existing;
    Microsoft::WRL::ComPtr<IPersistFile> existing_persist;
    if (SUCCEEDED(::CoCreateInstance(CLSID_ShellLink, nullptr,
                                     CLSCTX_INPROC_SERVER,
                                     IID_PPV_ARGS(&existing))) &&
        SUCCEEDED(existing.As(&existing_persist)) &&
        SUCCEEDED(existing_persist->Load(link_path.c_str(), STGM_READ))) {
      wchar_t target[MAX_PATH] = {0};
      wchar_t icon_path[MAX_PATH] = {0};
      int icon_index = 0;
      WIN32_FIND_DATAW find_data{};
      const bool target_ok =
          SUCCEEDED(existing->GetPath(target, MAX_PATH, &find_data,
                                      SLGP_RAWPATH)) &&
          ::_wcsicmp(target, exe) == 0;
      const bool icon_ok =
          SUCCEEDED(existing->GetIconLocation(icon_path, MAX_PATH,
                                              &icon_index)) &&
          ::_wcsicmp(icon_path, exe) == 0 && icon_index == 0;

      bool aumid_ok = false;
      Microsoft::WRL::ComPtr<IPropertyStore> store;
      PROPVARIANT app_id;
      ::PropVariantInit(&app_id);
      if (SUCCEEDED(existing.As(&store)) &&
          SUCCEEDED(store->GetValue(PKEY_AppUserModel_ID, &app_id))) {
        wchar_t aumid[MAX_PATH] = {0};
        aumid_ok = SUCCEEDED(::PropVariantToString(app_id, aumid, MAX_PATH)) &&
                   ::wcscmp(aumid, kAppName) == 0;
      }
      ::PropVariantClear(&app_id);
      current = target_ok && icon_ok && aumid_ok;
    }
  }
  if (current) {
    return;
  }

  // 2) 写一份新的：目标 = 当前 exe，工作目录 = 它所在目录，图标 = exe 自己（索引 0），
  //    AUMID 保持 `local_notifier` 用的那个值。
  Microsoft::WRL::ComPtr<IShellLinkW> link;
  if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&link)))) {
    return;
  }
  Microsoft::WRL::ComPtr<IPersistFile> persist;
  if (FAILED(link.As(&persist))) {
    return;
  }

  const std::wstring exe_path(exe);
  const size_t slash = exe_path.find_last_of(L"\\/");
  const std::wstring working_dir =
      slash == std::wstring::npos ? std::wstring() : exe_path.substr(0, slash);

  bool ok = SUCCEEDED(link->SetPath(exe)) &&
            SUCCEEDED(link->SetArguments(L"")) &&
            SUCCEEDED(link->SetWorkingDirectory(working_dir.c_str())) &&
            SUCCEEDED(link->SetIconLocation(exe, 0));
  if (ok) {
    Microsoft::WRL::ComPtr<IPropertyStore> store;
    PROPVARIANT app_id;
    ::PropVariantInit(&app_id);
    ok = SUCCEEDED(link.As(&store)) &&
         SUCCEEDED(::InitPropVariantFromString(kAppName, &app_id)) &&
         SUCCEEDED(store->SetValue(PKEY_AppUserModel_ID, app_id)) &&
         SUCCEEDED(store->Commit());
    ::PropVariantClear(&app_id);
  }
  if (ok) {
    ok = SUCCEEDED(persist->Save(link_path.c_str(), TRUE));
    if (ok) {
      // 让资源管理器重读这个目录里的条目（SHCNE_UPDATEITEM 要 PIDL，
      // 这里给的是路径，改用按目录刷新的安全形式）。
      const size_t folder_slash = link_path.find_last_of(L"\\/");
      const std::wstring programs_dir =
          folder_slash == std::wstring::npos ? std::wstring()
                                             : link_path.substr(0, folder_slash);
      if (!programs_dir.empty()) {
        ::SHChangeNotify(SHCNE_UPDATEDIR, SHCNF_PATHW | SHCNF_FLUSH,
                         programs_dir.c_str(), nullptr);
      }
    }
  }
  if (!ok) {
    ::OutputDebugStringW(
        L"[comfyhub] 通知快捷方式修复失败：任务栏图标可能仍是空白页\n");
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // 必须在 FlutterWindow（= 起引擎 / Dart VM）之前：DevFS 用的是 Dart 的
  // Directory.systemTemp，而它取自本进程的 TMP/TEMP。
  EnsureWritableTempDir();
  // 窗口位置记忆落在 `<工作区根>\app-support`（不占设置项，也不写用户目录）。
  // 必须在建主窗口之前加载：下面会用上次记下的外框来还原主窗口。
  InitializeWindowGeometry(WorkspaceRoot());

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // 必须比建窗早：任务栏按钮一出现就会按 AUMID 去读这份快捷方式（见函数注释）。
  RepairAppShortcut();

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1440, 920);
  if (!window.Create(L"ComfyHub", origin, size)) {
    return EXIT_FAILURE;
  }
  // 主窗口刚创建时还是隐藏的；在这里还原上次的普通状态外框，用户不会看到
  // "先出现在默认位置、再跳到上次位置"。
  ApplySavedWindowBounds(window.GetHandle(), "main");
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
