set(CMAKE_OSX_DEPLOYMENT_TARGET ${WIRED_SWIFT_DEPLOYMENT_TARGET})

file(GLOB_RECURSE headers CONFIGURE_DEPENDS
	${PROJECT_SOURCE_DIR}/libwired/libwired/*.h
	${PROJECT_SOURCE_DIR}/WiredAdditions/WiredFoundation/*.h
	${PROJECT_SOURCE_DIR}/WiredAdditions/WiredNetworking/*.h)
wired_swift_headers(headers_source ${headers} ${PROJECT_SOURCE_DIR}/WiredAdditions/module.modulemap)

# Reads the colors and fonts in the preferences of the original Wired Classic.
add_library(OldArchive STATIC Archive/OldArchive.m ${PROJECT_SOURCE_DIR}/WiredClient/NSUnarchiver-WCAdditions.m)
target_include_directories(OldArchive PUBLIC Archive PRIVATE ${PROJECT_SOURCE_DIR}/WiredClient)
target_compile_options(OldArchive PRIVATE "SHELL:-include Foundation/Foundation.h" -Wno-deprecated-declarations)
target_link_libraries(OldArchive PUBLIC "-framework Foundation")
# Otherwise the linker leaves out the category.
target_link_options(OldArchive INTERFACE LINKER:-ObjC)

set(catalogues ${CMAKE_CURRENT_SOURCE_DIR}/Localizable.xcstrings ${CMAKE_CURRENT_SOURCE_DIR}/InfoPlist.xcstrings)

# Everything but the entry point, so that the tests can use it.
file(GLOB sources CONFIGURE_DEPENDS Files/*.swift Link/*.swift Model/*.swift Protocol/*.swift Views/*.swift)
add_library(WiredMacKit STATIC ${sources} ${headers_source})
target_link_libraries(WiredMacKit PUBLIC WiredNetworking OldArchive)

# The tests compare the texts in the code, which the compiler collects, with the catalogue.
set(texts ${CMAKE_CURRENT_BINARY_DIR}/texts)
wired_collect_texts(WiredMacKit ${texts})

# The headers of libwired depend on these, and CMake defines them only for Swift code itself.
target_compile_options(WiredMacKit PUBLIC
	"$<LIST:TRANSFORM,$<TARGET_PROPERTY:libwired,INTERFACE_COMPILE_DEFINITIONS>,PREPEND,SHELL:-Xcc -D>")

add_executable(WiredMac MACOSX_BUNDLE App/WiredMacApp.swift)
set_target_properties(WiredMac PROPERTIES
	OUTPUT_NAME "Wired Classic"
	MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/Info.plist
	INSTALL_RPATH "@executable_path/../Frameworks"
	BUILD_WITH_INSTALL_RPATH TRUE)
target_compile_options(WiredMac PRIVATE -parse-as-library)
target_link_libraries(WiredMac PRIVATE WiredMacKit)
wired_add_resources(WiredMac ${PROJECT_SOURCE_DIR}/WiredClient/WiredClient.icns)

wired_bundle_application(WiredMac FRAMEWORKS WiredFoundation WiredNetworking CATALOGUES ${catalogues})

if(BUILD_TESTING)
	file(GLOB tests CONFIGURE_DEPENDS Tests/*.swift)
	wired_swift_tests(wired-mac-tests WiredMacTests SOURCES ${tests} CATALOGUES ${catalogues} LIBRARIES WiredMacKit)

	find_package(Python3 REQUIRED COMPONENTS Interpreter)
	wired_add_swift_tests(wired-mac-tests wired-mac SOURCES ${tests} ENVIRONMENT
		"WIRED_BIN=$<TARGET_FILE:wired>" "TRACKERD_BIN=$<TARGET_FILE:trackerd>" "WIRE_BIN=$<TARGET_FILE:wire>" "PYTHON=${Python3_EXECUTABLE}"
		"TEST_SERVER=${CMAKE_CURRENT_SOURCE_DIR}/Tests/server.py" "WIRED_MAC_SOURCES=${CMAKE_CURRENT_SOURCE_DIR}" "WIRED_MAC_TEXTS=${texts}")

	# These measure how long something takes.
	set_tests_properties(wired-mac-ViewTests wired-mac-BoardViewTests PROPERTIES RUN_SERIAL TRUE)
endif()
