function(wired_add_framework name)
	file(GLOB sources CONFIGURE_DEPENDS ${name}/*.m)
	file(GLOB headers CONFIGURE_DEPENDS ${name}/*.h)

	add_library(${name} SHARED ${sources} ${headers})
	set_target_properties(${name} PROPERTIES
		FRAMEWORK TRUE
		FRAMEWORK_VERSION A
		MACOSX_FRAMEWORK_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/${name}/Info.plist
		INSTALL_NAME_DIR "@rpath"
		BUILD_WITH_INSTALL_NAME_DIR TRUE
		BUILD_WITH_INSTALL_RPATH TRUE)

	# Headers are included as <Framework/Header.h> straight from the source tree.
	target_include_directories(${name} PUBLIC ${CMAKE_CURRENT_SOURCE_DIR} PRIVATE ${name})
	wired_objc_target(${name} ${name}/prefix.pch)
	wired_add_localizations(${name} ${CMAKE_CURRENT_SOURCE_DIR}/${name})
endfunction()

wired_add_framework(WiredFoundation)
target_link_libraries(WiredFoundation PUBLIC "-framework Foundation" "-framework CoreServices" icucore)

wired_add_framework(WiredAppKit)
target_link_libraries(WiredAppKit PUBLIC WiredFoundation "-framework Cocoa" "-framework Carbon" "-framework Quartz" "-framework ExceptionHandling" PRIVATE "-framework WebKit")
file(GLOB images CONFIGURE_DEPENDS WiredAppKit/*.tiff WiredAppKit/*.icns WiredAppKit/*.html)
wired_add_resources(WiredAppKit ${images})

# WiredNetworking carries the only copy of libwired; the client uses it from there.
wired_add_framework(WiredNetworking)
target_link_libraries(WiredNetworking PUBLIC WiredFoundation PRIVATE "$<LINK_LIBRARY:WHOLE_ARCHIVE,libwired>")
target_include_directories(WiredNetworking INTERFACE $<TARGET_PROPERTY:libwired,INTERFACE_INCLUDE_DIRECTORIES>)
target_compile_definitions(WiredNetworking INTERFACE $<TARGET_PROPERTY:libwired,INTERFACE_COMPILE_DEFINITIONS>)
