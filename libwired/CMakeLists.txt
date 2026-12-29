find_package(ZLIB REQUIRED)
find_package(Iconv REQUIRED)
find_package(Threads REQUIRED)

# A client on Windows doesn't need these.
if(NOT WIN32)
	find_package(LibXml2 REQUIRED)
	find_package(SQLite3 REQUIRED)
	find_package(Curses REQUIRED)
endif()

set(config_names)

wired_check_headers(
	CommonCrypto/CommonCryptor.h CommonCrypto/CommonDigest.h CoreServices/CoreServices.h Carbon/Carbon.h
	curses.h execinfo.h getopt.h ifaddrs.h inttypes.h mach-o/arch.h machine/param.h
	net/if_dl.h netinet/in_systm.h paths.h sys/attr.h sys/event.h sys/inotify.h sys/sockio.h
	sys/statfs.h sys/statvfs.h sys/sysctl.h sys/systeminfo.h term.h termcap.h termios.h)

set(CMAKE_REQUIRED_LIBRARIES Threads::Threads)

if(APPLE)
	list(APPEND CMAKE_REQUIRED_LIBRARIES "-framework CoreServices")
	wired_check_symbols("CoreServices/CoreServices.h" MDItemCreate)
	wired_check_symbols("mach-o/arch.h" NXGetLocalArchInfo)
endif()

wired_check_symbols("dirent.h" dirfd)
wired_check_symbols("execinfo.h" backtrace)
wired_check_symbols("ifaddrs.h" getifaddrs)
wired_check_symbols("pthread.h" pthread_attr_setschedpolicy)
wired_check_symbols("sched.h" sched_get_priority_max sched_get_priority_min)
wired_check_symbols("stdio.h" renameat2 vasprintf)
wired_check_symbols("stdlib.h" arc4random_buf srandom)
wired_check_symbols("string.h" strcasestr strlcat strlcpy strsep)
wired_check_symbols("sys/stat.h" statx)
wired_check_symbols("sys/statvfs.h" statvfs)
wired_check_symbols("time.h" timegm)
wired_check_symbols("unistd.h" getpagesize setproctitle)
unset(CMAKE_REQUIRED_LIBRARIES)

