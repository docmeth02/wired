find_package(LibXml2 REQUIRED)
find_package(SQLite3 REQUIRED)
find_package(ZLIB REQUIRED)
find_package(Iconv REQUIRED)
find_package(Curses REQUIRED)
find_package(Threads REQUIRED)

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
wired_check_symbols("stdio.h" vasprintf)
wired_check_symbols("stdlib.h" arc4random_buf qsort_r srandom)
wired_check_symbols("string.h" strcasestr strlcat strlcpy strsep)
wired_check_symbols("sys/statvfs.h" statvfs)
wired_check_symbols("time.h" timegm)
wired_check_symbols("unistd.h" getpagesize setproctitle)
unset(CMAKE_REQUIRED_LIBRARIES)

set(socket_headers "sys/types.h;sys/socket.h;netinet/in.h")
wired_check_member("struct sockaddr" sa_len "${socket_headers}")
wired_check_member("struct sockaddr_in" sin_len "${socket_headers}")
wired_check_member("struct sockaddr_in6" sin6_len "${socket_headers}")
wired_check_member("struct stat" st_birthtime "sys/types.h;sys/stat.h")

check_symbol_exists(optreset "unistd.h" HAVE_OPTRESET)
set(HAVE_DECL_OPTRESET 0)

if(HAVE_OPTRESET)
	set(HAVE_DECL_OPTRESET 1)
endif()

set(CMAKE_REQUIRED_DEFINITIONS -DSYSLOG_NAMES)
check_symbol_exists(facilitynames "stdlib.h;syslog.h" HAVE_SYSLOG_FACILITYNAMES)
unset(CMAKE_REQUIRED_DEFINITIONS)
list(APPEND config_names HAVE_SYSLOG_FACILITYNAMES)

wired_write_config(${CMAKE_CURRENT_BINARY_DIR}/config.h
	"HAVE_DECL_OPTRESET ${HAVE_DECL_OPTRESET}"
	"HAVE_INTMAX_T 1"
	"HAVE_PTRDIFF_T 1"
	"HAVE_NETINET_IP_H 1"
	"HAVE_LIBXML_PARSER_H 1"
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

add_library(libwired STATIC ${sources} ${headers})
set_target_properties(libwired PROPERTIES OUTPUT_NAME wired)

target_include_directories(libwired
	PUBLIC ${include_dir}
	PRIVATE ${CMAKE_CURRENT_BINARY_DIR} ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_definitions(libwired
	PUBLIC
		WI_CIPHERS WI_DIGESTS WI_ICONV WI_LIBXML2 WI_P7 WI_PLIST WI_PTHREADS
		WI_RSA WI_SQLITE3 WI_SSL WI_TERMCAP WI_ZLIB
		$<$<PLATFORM_ID:Darwin>:WI_CARBON>
		$<$<PLATFORM_ID:Darwin>:WI_CORESERVICES>
	PRIVATE HAVE_CONFIG_H)
target_compile_options(libwired PRIVATE -Wall -Wno-unknown-pragmas)
target_link_libraries(libwired PUBLIC
	OpenSSL::SSL OpenSSL::Crypto LibXml2::LibXml2 SQLite::SQLite3 ZLIB::ZLIB
	Iconv::Iconv ${CURSES_LIBRARIES} Threads::Threads
	$<$<PLATFORM_ID:Darwin>:-framework\ Carbon>
	$<$<PLATFORM_ID:Darwin>:-framework\ CoreServices>)

if(BUILD_TESTING)
	add_subdirectory(test)
endif()
