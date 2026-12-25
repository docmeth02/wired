# Installs the programs, manual pages and samples, and services for systemd.

configure_file(wired-setup.in wired-setup @ONLY FILE_PERMISSIONS
	OWNER_READ OWNER_WRITE OWNER_EXECUTE GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)
configure_file(wired.service.in wired.service @ONLY)
configure_file(trackerd.service.in trackerd.service @ONLY)
configure_file(sysusers.conf.in sysusers.conf @ONLY)
configure_file(tmpfiles.conf.in tmpfiles.conf @ONLY)

set(sample_dir ${CMAKE_INSTALL_DATADIR}/wired)

install(TARGETS wired trackerd DESTINATION ${CMAKE_INSTALL_SBINDIR})
install(TARGETS wire DESTINATION ${CMAKE_INSTALL_BINDIR})
install(PROGRAMS
	${CMAKE_BINARY_DIR}/wired/wiredctl ${CMAKE_BINARY_DIR}/trackerd/trackerdctl ${CMAKE_CURRENT_BINARY_DIR}/wired-setup
	DESTINATION ${CMAKE_INSTALL_SBINDIR})

install(FILES ../wired/man/wiredctl.1 ../trackerd/man/trackerdctl.1 ../wire/man/wire.1 DESTINATION ${CMAKE_INSTALL_MANDIR}/man1)
install(FILES ../wired/man/wired.conf.5 ../trackerd/man/trackerd.conf.5 DESTINATION ${CMAKE_INSTALL_MANDIR}/man5)
install(FILES ../wired/man/wired.8 ../trackerd/man/trackerd.8 DESTINATION ${CMAKE_INSTALL_MANDIR}/man8)

install(DIRECTORY ../wired/run/ DESTINATION ${sample_dir}/server PATTERN .DS_Store EXCLUDE)
install(FILES ${CMAKE_BINARY_DIR}/wired/etc/wired.conf DESTINATION ${sample_dir}/server/etc)
install(DIRECTORY ../trackerd/run/ DESTINATION ${sample_dir}/tracker PATTERN .DS_Store EXCLUDE)
install(FILES ${CMAKE_BINARY_DIR}/trackerd/etc/trackerd.conf DESTINATION ${sample_dir}/tracker/etc)

# systemd also looks into these folders below /usr/local.
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/wired.service ${CMAKE_CURRENT_BINARY_DIR}/trackerd.service
	DESTINATION lib/systemd/system)
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/sysusers.conf DESTINATION lib/sysusers.d RENAME wired.conf)
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/tmpfiles.conf DESTINATION lib/tmpfiles.d RENAME wired.conf)

foreach(program libwired wired trackerd wire)
	install(FILES ../${program}/LICENSE DESTINATION ${CMAKE_INSTALL_DOCDIR} RENAME ${program}-LICENSE.txt)
endforeach()
