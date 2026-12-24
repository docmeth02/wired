find_path(READLINE_INCLUDE_DIR readline/readline.h REQUIRED)
find_library(READLINE_LIBRARY NAMES libreadline.a readline REQUIRED)

wired_write_config(${CMAKE_CURRENT_BINARY_DIR}/config.h
	"HAVE_DECL_RL_COMPLETION_DISPLAY_MATCHES_HOOK 1"
	"HAVE_RL_COMPLETION_MATCHES 1"
	"WR_VERSION \"1.1.3\""
	"WR_PROTOCOL_VERSION \"1.1\""
	"WR_BUGREPORT \"axel@zankasoftware.com\""
	"WI_REVISION ${WIRED_REVISION}")

file(GLOB sources CONFIGURE_DEPENDS wire/*.c wire/*.h)

add_executable(wire ${sources})
target_include_directories(wire PRIVATE ${CMAKE_CURRENT_BINARY_DIR} wire ${READLINE_INCLUDE_DIR})
target_compile_definitions(wire PRIVATE HAVE_CONFIG_H)
target_compile_options(wire PRIVATE -Wall -Wno-unknown-pragmas)
target_link_libraries(wire PRIVATE libwired ${READLINE_LIBRARY})
