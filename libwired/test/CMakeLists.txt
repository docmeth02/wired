# Each function declared with WI_TEST_EXPORT in tests/*.c is a test. The generated
# list lets run-tests take a test name as argument, and each test runs on its own in CTest.

file(GLOB sources CONFIGURE_DEPENDS tests/*.c)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${sources})

set(declarations "")
set(calls "")
set(names)

foreach(source ${sources})
	file(STRINGS ${source} lines REGEX "^WI_TEST_EXPORT")

	foreach(line ${lines})
		string(REGEX MATCH "(wi_[a-z0-9_]+)\\(void\\)" unused "${line}")
		set(name ${CMAKE_MATCH_1})
		string(APPEND declarations "WI_TEST_EXPORT void ${name}(void);\n")

		if(name MATCHES "initialize$")
			string(APPEND calls "wi_tests_run_test(\"${name}\", ${name});\n")
		else()
			string(APPEND calls "if(argc < 2 || strcmp(argv[1], \"${name}\") == 0) wi_tests_run_test(\"${name}\", ${name});\n")
			list(APPEND names ${name})
		endif()
	endforeach()
endforeach()

file(CONFIGURE OUTPUT test/testlist.h CONTENT "#include <string.h>\n\n${declarations}" @ONLY)
file(CONFIGURE OUTPUT test/testlist.inc CONTENT "${calls}" @ONLY)

add_executable(libwired-tests test.c ${sources})
target_include_directories(libwired-tests PRIVATE
	${CMAKE_CURRENT_BINARY_DIR} ${CMAKE_CURRENT_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/.. ${CMAKE_CURRENT_BINARY_DIR}/..)
target_compile_definitions(libwired-tests PRIVATE HAVE_CONFIG_H WI_TEST_ROOT="${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(libwired-tests PRIVATE libwired)

foreach(name ${names})
	add_test(NAME ${name} COMMAND libwired-tests ${name})
endforeach()

# only affect builds with WIRED_SANITIZE and WIRED_SANITIZE_THREAD
set_tests_properties(${names} PROPERTIES ENVIRONMENT
	"UBSAN_OPTIONS=halt_on_error=1;TSAN_OPTIONS=suppressions=${CMAKE_SOURCE_DIR}/tests/tsan.supp")
