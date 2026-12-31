cmake_minimum_required(VERSION 3.28)

set(CMAKE_OSX_DEPLOYMENT_TARGET 12.0 CACHE STRING "Minimum macOS version")

# The version of all programs.
project(Wired VERSION 2.1 LANGUAGES C)

if(APPLE)
	enable_language(OBJC)
endif()

option(WIRED_SANITIZE "Build with AddressSanitizer and UndefinedBehaviorSanitizer" OFF)
option(WIRED_SANITIZE_THREAD "Build with ThreadSanitizer, which can't be combined with the others" OFF)
option(WIRED_MAC "Build Wired Classic and Wired Classic Server.app, which are written in Swift" ON)

# Without optimization, the server is many times slower.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
	if(WIRED_SANITIZE OR WIRED_SANITIZE_THREAD)
		set(type Debug)
	else()
		set(type RelWithDebInfo)
	endif()

	set(CMAKE_BUILD_TYPE ${type} CACHE STRING "Build type" FORCE)
endif()

# Defaults of Linux; those that follow are for macOS.
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
	include(GNUInstallDirs)

	set(WIRED_ROOT "/var/lib/wired" CACHE STRING "Default server root compiled into wired and wiredctl")
	set(TRACKERD_ROOT "/var/lib/trackerd" CACHE STRING "Default tracker root compiled into trackerd and trackerdctl")
	set(WD_USER "wired" CACHE STRING "User that wired runs as")
	set(WD_GROUP "wired" CACHE STRING "Group that wired runs as")
	set(WT_USER "trackerd" CACHE STRING "User that trackerd runs as")
	set(WT_GROUP "trackerd" CACHE STRING "Group that trackerd runs as")
	set(wiredbin "${CMAKE_INSTALL_FULL_SBINDIR}/wired")
	set(trackerdbin "${CMAKE_INSTALL_FULL_SBINDIR}/trackerd")
endif()

set(WIRED_ROOT "/usr/local/wired" CACHE STRING "Default server root compiled into wired and wiredctl")
set(TRACKERD_ROOT "/usr/local/wired" CACHE STRING "Default tracker root compiled into trackerd and trackerdctl")

if(NOT wiredbin)
	set(wiredbin "${WIRED_ROOT}/wired")
	set(trackerdbin "${TRACKERD_ROOT}/trackerd")
endif()

set(WIRED_SIGN_IDENTITY "-" CACHE STRING "Code signing identity; \"-\" signs ad hoc")

set(CMAKE_C_STANDARD 17)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
	add_compile_definitions(_GNU_SOURCE)
	list(APPEND CMAKE_REQUIRED_DEFINITIONS -D_GNU_SOURCE)
	if(CMAKE_C_COMPILER_ID STREQUAL "GNU")
		add_compile_options(-Wno-maybe-uninitialized -Wno-unused-result)
	endif()

	add_compile_options("$<$<CONFIG:Release,RelWithDebInfo>:-U_FORTIFY_SOURCE;-D_FORTIFY_SOURCE=3;-fstack-protector-strong;-fstack-clash-protection>")
	add_link_options($<$<CONFIG:Release,RelWithDebInfo>:LINKER:-z,relro,-z,now>)
endif()

if(WIRED_SANITIZE AND WIRED_SANITIZE_THREAD)
	message(FATAL_ERROR "WIRED_SANITIZE and WIRED_SANITIZE_THREAD can't be combined")
elseif(WIRED_SANITIZE)
	set(sanitizers address,undefined)
elseif(WIRED_SANITIZE_THREAD)
	set(sanitizers thread)
endif()

if(sanitizers)
	add_compile_options(
		"$<$<COMPILE_LANGUAGE:C,OBJC>:-fsanitize=${sanitizers};-fno-omit-frame-pointer>"
		"$<$<COMPILE_LANGUAGE:Swift>:-sanitize=${sanitizers}>")
	add_link_options(
		"$<$<LINK_LANGUAGE:C,OBJC>:-fsanitize=${sanitizers}>"
		"$<$<LINK_LANGUAGE:Swift>:-sanitize=${sanitizers}>")
endif()

# Keep local paths out of releases: those of sources in assertions, those of object files in the symbol table.
add_compile_options(
	"$<$<AND:$<CONFIG:Release>,$<COMPILE_LANGUAGE:C,OBJC>>:-ffile-prefix-map=${CMAKE_SOURCE_DIR}/=>"
	"$<$<AND:$<CONFIG:Release>,$<COMPILE_LANGUAGE:Swift>>:SHELL:-file-prefix-map ${CMAKE_SOURCE_DIR}/=>")
