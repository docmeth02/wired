set(CMAKE_Swift_COMPILER_TARGET arm64-apple-macosx${CMAKE_OSX_DEPLOYMENT_TARGET})
set(CMAKE_Swift_LANGUAGE_VERSION 6)
enable_language(Swift)

# CMake doesn't know which C headers Swift code reads. This source is new whenever one of them has changed, so that
# the compiler runs, which then finds out what is out of date.
file(GLOB_RECURSE headers CONFIGURE_DEPENDS
	${PROJECT_SOURCE_DIR}/libwired/libwired/*.h
	${PROJECT_SOURCE_DIR}/WiredAdditions/WiredFoundation/*.h
	${PROJECT_SOURCE_DIR}/WiredAdditions/WiredNetworking/*.h)
add_custom_command(OUTPUT Headers.swift
	COMMAND ${CMAKE_COMMAND} -E touch Headers.swift
	DEPENDS ${headers} ${PROJECT_SOURCE_DIR}/WiredAdditions/module.modulemap
	VERBATIM)

# Reads the colors and fonts in the preferences of Wired Client.
add_library(OldArchive STATIC Archive/OldArchive.m ${PROJECT_SOURCE_DIR}/WiredClient/NSUnarchiver-WCAdditions.m)
target_include_directories(OldArchive PUBLIC Archive PRIVATE ${PROJECT_SOURCE_DIR}/WiredClient)
target_compile_options(OldArchive PRIVATE "SHELL:-include Foundation/Foundation.h" -Wno-deprecated-declarations)
target_link_libraries(OldArchive PUBLIC "-framework Foundation")
# Otherwise the linker leaves out the category.
target_link_options(OldArchive INTERFACE LINKER:-ObjC)

# Everything but the entry point, so that the tests can use it.
file(GLOB sources CONFIGURE_DEPENDS Files/*.swift Link/*.swift Model/*.swift Protocol/*.swift Views/*.swift)
add_library(WiredMacKit STATIC ${sources} ${CMAKE_CURRENT_BINARY_DIR}/Headers.swift)
target_link_libraries(WiredMacKit PUBLIC WiredNetworking OldArchive)

target_compile_options(WiredMacKit PRIVATE $<$<BOOL:${BUILD_TESTING}>:-enable-testing>)

# The headers of libwired depend on these, and CMake defines them only for Swift code itself.
target_compile_options(WiredMacKit PUBLIC
	"$<LIST:TRANSFORM,$<TARGET_PROPERTY:libwired,INTERFACE_COMPILE_DEFINITIONS>,PREPEND,SHELL:-Xcc -D>")

add_executable(WiredMac MACOSX_BUNDLE App/WiredMacApp.swift)
set_target_properties(WiredMac PROPERTIES
	OUTPUT_NAME "Wired Mac"
	MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/Info.plist
	INSTALL_RPATH "@executable_path/../Frameworks"
	BUILD_WITH_INSTALL_RPATH TRUE)
target_compile_options(WiredMac PRIVATE -parse-as-library)
target_link_libraries(WiredMac PRIVATE WiredMacKit)
wired_add_resources(WiredMac ${PROJECT_SOURCE_DIR}/WiredClient/WiredClient.icns)

# Embed the frameworks and sign from the inside out. This always runs, because a
# changed framework resource does not relink the application.
foreach(framework WiredFoundation WiredNetworking)
	set(embedded $<TARGET_BUNDLE_CONTENT_DIR:WiredMac>/Frameworks/${framework}.framework)
	list(APPEND embed_commands
		COMMAND ditto $<TARGET_BUNDLE_DIR:${framework}> ${embedded}
		COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} ${embedded})
endforeach()

add_custom_target(WiredMacBundle ALL
	${embed_commands}
	COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} $<TARGET_BUNDLE_DIR:WiredMac>
	COMMENT "Embedding frameworks and signing Wired Mac.app"
	VERBATIM)
add_dependencies(WiredMacBundle WiredMac)

if(BUILD_TESTING)
	execute_process(COMMAND xcrun --sdk macosx --show-sdk-platform-path
		OUTPUT_VARIABLE platform OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)

	file(GLOB tests CONFIGURE_DEPENDS Tests/*.swift)
	add_executable(wired-mac-tests ${tests})
	target_compile_options(wired-mac-tests PRIVATE -F ${platform}/Developer/Library/Frameworks -I ${platform}/Developer/usr/lib)
	target_link_options(wired-mac-tests PRIVATE -F ${platform}/Developer/Library/Frameworks -L ${platform}/Developer/usr/lib)
	target_link_libraries(wired-mac-tests PRIVATE WiredMacKit "-framework XCTest" XCTestSwiftSupport)
	set_target_properties(wired-mac-tests PROPERTIES
		Swift_MODULE_NAME WiredMacTests
		BUILD_RPATH "${platform}/Developer/Library/Frameworks;${platform}/Developer/usr/lib")

	find_package(Python3 REQUIRED COMPONENTS Interpreter)
	add_test(NAME wired-mac COMMAND wired-mac-tests)
	set_tests_properties(wired-mac PROPERTIES TIMEOUT 300 ENVIRONMENT
		"WIRED_BIN=$<TARGET_FILE:wired>;TRACKERD_BIN=$<TARGET_FILE:trackerd>;PYTHON=${Python3_EXECUTABLE};TEST_SERVER=${CMAKE_CURRENT_SOURCE_DIR}/Tests/server.py")
endif()
