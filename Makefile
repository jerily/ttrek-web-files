PREFIX ?= /usr/local
TCLSH ?= tclsh9.1
pkgdir = $(DESTDIR)$(PREFIX)/lib/ttrek-web-files0.1.2

.PHONY: install test
install:
	install -d "$(pkgdir)"
	install -m 644 app.json pkgIndex.tcl README.md "$(pkgdir)"
	cp -R library sql schemas templates assets "$(pkgdir)/"

test:
	TCLLIBPATH="$(CURDIR) $$TCLLIBPATH" $(TCLSH) tests/files.test
