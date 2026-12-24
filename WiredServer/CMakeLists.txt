file(GLOB sources CONFIGURE_DEPENDS *.m *.h)
file(GLOB images CONFIGURE_DEPENDS *.tiff)

# Drives itself through the interface, with its own preferences and data folder; see Tests/uidriver.m.
option(WIRED_SERVER_TEST "Build Wired Server.app for tests" OFF)

if(WIRED_SERVER_TEST)
	set(bundle_name "Wired Server Test")
	set(bundle_is_background_only true)
	set(bundle_identifier com.zanka.WiredServerTest)
	list(APPEND sources Tests/uidriver.m)
else()
	set(bundle_name "Wired Server")
	set(bundle_is_background_only false)
	set(bundle_identifier com.zanka.WiredServer)
endif()

add_executable(WiredServer MACOSX_BUNDLE ${sources})

set_target_properties(WiredServer PROPERTIES
	OUTPUT_NAME "Wired Server"
	MACOSX_BUNDLE_BUNDLE_NAME ${bundle_name}
	MACOSX_BUNDLE_GUI_IDENTIFIER ${bundle_identifier}
	MACOSX_BUNDLE_BUNDLE_VERSION "1.4.${WIRED_REVISION}"
	MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/Info.plist
	BUILD_RPATH "@executable_path/../Frameworks")

wired_objc_target(WiredServer prefix.pch)
target_include_directories(WiredServer PRIVATE .)
wired_add_localizations(WiredServer ${CMAKE_CURRENT_SOURCE_DIR})
wired_add_resources(WiredServer ${images} ${PROJECT_SOURCE_DIR}/WiredClient/WiredClient.icns)

set(frameworks WiredFoundation WiredAppKit)
target_link_libraries(WiredServer PRIVATE
	${frameworks} "-framework Cocoa" "-framework Security"
	"-framework UniformTypeIdentifiers")

# Embed the server with its default files and the frameworks, and sign from
# the inside out. This always runs, because a changed resource does not relink the application.
set(contents $<TARGET_BUNDLE_CONTENT_DIR:WiredServer>)

foreach(framework ${frameworks})
	list(APPEND embed_commands
		COMMAND ditto $<TARGET_BUNDLE_DIR:${framework}> ${contents}/Frameworks/${framework}.framework
		COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} ${contents}/Frameworks/${framework}.framework)
endforeach()

list(APPEND embed_commands
	COMMAND ditto $<TARGET_FILE:wired> ${contents}/MacOS/wired
	COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} --identifier com.zanka.WiredServer.wired ${contents}/MacOS/wired)

add_custom_target(WiredServerBundle ALL
	COMMAND ditto ${PROJECT_SOURCE_DIR}/wired/run ${contents}/Resources/Defaults
	COMMAND ditto ${PROJECT_BINARY_DIR}/wired/etc/wired.conf ${contents}/Resources/Defaults/etc/wired.conf
	${embed_commands}
	COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} $<TARGET_BUNDLE_DIR:WiredServer>
	COMMENT "Embedding the server and signing Wired Server.app"
	VERBATIM)
add_dependencies(WiredServerBundle WiredServer wired ${frameworks})

if(BUILD_TESTING)
	set(model WCAccounts WCCertificate WCConfig WCError WCInstaller WCLaunchAgent WCServer WCSettings WCTextFile)
	list(TRANSFORM model APPEND .m)

	add_executable(wired-server-test Tests/main.m ${model})
	set_target_properties(wired-server-test PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/test)
	target_include_directories(wired-server-test PRIVATE .)
	target_compile_options(wired-server-test PRIVATE -fno-objc-arc -Wall)
	target_link_libraries(wired-server-test PRIVATE WiredFoundation "-framework Security")

	# The test finds the server and the default files next to itself, as in the bundle.
	add_dependencies(wired-server-test wired)
	set(test_folder $<TARGET_FILE_DIR:wired-server-test>)
	add_custom_command(TARGET wired-server-test POST_BUILD
		COMMAND ditto $<TARGET_FILE:wired> ${test_folder}/wired
		COMMAND ditto ${PROJECT_SOURCE_DIR}/wired/run ${test_folder}/Defaults
		COMMAND ditto ${PROJECT_BINARY_DIR}/wired/etc/wired.conf ${test_folder}/Defaults/etc/wired.conf
		VERBATIM)
	add_test(NAME wired-server COMMAND wired-server-test)
endif()
