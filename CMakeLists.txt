cmake_minimum_required(VERSION 3.29)

set(CMAKE_OSX_DEPLOYMENT_TARGET 14.0 CACHE STRING "Minimum macOS version")

project(Wired LANGUAGES C OBJC)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
	set(CMAKE_BUILD_TYPE Debug CACHE STRING "Build type" FORCE)
endif()

option(WIRED_SANITIZE "Build with AddressSanitizer and UndefinedBehaviorSanitizer" OFF)
option(WIRED_MAC "Build Wired Mac, the new client in Swift" ON)
set(WIRED_ROOT "/usr/local/wired" CACHE STRING "Default server root compiled into wired and wiredctl")
set(TRACKERD_ROOT "/usr/local/wired" CACHE STRING "Default tracker root compiled into trackerd and trackerdctl")

set(WIRED_SIGN_IDENTITY "-" CACHE STRING "Code signing identity; \"-\" signs ad hoc")

set(CMAKE_C_STANDARD 17)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

if(WIRED_SANITIZE)
	set(sanitizers address,undefined)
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

# Homebrew's OpenSSL is keg-only. Another one can be given in CMAKE_PREFIX_PATH.
if(APPLE)
	find_program(BREW brew)

	if(BREW)
		execute_process(COMMAND ${BREW} --prefix OUTPUT_VARIABLE brew_prefix OUTPUT_STRIP_TRAILING_WHITESPACE)
		list(APPEND CMAKE_PREFIX_PATH "${brew_prefix}/opt/openssl@3")
	endif()
endif()

# Link statically so that the products run without Homebrew.
set(OPENSSL_USE_STATIC_LIBS ON)
find_package(OpenSSL 3 REQUIRED)

include(CTest)
include(cmake/WiredConfig.cmake)

add_subdirectory(libwired)
add_subdirectory(wired)
add_subdirectory(trackerd)
add_subdirectory(wire)

if(APPLE)
	include(cmake/WiredBundle.cmake)

	add_subdirectory(WiredAdditions)
	add_subdirectory(WiredClient)
	add_subdirectory(WiredServer)

	if(WIRED_MAC)
		add_subdirectory(WiredMac)
	endif()
endif()

if(BUILD_TESTING AND EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/run.py)
	find_package(Python3 REQUIRED COMPONENTS Interpreter)
	add_test(NAME integration COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/integration/run.py)
	set_tests_properties(integration PROPERTIES
		ENVIRONMENT "WIRED_BIN=$<TARGET_FILE:wired>;TRACKERD_BIN=$<TARGET_FILE:trackerd>")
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

if(BUILD_TESTING AND EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/tests/wire/run.py)
	find_package(Python3 REQUIRED COMPONENTS Interpreter)
	add_test(NAME wire COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/wire/run.py)
	set_tests_properties(wire PROPERTIES
		ENVIRONMENT "WIRED_BIN=$<TARGET_FILE:wired>;WIRE_BIN=$<TARGET_FILE:wire>")
endif()
