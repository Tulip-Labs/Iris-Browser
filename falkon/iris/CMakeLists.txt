# iris-engine: the process Iris runs its pages in (Falkon's library, Iris's Rust core)
set(CMAKE_CXX_STANDARD 17)
add_executable(iris-engine main.cpp host.cpp host.h brave.cpp brave.h iris_core.h)
target_include_directories(iris-engine PRIVATE ${CMAKE_BINARY_DIR}/src/lib)
target_link_libraries(iris-engine
    FalkonPrivate
    Qt6::Widgets
    Qt6::WebEngineWidgets
    Qt6::Network
    ${IRIS_CORE_LIB}
    pthread dl m
)
install(TARGETS iris-engine RUNTIME DESTINATION ${CMAKE_INSTALL_PREFIX}/libexec/iris)
