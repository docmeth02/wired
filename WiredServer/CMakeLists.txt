# Runs off screen, with its own preferences, identifier and label, and only with a data folder given in
# WIRED_SERVER_ROOT; see Tests/offscreen.m.
option(WIRED_SERVER_TEST "Build Wired Classic Server.app for tests" OFF)

set(model WCAccounts WCCertificate WCConfig WCError WCInstaller WCLaunchAgent WCServer WCSettings WCTextFile)
list(TRANSFORM model APPEND .m)
# The rules for the rights of accounts are those of the server.
set(rules ${PROJECT_SOURCE_DIR}/wired/wired/rightrules.c)

if(WIRED_MAC)
	set(CMAKE_OSX_DEPLOYMENT_TARGET ${WIRED_SWIFT_DEPLOYMENT_TARGET})
endif()

add_library(WiredServerModel STATIC ${model} ${rules})
target_include_directories(WiredServerModel PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_include_directories(WiredServerModel PRIVATE ${PROJECT_SOURCE_DIR}/wired/wired)
target_compile_options(WiredServerModel PRIVATE -fno-objc-arc -Wall)
target_link_libraries(WiredServerModel PUBLIC WiredFoundation "-framework Security")

# Copies the server and its default files into a folder, where the model finds them.
function(wired_server_commands variable binaries resources)
	set(${variable}
		COMMAND ditto $<TARGET_FILE:wired> ${binaries}/wired
		COMMAND ditto ${PROJECT_SOURCE_DIR}/wired/run ${resources}/Defaults
		COMMAND ditto ${PROJECT_BINARY_DIR}/wired/etc/wired.conf ${resources}/Defaults/etc/wired.conf
		PARENT_SCOPE)
endfunction()

if(BUILD_TESTING)
	add_executable(wired-server-test Tests/main.m)
	set_target_properties(wired-server-test PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/test)
	target_compile_options(wired-server-test PRIVATE -fno-objc-arc -Wall)
	target_link_libraries(wired-server-test PRIVATE WiredServerModel)

	# The test finds the server and the default files next to itself, as in the bundle.
	add_dependencies(wired-server-test wired)
	set(test_folder $<TARGET_FILE_DIR:wired-server-test>)
	wired_server_commands(server_commands ${test_folder} ${test_folder})
	add_custom_command(TARGET wired-server-test POST_BUILD ${server_commands} VERBATIM)
	add_test(NAME wired-server COMMAND wired-server-test)
endif()

if(NOT WIRED_MAC)
	return()
endif()

if(WIRED_SERVER_TEST)
	set(bundle_name "Wired Classic Server Test")
	set(bundle_is_background_only true)
	set(bundle_identifier com.zanka.WiredServerTest)
else()
	set(bundle_name "Wired Classic Server")
	set(bundle_is_background_only false)
	set(bundle_identifier com.zanka.WiredServer)
endif()

file(GLOB headers CONFIGURE_DEPENDS *.h ${PROJECT_SOURCE_DIR}/WiredAdditions/WiredFoundation/*.h)
wired_swift_headers(headers_source ${headers} ${CMAKE_CURRENT_SOURCE_DIR}/module.modulemap
	${PROJECT_SOURCE_DIR}/WiredAdditions/module.modulemap)

set(catalogues ${CMAKE_CURRENT_SOURCE_DIR}/Localizable.xcstrings ${CMAKE_CURRENT_SOURCE_DIR}/InfoPlist.xcstrings)

# Everything but the entry point, so that the tests can use it. Accounts, settings, pictures of users and fields with
# their names look like those of Wired Classic, whose sources they share.
set(shared Files/ImageCoding.swift Link/BlockingWork.swift Model/AppLanguage.swift Model/ArrayByID.swift Model/Icon.swift Model/OtherCopies.swift
	Views/AccountParts.swift Views/AvatarView.swift Views/ImageWell.swift Views/LabeledField.swift Views/LanguageSection.swift Views/SettingsControls.swift)
list(TRANSFORM shared PREPEND ${PROJECT_SOURCE_DIR}/WiredMac/)
file(GLOB sources CONFIGURE_DEPENDS Model/*.swift Views/*.swift)
add_library(WiredServerKit STATIC ${sources} ${shared} ${headers_source})
target_link_libraries(WiredServerKit PUBLIC WiredServerModel)

set(texts ${CMAKE_CURRENT_BINARY_DIR}/texts)
wired_collect_texts(WiredServerKit ${texts})

add_executable(WiredServer MACOSX_BUNDLE App/WiredServerApp.swift)
set_target_properties(WiredServer PROPERTIES
	OUTPUT_NAME "Wired Classic Server"
	MACOSX_BUNDLE_BUNDLE_NAME ${bundle_name}
	MACOSX_BUNDLE_GUI_IDENTIFIER ${bundle_identifier}
	MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/Info.plist
	INSTALL_RPATH "@executable_path/../Frameworks"
	BUILD_WITH_INSTALL_RPATH TRUE)
target_compile_options(WiredServer PRIVATE $<$<COMPILE_LANGUAGE:Swift>:-parse-as-library>)
target_link_libraries(WiredServer PRIVATE WiredServerKit)
wired_add_resources(WiredServer WiredServer.icns)

if(WIRED_SERVER_TEST)
	target_sources(WiredServer PRIVATE Tests/offscreen.m)
	set_source_files_properties(Tests/offscreen.m PROPERTIES COMPILE_OPTIONS -fobjc-arc)
endif()

set(contents $<TARGET_BUNDLE_CONTENT_DIR:WiredServer>)
wired_server_commands(server_commands ${contents}/MacOS ${contents}/Resources)
wired_bundle_application(WiredServer FRAMEWORKS WiredFoundation CATALOGUES ${catalogues} COMMANDS
	${server_commands}
	COMMAND codesign --force --sign ${WIRED_SIGN_IDENTITY} --identifier com.zanka.WiredServer.wired ${contents}/MacOS/wired)
add_dependencies(WiredServerBundle wired)

if(BUILD_TESTING)
	file(GLOB tests CONFIGURE_DEPENDS Tests/*.swift)
	wired_swift_tests(wired-server-app-tests WiredServerAppTests SOURCES ${tests} CATALOGUES ${catalogues}
		LIBRARIES WiredServerKit)
	set_target_properties(wired-server-app-tests PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/app-test)

	add_dependencies(wired-server-app-tests wired)
	set(test_folder $<TARGET_FILE_DIR:wired-server-app-tests>)
	wired_server_commands(server_commands ${test_folder} ${test_folder})
	add_custom_command(TARGET wired-server-app-tests POST_BUILD ${server_commands} VERBATIM)

	find_package(Python3 REQUIRED COMPONENTS Interpreter)

	# TextTests looks for the texts of the shared sources too.
	string(REPLACE ";" ":" shared_sources "${shared}")
	wired_add_swift_tests(wired-server-app-tests wired-server-app SOURCES ${tests} ENVIRONMENT
		"WIRED_SERVER_SOURCES=${CMAKE_CURRENT_SOURCE_DIR}" "WIRED_SERVER_TEXTS=${texts}"
		"WIRED_SERVER_SHARED_SOURCES=${shared_sources}" "PYTHON=${Python3_EXECUTABLE}")
endif()