# The BSD version of qsort_r(3) has its arguments in another order than that of glibc.
check_c_source_compiles("
	#include <stdlib.h>
	void qsort_r(void *, size_t, size_t, void *, int (*)(void *, const void *, const void *));
	int main(void) { return 0; }" HAVE_BSD_QSORT_R)
list(APPEND config_names HAVE_BSD_QSORT_R)

set(socket_headers "sys/types.h;sys/socket.h;netinet/in.h")
wired_check_member("struct sockaddr_in" sin_len "${socket_headers}")
wired_check_member("struct sockaddr_in6" sin6_len "${socket_headers}")
wired_check_member("struct stat" st_birthtime "sys/types.h;sys/stat.h")

check_symbol_exists(optreset "unistd.h" HAVE_OPTRESET)
set(HAVE_DECL_OPTRESET 0)

if(HAVE_OPTRESET)
	set(HAVE_DECL_OPTRESET 1)
endif()

list(APPEND CMAKE_REQUIRED_DEFINITIONS -DSYSLOG_NAMES)
check_symbol_exists(facilitynames "stdlib.h;syslog.h" HAVE_SYSLOG_FACILITYNAMES)
list(REMOVE_ITEM CMAKE_REQUIRED_DEFINITIONS -DSYSLOG_NAMES)
list(APPEND config_names HAVE_SYSLOG_FACILITYNAMES)

if(WIN32)
	# from windows/wi-windows.c
	set(HAVE_ARC4RANDOM_BUF 1)
	set(HAVE_BSD_QSORT_R 1)
	set(HAVE_STATVFS 1)
	set(HAVE_STRUCT_STAT_ST_BIRTHTIME 1)
	set(HAVE_TIMEGM 1)
else()
	set(HAVE_LIBXML_PARSER_H 1)
	list(APPEND config_names HAVE_LIBXML_PARSER_H)
endif()

wired_write_config(${CMAKE_CURRENT_BINARY_DIR}/config.h
	"HAVE_DECL_OPTRESET ${HAVE_DECL_OPTRESET}"
	"HAVE_INTMAX_T 1"
	"HAVE_PTRDIFF_T 1"
	"HAVE_NETINET_IP_H 1"
	"HAVE_OPENSSL_SHA_H 1"
	"HAVE_OPENSSL_SSL_H 1"
	"HAVE_SQLITE3_EXTENDED_ERRCODE 1"
	"HAVE_SQLITE3_PREPARE_V2 1"
	"WI_VERSION \"1.0\"")

file(GLOB_RECURSE sources CONFIGURE_DEPENDS libwired/*.c)
file(GLOB_RECURSE headers CONFIGURE_DEPENDS libwired/*.h)

# The sources include their headers as <wired/...>, from one flat folder.
set(include_dir ${CMAKE_CURRENT_BINARY_DIR}/include)
file(REMOVE_RECURSE ${include_dir})
file(MAKE_DIRECTORY ${include_dir}/wired)

foreach(header ${headers})
	get_filename_component(name ${header} NAME)
	file(CREATE_LINK ${header} ${include_dir}/wired/${name} SYMBOLIC)
endforeach()

if(WIN32)
	# Clients get a library with everything in it, the server is linked with the objects themselves.
	add_library(libwired-objects OBJECT ${sources} ${headers} windows/wi-windows.c windows/wi-windows-files.c)
	add_library(libwired SHARED windows/wired-client.c)
	target_link_libraries(libwired PUBLIC libwired-objects)
	set(libwired_target libwired-objects)
	# Swift links to wired.lib
	set_target_properties(libwired PROPERTIES PREFIX "lib" IMPORT_PREFIX "" IMPORT_SUFFIX ".lib")
	target_include_directories(libwired-objects PUBLIC windows/include)
	# only what is in libwired itself, not OpenSSL and the others
	target_link_options(libwired PRIVATE LINKER:--exclude-libs,ALL)
	target_compile_options(libwired-objects PUBLIC -include wi-windows.h PRIVATE -Werror=implicit-function-declaration)

	# regular expressions, which the C library of Windows lacks
	find_library(SYSTRE_LIBRARY systre REQUIRED)
	find_library(TRE_LIBRARY tre REQUIRED)
	find_library(INTL_LIBRARY intl REQUIRED)
	target_link_libraries(libwired-objects PUBLIC ${SYSTRE_LIBRARY} ${TRE_LIBRARY} ${INTL_LIBRARY})
else()
	add_library(libwired STATIC ${sources} ${headers})
	set(libwired_target libwired)
endif()

set_target_properties(libwired PROPERTIES OUTPUT_NAME wired)

target_include_directories(${libwired_target}
	PUBLIC ${include_dir}
	PRIVATE ${CMAKE_CURRENT_BINARY_DIR} ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_definitions(${libwired_target}
	PUBLIC
		WI_CIPHERS WI_DIGESTS WI_ICONV WI_PTHREADS WI_RSA WI_SSL WI_ZLIB
		$<$<NOT:$<PLATFORM_ID:Windows>>:WI_LIBXML2>
		$<$<NOT:$<PLATFORM_ID:Windows>>:WI_P7>
		$<$<NOT:$<PLATFORM_ID:Windows>>:WI_PLIST>
		$<$<NOT:$<PLATFORM_ID:Windows>>:WI_SQLITE3>
		$<$<NOT:$<PLATFORM_ID:Windows>>:WI_TERMCAP>
		$<$<PLATFORM_ID:Darwin>:WI_CARBON>
		$<$<PLATFORM_ID:Darwin>:WI_CORESERVICES>
	PRIVATE HAVE_CONFIG_H)
target_compile_options(${libwired_target} PRIVATE -Wall -Wno-unknown-pragmas)
if(CMAKE_C_COMPILER_ID STREQUAL "GNU")
	# the path is only NULL if there is a descriptor
	set_source_files_properties(libwired/file/wi-fts.c PROPERTIES COMPILE_OPTIONS -Wno-nonnull)
endif()

target_link_libraries(${libwired_target} PUBLIC
	OpenSSL::SSL OpenSSL::Crypto ZLIB::ZLIB Iconv::Iconv Threads::Threads
	$<$<NOT:$<PLATFORM_ID:Windows>>:LibXml2::LibXml2>
	$<$<NOT:$<PLATFORM_ID:Windows>>:SQLite::SQLite3>
	${CURSES_LIBRARIES}
	$<$<NOT:$<PLATFORM_ID:Darwin>>:m>
	$<$<PLATFORM_ID:Darwin>:-framework\ Carbon>
	$<$<PLATFORM_ID:Darwin>:-framework\ CoreServices>)

if(WIN32)
	# after OpenSSL, which needs them as well
	target_link_libraries(${libwired_target} PUBLIC ws2_32 bcrypt advapi32)
endif()

if(BUILD_TESTING)
	add_subdirectory(test)
endif()
