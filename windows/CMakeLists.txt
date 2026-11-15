# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(ComfyHub LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
#
# ⚠ 改名后必须清一次 CMake 缓存（`flutter clean`，或删 build\windows\x64\CMakeCache.txt）：
# 缓存里存着 `CMAKE_INSTALL_PREFIX=$<TARGET_FILE_DIR:旧名>`，旧 target 不存在时
# CMake 生成阶段直接报 "No target \"旧名\""（2026-11-14 把 viewer 改成 ComfyHub 时踩过）。
set(BINARY_NAME "ComfyHub")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# 源码里有中文（比如窗口标题），必须让 MSVC 按 UTF-8 解析，
# 否则在 936/GBK 代码页下会报 C4819/C2001（而且 /WX 会把警告升级成错误）。
if(MSVC)
  add_compile_options("/utf-8")
  # C++/WinRT 在 /std:c++17 下会 include <experimental/coroutine>，而 VS 17.14 /
  # MSVC 14.51（v18）把它的弃用升级成了 C2338 静态断言。webview_all_windows 1.4.5
  # 仍然走这条路（它自己的 CMakeLists 没有定义这个宏），所以逃生口还得留着 ——
  # 这是微软官方给的宏，只压警告、不改运行时行为。
  # 上游换到 C++20 <coroutine> 后删掉；升级插件时先重跑关窗回归（AGENTS §9.1）。
  add_compile_definitions(_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# === Skills 格式体检（每次构建都跑） ========================================
#
# `skills\builtin` 里的 SKILL.md 首行必须是 `---`。被字符串转义过的文件（首行 `\---`、
# 正文里的 `\\\[CHARACTER CARD]` / `300\~400` / `## 1\.`）在后端按"没有 frontmatter"
# 解析：description 取到空串，整份 skill 判成 `validationError: 缺少 description` ——
# 名单里还在、available 为 false、load_skill 取不到、系统提示也不注入。
#
# 这里在构建期调用 `scripts\check-skills.ps1`：先修正转义，再逐份核对 frontmatter；
# 修不好就让构建失败。`flutter build windows`（debug 与 release）都会跑，所以构建
# 产物里出不了"available: false"的坏 skill。判据只有那一个脚本（pack-release.ps1
# 也调它），别在这里再写一份。
#
# ⚠ 自定义 target 没有输出文件，每次构建都会执行；脚本本身是幂等的（没坏文件就只打印通过）。
#   失败时 MSBuild 只报 MSB8066（自定义生成退出码 1）；要看是哪几份 skill、哪一条不合法，
#   用 `flutter build windows -v`，或直接跑 `pwsh -File scripts\check-skills.ps1`。
find_program(COMFYHUB_PWSH NAMES pwsh pwsh.exe)
if(COMFYHUB_PWSH)
  add_custom_target(comfyhub_skills_check
    COMMAND "${COMFYHUB_PWSH}" -NoProfile -File
            "${CMAKE_CURRENT_SOURCE_DIR}/../scripts/check-skills.ps1"
            -Root "${CMAKE_CURRENT_SOURCE_DIR}/.."
    COMMENT "ComfyHub: 核对并修正 skills 的转义 / frontmatter"
    VERBATIM)
  add_dependencies(${BINARY_NAME} comfyhub_skills_check)
else()
  message(WARNING "ComfyHub: 找不到 pwsh，跳过 skills 体检（scripts/check-skills.ps1）")
endif()


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
# ⚠ 安装前缀**无条件**钉成 exe 所在目录（就地装配）：整个项目的前提是"产物目录自己
# 就是运行根"，`.db` / `storage` / `.run` 都落在它旁边。别依赖
# `CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT` —— CMake 4.x（本机 4.3.1）在全新
# configure 时不再可靠地给出它，前缀会退回默认的 `C:/Program Files/<工程名>`，
# 结果 DLL 与 `data\` 全装到 Program Files、产物目录只剩一个 exe（2026-11-14 踩过）。
set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# === ComfyHub 后端（Rust）作为 App 自己的资产 ==============================
#
# **release 构建时**先把后端编到最新，再装成 `<bundle>\backend\comfyhub-server-rs.exe`，
# 并把运行期要用的只读件（scripts\video-poster.ps1、db\、skills\builtin）一起装配 ——
# 于是 `build\windows\x64\runner\Release\` 本身就是一份完整可跑的发布包。
# App 启动时**直接执行**这个 exe（`lib\core\backend_paths.dart`），不再经过 pwsh。
#
# Debug **不安装**：debug 运行的是源码树中
# `server-rs\target\{release,debug}\` 那份，见 `backend_paths.dart` 的候选顺序。
#
# 具体做什么、为什么（含完整性标签那条）全在 windows\cmake\bundle_backend.cmake 里。
#
# ⚠ 两件事必须**显式用 install(CODE) 传进去**，别在脚本里直接读：
#   · 源码树根 —— 脚本里读不到 configure 期的 `CMAKE_CURRENT_SOURCE_DIR`；
#   · bundle 目录 —— 它的真值是生成器表达式 `$<TARGET_FILE_DIR:ComfyHub>`（见上面的
#     CMAKE_INSTALL_PREFIX），install 阶段读 `${CMAKE_INSTALL_PREFIX}` 只会拿到
#     **没展开的原字符串**（第一次就这么踩的：报 file cannot create directory: ...\$<TARGET_FILE_DIR:ComfyHub>\backend）。
install(CODE "set(COMFYHUB_SRC_ROOT \"${CMAKE_CURRENT_SOURCE_DIR}/..\")"
  COMPONENT Runtime)
install(CODE "set(COMFYHUB_BUNDLE_DIR \"$<TARGET_FILE_DIR:${BINARY_NAME}>\")"
  COMPONENT Runtime)
install(SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/cmake/bundle_backend.cmake"
  CONFIGURATIONS Release;Profile
  COMPONENT Runtime)
