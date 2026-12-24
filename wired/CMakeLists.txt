set(config_names)
wired_check_headers(CoreServices/CoreServices.h dns_sd.h)

set(WD_USER "" CACHE STRING "User that wired switches to when started as root")
set(WD_GROUP "daemon" CACHE STRING "Group that wired switches to when started as root")

if(NOT WD_USER)
	set(WD_USER "$ENV{USER}")
endif()

wired_write_config(${CMAKE_CURRENT_BINARY_DIR}/config.h
	"WD_VERSION \"1.3.4\""
	"WD_PROTOCOL_VERSION \"1.1\""
	"WD_BUGREPORT \"axel@zankasoftware.com\""
	"WD_USER \"${WD_USER}\""
	"WD_GROUP \"${WD_GROUP}\""
	"WI_REVISION ${WIRED_REVISION}")

file(GLOB sources CONFIGURE_DEPENDS wired/*.c wired/*.h)

add_executable(wired ${sources})
target_include_directories(wired PRIVATE ${CMAKE_CURRENT_BINARY_DIR} wired)
target_compile_definitions(wired PRIVATE HAVE_CONFIG_H WD_ROOT="${WIRED_ROOT}")
target_compile_options(wired PRIVATE -Wall -Wno-unknown-pragmas)
target_link_libraries(wired PRIVATE libwired)

set(wireddir "${WIRED_ROOT}")
configure_file(wired/wiredctl.in wiredctl @ONLY FILE_PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)
configure_file(wired/wired.conf.in etc/wired.conf @ONLY)

add_executable(transfertest EXCLUDE_FROM_ALL test/transfertest/main.c)
target_link_libraries(transfertest PRIVATE libwired)
