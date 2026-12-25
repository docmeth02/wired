# Helpers for the Mac frameworks and applications.

find_program(IBTOOL ibtool REQUIRED)

# Adds the files as bundle resources.
function(wired_add_resources target)
	target_sources(${target} PRIVATE ${ARGN})
	set_source_files_properties(${ARGN} PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
endfunction()

# Adds every <Language>.lproj in the folder, compiling its xib files.
function(wired_add_localizations target folder)
	set(English en)
	set(French fr)
	set(German de)
	set(Italian it)
	set(Japanese ja)

	foreach(language English French German Italian Japanese)
		set(location Resources/${${language}}.lproj)
		file(GLOB files CONFIGURE_DEPENDS ${folder}/${language}.lproj/*)

		foreach(file ${files})
			get_filename_component(name ${file} NAME_WE)
			get_filename_component(extension ${file} EXT)

			if(extension STREQUAL ".xib")
				set(nib ${CMAKE_CURRENT_BINARY_DIR}/${target}-nibs/${language}.lproj/${name}.nib)
				add_custom_command(
					OUTPUT ${nib}
					COMMAND ${CMAKE_COMMAND} -E make_directory ${CMAKE_CURRENT_BINARY_DIR}/${target}-nibs/${language}.lproj
					COMMAND ${IBTOOL} --errors --output-format human-readable-text --minimum-deployment-target ${CMAKE_OSX_DEPLOYMENT_TARGET} --compile ${nib} ${file}
					DEPENDS ${file}
					COMMENT "Compiling ${language}.lproj/${name}.xib"
					VERBATIM)
				set(file ${nib})
			elseif(IS_DIRECTORY ${file})
				continue()
			endif()

			target_sources(${target} PRIVATE ${file})
			set_source_files_properties(${file} PROPERTIES MACOSX_PACKAGE_LOCATION ${location})
		endforeach()
	endforeach()
endfunction()

# Settings shared by all Objective-C targets. The code uses manual retain/release.
function(wired_objc_target target prefix_header)
	target_precompile_headers(${target} PRIVATE ${prefix_header})
	target_compile_options(${target} PRIVATE -fno-objc-arc -Wall -Wno-unknown-pragmas -Wno-deprecated-declarations)
endfunction()
