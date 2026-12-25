file(GLOB sources CONFIGURE_DEPENDS *.m *.h)
file(GLOB images CONFIGURE_DEPENDS *.tiff *.icns Smileys/*)

add_executable(WiredClient MACOSX_BUNDLE ${sources})
set_target_properties(WiredClient PROPERTIES
	OUTPUT_NAME "Wired Classic"
	MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/Info.plist
	INSTALL_RPATH "@executable_path/../Frameworks"
	BUILD_WITH_INSTALL_RPATH TRUE)

wired_objc_target(WiredClient prefix.pch)
wired_add_localizations(WiredClient ${CMAKE_CURRENT_SOURCE_DIR})
wired_add_resources(WiredClient ${images})

# DEBUG adds the console window, RELEASE hides the debug menu.
target_compile_definitions(WiredClient PRIVATE $<IF:$<CONFIG:Debug>,DEBUG,RELEASE>)

set(frameworks WiredFoundation WiredAppKit WiredNetworking)
target_link_libraries(WiredClient PRIVATE
	${frameworks} "-framework Cocoa" "-framework Quartz" "-framework Security"
	"-framework UniformTypeIdentifiers" "-framework UserNotifications")

# Embed the frameworks and sign the finished bundle. This always runs, because a
# changed framework resource does not relink the application.
foreach(framework ${frameworks})
	list(APPEND embed_commands COMMAND ditto
		$<TARGET_BUNDLE_DIR:${framework}> $<TARGET_BUNDLE_CONTENT_DIR:WiredClient>/Frameworks/${framework}.framework)
endforeach()

add_custom_target(WiredClientBundle ALL
	${embed_commands}
	COMMAND codesign --force --deep --sign ${WIRED_SIGN_IDENTITY} $<TARGET_BUNDLE_DIR:WiredClient>
	COMMENT "Embedding frameworks and signing Wired Classic.app"
	VERBATIM)
add_dependencies(WiredClientBundle WiredClient ${frameworks})
