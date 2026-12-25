set(config_names)
wired_check_headers(pty.h util.h)

wired_write_config(${CMAKE_CURRENT_BINARY_DIR}/config.h
	"WR_VERSION \"${PROJECT_VERSION}\""
	"WR_FULL_VERSION \"${WIRED_FULL_VERSION}\""
	"WR_PROTOCOL_VERSION \"1.1\""
	"WR_BUGREPORT \"axel@zankasoftware.com\"")

file(GLOB sources CONFIGURE_DEPENDS wire/*.c wire/*.h)

add_executable(wire ${sources})
target_include_directories(wire PRIVATE ${CMAKE_CURRENT_BINARY_DIR} wire)
target_compile_definitions(wire PRIVATE HAVE_CONFIG_H)
target_compile_options(wire PRIVATE -Wall -Wno-unknown-pragmas)
target_link_libraries(wire PRIVATE libwired edit)
