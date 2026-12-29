set(config_names)


set(WT_USER "" CACHE STRING "User that trackerd switches to when started as root")
set(WT_GROUP "daemon" CACHE STRING "Group that trackerd switches to when started as root")

if(NOT WT_USER)
	set(WT_USER "$ENV{USER}")
endif()

wired_write_config(${CMAKE_CURRENT_BINARY_DIR}/config.h
	"WT_VERSION \"${PROJECT_VERSION}\""
	"WT_FULL_VERSION \"${WIRED_FULL_VERSION}\""
	"WT_PROTOCOL_VERSION \"1.0\""
	"WT_BUGREPORT \"axel@zankasoftware.com\""
	"WT_USER \"${WT_USER}\""
	"WT_GROUP \"${WT_GROUP}\"")

file(GLOB sources CONFIGURE_DEPENDS trackerd/*.c trackerd/*.h)

# modules shared with wired
list(APPEND sources ../wired/wired/certificate.c ../wired/wired/connections.c ../wired/wired/storage.c)

add_executable(trackerd ${sources})
target_include_directories(trackerd PRIVATE ${CMAKE_CURRENT_BINARY_DIR} trackerd ../wired/wired)
target_compile_definitions(trackerd PRIVATE HAVE_CONFIG_H WT_ROOT="${TRACKERD_ROOT}")
target_compile_options(trackerd PRIVATE -Wall -Wno-unknown-pragmas)
target_link_libraries(trackerd PRIVATE libwired)

set(trackerddir "${TRACKERD_ROOT}")
configure_file(trackerd/trackerdctl.in trackerdctl @ONLY FILE_PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)
configure_file(trackerd/trackerd.conf.in etc/trackerd.conf @ONLY NEWLINE_STYLE UNIX)