add_link_options($<$<CONFIG:Release>:LINKER:-S>)

if(APPLE)
	# What a newer macOS has added needs a check, or the program would crash where it is missing.
	add_compile_options($<$<COMPILE_LANGUAGE:C,OBJC>:-Werror=unguarded-availability>)
endif()

# Homebrew's OpenSSL is keg-only. Another one can be given in CMAKE_PREFIX_PATH.
if(APPLE)
	find_program(BREW brew)

	if(BREW)
		execute_process(COMMAND ${BREW} --prefix OUTPUT_VARIABLE brew_prefix OUTPUT_STRIP_TRAILING_WHITESPACE)
		list(APPEND CMAKE_PREFIX_PATH "${brew_prefix}/opt/openssl@3")
	endif()

	# Link statically so that the products run without Homebrew. Elsewhere, the system updates the library.
	set(OPENSSL_USE_STATIC_LIBS ON)
endif()

# MinGW builds a single DLL that brings everything along.
if(WIN32)
	set(OPENSSL_USE_STATIC_LIBS ON)
	set(ZLIB_USE_STATIC_LIBS ON)
	set(CMAKE_FIND_LIBRARY_SUFFIXES .a)
	add_link_options(-static)
endif()

find_package(OpenSSL 3 REQUIRED)

include(CTest)
include(cmake/WiredConfig.cmake)

add_subdirectory(libwired)
add_subdirectory(wired)

if(NOT WIN32)
	add_subdirectory(trackerd)
	add_subdirectory(wire)
endif()

if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
	add_subdirectory(linux)
endif()

if(APPLE)
	include(cmake/WiredBundle.cmake)

	if(WIRED_MAC)
		include(cmake/WiredSwift.cmake NO_POLICY_SCOPE)
	endif()

	add_subdirectory(WiredAdditions)
	add_subdirectory(WiredClient)
	add_subdirectory(WiredServer)

	if(WIRED_MAC)
		add_subdirectory(WiredMac)
	endif()
endif()

if(BUILD_TESTING AND EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/run.py)
	find_package(Python3 REQUIRED COMPONENTS Interpreter)

	if(TARGET trackerd)
		set(trackerd_variable ";TRACKERD_BIN=$<TARGET_FILE:trackerd>")
	endif()

	add_test(NAME integration COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/run.py)
	add_test(NAME integration-tagged COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/run.py --tagged)
	set_tests_properties(integration integration-tagged PROPERTIES
		ENVIRONMENT "WIRED_BIN=$<TARGET_FILE:wired>${trackerd_variable}")

	if(APPLE)
		add_library(testclock SHARED tests/integration/clock.c)
		set_property(TEST integration integration-tagged APPEND PROPERTY
			ENVIRONMENT "CLOCK_LIBRARY=$<TARGET_FILE:testclock>")
	endif()
endif()

if(BUILD_TESTING AND TARGET WiredClient)
	add_library(uidriver SHARED tests/client/uidriver.m)
	target_compile_options(uidriver PRIVATE -fobjc-arc)
	target_link_libraries(uidriver PRIVATE "-framework Cocoa" "-framework UserNotifications")

	find_package(Python3 REQUIRED COMPONENTS Interpreter)
	add_test(NAME client COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/client/run.py)
	set_tests_properties(client PROPERTIES
		ENVIRONMENT "CLIENT_APP=$<TARGET_BUNDLE_DIR:WiredClient>;CLIENT_CONSOLE=$<CONFIG:Debug>;UIDRIVER_LIBRARY=$<TARGET_FILE:uidriver>;WIRED_BIN=$<TARGET_FILE:wired>")
endif()

if(BUILD_TESTING AND TARGET wire AND EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/tests/wire/run.py)
	find_package(Python3 REQUIRED COMPONENTS Interpreter)
	add_test(NAME wire COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/wire/run.py)
	set_tests_properties(wire PROPERTIES
		ENVIRONMENT "WIRED_BIN=$<TARGET_FILE:wired>;WIRE_BIN=$<TARGET_FILE:wire>")

	if(TARGET testclock)
		set_property(TEST wire APPEND PROPERTY
			ENVIRONMENT "CLOCK_LIBRARY=$<TARGET_FILE:testclock>")
	endif()
endif()
