# What the Mac applications in Swift have in common. SwiftUI needs a newer macOS than the other programs, so each of
# their folders sets this minimum version before its targets.

set(WIRED_SWIFT_DEPLOYMENT_TARGET 14.0)

# The compiler builds each module as a whole, which needs CMake 3.29.
cmake_minimum_required(VERSION 3.29)
cmake_policy(SET CMP0157 NEW)

if(CMAKE_OSX_ARCHITECTURES)
	set(architecture ${CMAKE_OSX_ARCHITECTURES})	# CMake allows only one with Swift
else()
	set(architecture ${CMAKE_HOST_SYSTEM_PROCESSOR})
endif()

set(CMAKE_Swift_COMPILER_TARGET ${architecture}-apple-macosx${WIRED_SWIFT_DEPLOYMENT_TARGET})
set(CMAKE_Swift_LANGUAGE_VERSION 6)
enable_language(Swift)

# CMake doesn't know which C headers Swift code reads. This source is new whenever one of them has changed, so that
# the compiler runs, which then finds out what is out of date.
function(wired_swift_headers variable)
	add_custom_command(OUTPUT Headers.swift
		COMMAND ${CMAKE_COMMAND} -E touch Headers.swift
		DEPENDS ${ARGN}
		VERBATIM)
	set(${variable} ${CMAKE_CURRENT_BINARY_DIR}/Headers.swift PARENT_SCOPE)
endfunction()

# The commands that compile the texts of the catalogues in all languages into a folder, where Foundation finds them.
function(wired_compile_texts variable folder)
	foreach(catalogue ${ARGN})
		list(APPEND commands COMMAND xcrun xcstringstool compile ${catalogue} --output-directory ${folder})
	endforeach()

	set(${variable} ${commands} PARENT_SCOPE)
endfunction()

# Collects the texts in the code of the target into the folder, so that tests can compare them with the catalogue.
function(wired_collect_texts target folder)
	file(MAKE_DIRECTORY ${folder})

	if(BUILD_TESTING)
		target_compile_options(${target} PRIVATE -enable-testing -emit-localized-strings "SHELL:-emit-localized-strings-path ${folder}")
	endif()
endfunction()

# Embeds the frameworks and texts into the application, and signs from the inside out. This always runs, because a
# changed resource does not relink the application. Arguments: FRAMEWORKS, CATALOGUES and further COMMANDs.
function(wired_bundle_application target)
	cmake_parse_arguments(PARSE_ARGV 1 bundle "" "" "FRAMEWORKS;CATALOGUES;COMMANDS")

	foreach(framework ${bundle_FRAMEWORKS})
		set(embedded $<TARGET_BUNDLE_CONTENT_DIR:${target}>/Frameworks/${framework}.framework)
		list(APPEND embed_commands
			COMMAND ditto $<TARGET_BUNDLE_DIR:${framework}> ${embedded}
			COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} ${embedded})
	endforeach()

	wired_compile_texts(text_commands $<TARGET_BUNDLE_CONTENT_DIR:${target}>/Resources ${bundle_CATALOGUES})

	add_custom_target(${target}Bundle ALL
		${embed_commands}
		${bundle_COMMANDS}
		${text_commands}
		COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} $<TARGET_BUNDLE_DIR:${target}>
		COMMENT "Embedding what ${target} needs and signing it"
		VERBATIM)
	add_dependencies(${target}Bundle ${target} ${bundle_FRAMEWORKS})
endfunction()

# A test program with XCTest, the helpers shared by the applications in tests/swift, and the texts beside it.
function(wired_swift_tests target module)
	cmake_parse_arguments(PARSE_ARGV 2 tests "" "" "SOURCES;CATALOGUES;LIBRARIES")

	execute_process(COMMAND xcrun --sdk macosx --show-sdk-platform-path
		OUTPUT_VARIABLE platform OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)

	file(GLOB shared CONFIGURE_DEPENDS ${PROJECT_SOURCE_DIR}/tests/swift/*.swift)
	add_executable(${target} ${tests_SOURCES} ${shared})
	target_compile_options(${target} PRIVATE -F ${platform}/Developer/Library/Frameworks -I ${platform}/Developer/usr/lib)
	target_link_options(${target} PRIVATE -F ${platform}/Developer/Library/Frameworks -L ${platform}/Developer/usr/lib)
	target_link_libraries(${target} PRIVATE ${tests_LIBRARIES} "-framework XCTest" XCTestSwiftSupport)
	set_target_properties(${target} PROPERTIES
		Swift_MODULE_NAME ${module}
		BUILD_RPATH "${platform}/Developer/Library/Frameworks;${platform}/Developer/usr/lib"
		LINK_DEPENDS "${tests_CATALOGUES}")
	wired_compile_texts(text_commands $<TARGET_FILE_DIR:${target}> ${tests_CATALOGUES})
	add_custom_command(TARGET ${target} POST_BUILD ${text_commands} VERBATIM)
endfunction()

# One test for each class in the sources, named <prefix>-<class>, and one for each other language in which the
# ImageTests are drawn. ENVIRONMENT holds further variables.
function(wired_add_swift_tests target prefix)
	cmake_parse_arguments(PARSE_ARGV 2 tests "" "" "SOURCES;ENVIRONMENT")

	set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${tests_SOURCES})

	macro(add name class language)
		add_test(NAME ${name} COMMAND ${target} -AppleLanguages "(${language})" -AppleLocale ${language} ${class})
		set_tests_properties(${name} PROPERTIES TIMEOUT 300 ENVIRONMENT "${tests_ENVIRONMENT};WIRED_TEST_LANGUAGE=${language}")

		# An old Mac needs several minutes to draw all views and read their texts.
		if("${class}" STREQUAL "ImageTests")
			set_tests_properties(${name} PROPERTIES TIMEOUT 1200)
		endif()
	endmacro()

	foreach(file ${tests_SOURCES})
		file(STRINGS ${file} lines REGEX "^(final )?class [A-Za-z]+Tests:")

		foreach(line ${lines})
			string(REGEX REPLACE ".*class ([A-Za-z]+):.*" "\\1" class ${line})
			add(${prefix}-${class} ${class} en)
		endforeach()
	endforeach()

	foreach(language de fr it ja)
		add(${prefix}-ImageTests-${language} ImageTests ${language})
	endforeach()
endfunction()
