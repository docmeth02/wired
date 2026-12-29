set(config_names)
wired_check_headers(CoreServices/CoreServices.h)
wired_check_symbols("dns_sd.h" DNSServiceRegister)

# Compares names in Unicode where CoreFoundation doesn't.
if(NOT HAVE_CORESERVICES_CORESERVICES_H)
	find_library(UNISTRING_LIBRARY unistring REQUIRED)
endif()

if(WIN32)
	set(WIRED_LIBRARY libwired-objects)
else()
	set(WIRED_LIBRARY libwired)
endif()

find_package(SQLite3 REQUIRED)

set(WD_USER "" CACHE STRING "User that wired switches to when started as root")
set(WD_GROUP "daemon" CACHE STRING "Group that wired switches to when started as root")

if(NOT WD_USER)
	set(WD_USER "$ENV{USER}")
endif()

wired_write_config(${CMAKE_CURRENT_BINARY_DIR}/config.h
	"WD_VERSION \"${PROJECT_VERSION}\""
	"WD_FULL_VERSION \"${WIRED_FULL_VERSION}\""
	"WD_PROTOCOL_VERSION \"1.1\""
	"WD_BUGREPORT \"axel@zankasoftware.com\""
	"WD_USER \"${WD_USER}\""
	"WD_GROUP \"${WD_GROUP}\"")

file(GLOB sources CONFIGURE_DEPENDS wired/*.c wired/*.h)

add_executable(wired ${sources})
target_include_directories(wired PRIVATE ${CMAKE_CURRENT_BINARY_DIR} wired)
target_compile_definitions(wired PRIVATE HAVE_CONFIG_H WD_ROOT="${WIRED_ROOT}")
target_compile_options(wired PRIVATE -Wall -Wno-unknown-pragmas)

if(WIN32)
	# Its header otherwise expects a DLL.
	target_compile_definitions(wired PRIVATE IN_LIBUNISTRING)
endif()

target_link_libraries(wired PRIVATE ${WIRED_LIBRARY} SQLite::SQLite3 ${UNISTRING_LIBRARY})

if(WIN32)
	# announces the server in the network
	target_link_libraries(wired PRIVATE dnsapi)

	enable_language(RC)
	target_sources(wired PRIVATE windows/wired.rc)
	set_source_files_properties(windows/wired.rc PROPERTIES OBJECT_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/windows/wired.manifest)
endif()

if(BUILD_TESTING)
	add_executable(wired-tests test/test.c wired/connections.c wired/emojis.c wired/identities.c wired/logins.c wired/passwords.c wired/protocol.c wired/ratelimits.c wired/rightrules.c wired/rights.c
		wired/storage.c wired/store-sqlite.c wired/store-sqlite-boards.c wired/store-sqlite-files.c wired/store-sqlite-reactions.c
		wired/store-sqlite-profiles.c wired/store-sqlite-newfiles.c wired/store-sqlite-applications.c wired/store-sqlite-pictures.c
		wired/store-sqlite-bans.c
		wired/store-sqlite-events.c
		wired/style.c wired/text.c)
	target_include_directories(wired-tests PRIVATE ${CMAKE_CURRENT_BINARY_DIR} wired)
	target_compile_definitions(wired-tests PRIVATE HAVE_CONFIG_H)
	if(WIN32)
		# the tests have a flock() of their own
		target_compile_definitions(wired-tests PRIVATE wi_windows_flock=wd_test_flock)
	endif()
	target_compile_options(wired-tests PRIVATE -Wall -Wno-unknown-pragmas)
	target_link_libraries(wired-tests PRIVATE ${WIRED_LIBRARY} SQLite::SQLite3)
	add_test(NAME wired-parts COMMAND wired-tests ${PROJECT_SOURCE_DIR}/tests/fixtures/styles.json)

	add_executable(wired-picture-tests test/pictureheaders.c wired/pictureheaders.c)
	target_include_directories(wired-picture-tests PRIVATE ${CMAKE_CURRENT_BINARY_DIR} wired)
	target_compile_options(wired-picture-tests PRIVATE -Wall -Wno-unknown-pragmas)
	add_test(NAME wired-pictures COMMAND wired-picture-tests ${PROJECT_SOURCE_DIR}/tests/fixtures/pictures 500000)
endif()

set(wireddir "${WIRED_ROOT}")

if(HAVE_DNSSERVICEREGISTER OR WIN32)
	set(zeroconf "yes")
else()
	set(zeroconf "no")
endif()

configure_file(wired/wiredctl.in wiredctl @ONLY FILE_PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)
configure_file(wired/wired.conf.in etc/wired.conf @ONLY NEWLINE_STYLE UNIX)

