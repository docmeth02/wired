file(GLOB sources CONFIGURE_DEPENDS *.m *.h)
file(GLOB images CONFIGURE_DEPENDS *.tiff *.icns Smileys/*)

add_executable(WiredClient MACOSX_BUNDLE ${sources})
set_target_properties(WiredClient PROPERTIES
	OUTPUT_NAME "Wired Client"
	MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/Info.plist
	BUILD_RPATH "@executable_path/../Frameworks")

wired_objc_target(WiredClient prefix.pch)
wired_add_localizations(WiredClient ${CMAKE_CURRENT_SOURCE_DIR})
wired_add_resources(WiredClient ${images})

# Link the frameworks only; libwired is part of WiredNetworking.
set(frameworks WiredFoundation WiredAppKit WiredNetworking)
target_include_directories(WiredClient PRIVATE $<TARGET_PROPERTY:libwired,INTERFACE_INCLUDE_DIRECTORIES>)
target_compile_definitions(WiredClient PRIVATE $<TARGET_PROPERTY:libwired,INTERFACE_COMPILE_DEFINITIONS>)
target_link_libraries(WiredClient PRIVATE
	${frameworks} "-framework Cocoa" "-framework Quartz" "-framework Security"
	"-framework UserNotifications" "-framework WebKit")

# Embed the frameworks and sign the finished bundle.
foreach(framework ${frameworks})
	list(APPEND embed_commands COMMAND ditto
		$<TARGET_BUNDLE_DIR:${framework}> $<TARGET_BUNDLE_CONTENT_DIR:WiredClient>/Frameworks/${framework}.framework)
endforeach()

add_custom_command(TARGET WiredClient POST_BUILD
	${embed_commands}
	COMMAND codesign --force --deep --sign ${WIRED_SIGN_IDENTITY} $<TARGET_BUNDLE_DIR:WiredClient>
	VERBATIM)
