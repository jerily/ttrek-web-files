PREFIX ?= /usr/local
TCLSH ?= tclsh9.1
pkgdir = $(DESTDIR)$(PREFIX)/lib/ttrek-web-files0.3.0

.PHONY: install test
install:
	install -d "$(pkgdir)"
	install -m 644 app.json pkgIndex.tcl LICENSE README.md "$(pkgdir)"
	cp -R i18n library sql api templates assets "$(pkgdir)/"

test:
	TCLLIBPATH="$(CURDIR) $$TCLLIBPATH" $(TCLSH) tests/files.test
