cmake_minimum_required(VERSION 3.29)

# SwiftUI needs a newer macOS than the other programs.
set(CMAKE_OSX_DEPLOYMENT_TARGET 14.0)
if(CMAKE_OSX_ARCHITECTURES)
	set(architecture ${CMAKE_OSX_ARCHITECTURES})	# CMake allows only one with Swift
else()
	set(architecture ${CMAKE_HOST_SYSTEM_PROCESSOR})
endif()

set(CMAKE_Swift_COMPILER_TARGET ${architecture}-apple-macosx${CMAKE_OSX_DEPLOYMENT_TARGET})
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

# Reads the colors and fonts in the preferences of Wired Classic.
add_library(OldArchive STATIC Archive/OldArchive.m ${PROJECT_SOURCE_DIR}/WiredClient/NSUnarchiver-WCAdditions.m)
target_include_directories(OldArchive PUBLIC Archive PRIVATE ${PROJECT_SOURCE_DIR}/WiredClient)
target_compile_options(OldArchive PRIVATE "SHELL:-include Foundation/Foundation.h" -Wno-deprecated-declarations)
target_link_libraries(OldArchive PUBLIC "-framework Foundation")
# Otherwise the linker leaves out the category.
target_link_options(OldArchive INTERFACE LINKER:-ObjC)

set(catalogues ${CMAKE_CURRENT_SOURCE_DIR}/Localizable.xcstrings ${CMAKE_CURRENT_SOURCE_DIR}/InfoPlist.xcstrings)

# Compiles the texts in all languages into a folder, where Foundation finds them.
function(compile_texts variable folder)
	foreach(catalogue ${catalogues})
		list(APPEND commands COMMAND xcrun xcstringstool compile ${catalogue} --output-directory ${folder})
	endforeach()

	set(${variable} ${commands} PARENT_SCOPE)
endfunction()

# Everything but the entry point, so that the tests can use it.
file(GLOB sources CONFIGURE_DEPENDS Files/*.swift Link/*.swift Model/*.swift Protocol/*.swift Views/*.swift)
add_library(WiredMacKit STATIC ${sources} ${CMAKE_CURRENT_BINARY_DIR}/Headers.swift)
target_link_libraries(WiredMacKit PUBLIC WiredNetworking OldArchive)

# The tests compare the texts in the code, which the compiler collects, with the catalogue.
set(texts ${CMAKE_CURRENT_BINARY_DIR}/texts)
file(MAKE_DIRECTORY ${texts})

if(BUILD_TESTING)
	target_compile_options(WiredMacKit PRIVATE -enable-testing -emit-localized-strings "SHELL:-emit-localized-strings-path ${texts}")
endif()

# The headers of libwired depend on these, and CMake defines them only for Swift code itself.
target_compile_options(WiredMacKit PUBLIC
	"$<LIST:TRANSFORM,$<TARGET_PROPERTY:libwired,INTERFACE_COMPILE_DEFINITIONS>,PREPEND,SHELL:-Xcc -D>")

add_executable(WiredMac MACOSX_BUNDLE App/WiredMacApp.swift)
set_target_properties(WiredMac PROPERTIES
	OUTPUT_NAME "Wired Client"
	MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/Info.plist
	INSTALL_RPATH "@executable_path/../Frameworks"
	BUILD_WITH_INSTALL_RPATH TRUE)
target_compile_options(WiredMac PRIVATE -parse-as-library)
target_link_libraries(WiredMac PRIVATE WiredMacKit)
wired_add_resources(WiredMac ${PROJECT_SOURCE_DIR}/WiredClient/WiredClient.icns)

# Embed the frameworks and texts, and sign from the inside out. This always runs, because a
# changed framework resource does not relink the application.
foreach(framework WiredFoundation WiredNetworking)
	set(embedded $<TARGET_BUNDLE_CONTENT_DIR:WiredMac>/Frameworks/${framework}.framework)
	list(APPEND embed_commands
		COMMAND ditto $<TARGET_BUNDLE_DIR:${framework}> ${embedded}
		COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} ${embedded})
endforeach()

compile_texts(text_commands $<TARGET_BUNDLE_CONTENT_DIR:WiredMac>/Resources)

add_custom_target(WiredMacBundle ALL
	${embed_commands}
	${text_commands}
	COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} $<TARGET_BUNDLE_DIR:WiredMac>
	COMMENT "Embedding frameworks and texts, and signing Wired Client.app"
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
		BUILD_RPATH "${platform}/Developer/Library/Frameworks;${platform}/Developer/usr/lib"
		LINK_DEPENDS "${catalogues}")
	compile_texts(text_commands $<TARGET_FILE_DIR:wired-mac-tests>)
	add_custom_command(TARGET wired-mac-tests POST_BUILD ${text_commands} VERBATIM)

	find_package(Python3 REQUIRED COMPONENTS Interpreter)

	function(add_wired_mac_test name class language)
		add_test(NAME ${name} COMMAND wired-mac-tests -AppleLanguages "(${language})" -AppleLocale ${language} ${class})
		set_tests_properties(${name} PROPERTIES TIMEOUT 300 ENVIRONMENT
			"WIRED_BIN=$<TARGET_FILE:wired>;TRACKERD_BIN=$<TARGET_FILE:trackerd>;PYTHON=${Python3_EXECUTABLE};TEST_SERVER=${CMAKE_CURRENT_SOURCE_DIR}/Tests/server.py;WIRED_MAC_SOURCES=${CMAKE_CURRENT_SOURCE_DIR};WIRED_MAC_TEXTS=${texts};WIRED_MAC_LANGUAGE=${language}")
	endfunction()

	# One test for each class, and one for each other language in which the views are drawn.
	set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${tests})

	foreach(file ${tests})
		file(STRINGS ${file} lines REGEX "^(final )?class [A-Za-z]+Tests:")

		foreach(line ${lines})
			string(REGEX REPLACE ".*class ([A-Za-z]+):.*" "\\1" class ${line})
			add_wired_mac_test(wired-mac-${class} ${class} en)
		endforeach()
	endforeach()

	foreach(language de fr it ja)
		add_wired_mac_test(wired-mac-ImageTests-${language} ImageTests ${language})
	endforeach()

	# These measure how long something takes.
	set_tests_properties(wired-mac-ViewTests PROPERTIES RUN_SERIAL TRUE)
endif()
