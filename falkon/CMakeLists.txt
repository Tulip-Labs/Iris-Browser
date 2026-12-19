# Iris's page engine: a fork of Falkon (KDE's QtWebEngine browser, GPL 3.0).
#
# What is kept of Falkon is its engine: QtWebEngine and its profiles, the
# network layer and its URL interceptors, AdBlock, cookies, passwords and
# form filling, search engines, downloads and the falkon: pages. What is
# gone: its window, tab bar, menus, preferences dialogs and plugins (Iris
# draws its own interface in Odin), KDE Frameworks, X11, translations and
# the OCS store. The engine runs as its own process, iris-engine, shown by
# Iris inside a private compositor and spoken to over one socket (iris/).
cmake_minimum_required(VERSION 3.18)

set(RELEASE_SERVICE_VERSION "27.03.70")
project(Falkon VERSION ${RELEASE_SERVICE_VERSION})

set(QT_MIN_VERSION "6.4.0")

include(FeatureSummary)
find_package(ECM 5.240.0 REQUIRED CONFIG)
set(CMAKE_MODULE_PATH ${ECM_MODULE_PATH})

include(KDEInstallDirs)
include(KDECMakeSettings)
include(KDECompilerSettings NO_POLICY_SCOPE)
include(ECMQtDeclareLoggingCategory)

set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/lib")
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")

# no plugins are loaded from disk: the path is only for Falkon's code
set(FALKON_PLUGIN_PATH "${CMAKE_INSTALL_PREFIX}/lib/iris/falkon-plugins")

add_definitions(-DQT_NO_URL_CAST_FROM_STRING -DQT_USE_QSTRINGBUILDER -DQT_NO_CAST_TO_ASCII)
add_definitions(-DQT_NO_CONTEXTLESS_CONNECT)
# Iris is Wayland only
set(NO_X11 ON)

find_package(Qt6 ${QT_MIN_VERSION} REQUIRED COMPONENTS Core Gui Widgets Network Sql QuickWidgets PrintSupport WebChannel)
if(Qt6Network_VERSION VERSION_GREATER_EQUAL "6.9.0")
    find_package(Qt6 ${QT_MIN_VERSION} CONFIG REQUIRED NetworkPrivate)
endif()
find_package(Qt6WebEngineCore ${QT_MIN_VERSION} REQUIRED)
find_package(Qt6WebEngineWidgets ${QT_MIN_VERSION} REQUIRED)
option(DISABLE_DBUS "No D-Bus (desktop notifications go through Iris)" OFF)
if (NOT DISABLE_DBUS)
    find_package(Qt6 ${QT_MIN_VERSION} REQUIRED COMPONENTS DBus)
endif()
find_package(OpenSSL REQUIRED)

# Iris's Rust core (adblock-rust, Brave's engine): a static library with a flat C interface
set(IRIS_CORE_DIR "${CMAKE_SOURCE_DIR}/../core" CACHE PATH "Iris's Rust core")
set(IRIS_CORE_LIB "${IRIS_CORE_DIR}/target/release/libiris_core.a" CACHE FILEPATH "libiris_core.a")

configure_file(config.h.cmake ${CMAKE_BINARY_DIR}/src/config.h)

include_directories(
     ${CMAKE_SOURCE_DIR}/lib/3rdparty
     ${CMAKE_SOURCE_DIR}/lib/adblock
     ${CMAKE_SOURCE_DIR}/lib/app
     ${CMAKE_SOURCE_DIR}/lib/autofill
     ${CMAKE_SOURCE_DIR}/lib/bookmarks
     ${CMAKE_SOURCE_DIR}/lib/cookies
     ${CMAKE_SOURCE_DIR}/lib/downloads
     ${CMAKE_SOURCE_DIR}/lib/history
     ${CMAKE_SOURCE_DIR}/lib/navigation
     ${CMAKE_SOURCE_DIR}/lib/network
     ${CMAKE_SOURCE_DIR}/lib/notifications
     ${CMAKE_SOURCE_DIR}/lib/opensearch
     ${CMAKE_SOURCE_DIR}/lib/other
     ${CMAKE_SOURCE_DIR}/lib/plugins
     ${CMAKE_SOURCE_DIR}/lib/popupwindow
     ${CMAKE_SOURCE_DIR}/lib/preferences
     ${CMAKE_SOURCE_DIR}/lib/session
     ${CMAKE_SOURCE_DIR}/lib/sidebar
     ${CMAKE_SOURCE_DIR}/lib/tabwidget
     ${CMAKE_SOURCE_DIR}/lib/tools
     ${CMAKE_SOURCE_DIR}/lib/webengine
     ${CMAKE_SOURCE_DIR}/lib/webtab
     ${CMAKE_SOURCE_DIR}/iris
)

# the library keeps Falkon's binary layout (its sources include "../config.h")
add_subdirectory(lib src/lib)
add_subdirectory(iris)

feature_summary(WHAT ALL FATAL_ON_MISSING_REQUIRED_PACKAGES)
