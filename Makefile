PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin

SCRIPT := circau.sh
BIN := circau
INSTALL ?= install

.PHONY: help check install uninstall

help:
	@echo "Targets:"
	@echo "  make check              Run shell syntax checks"
	@echo "  make install            Install $(BIN) to $(DESTDIR)$(BINDIR)"
	@echo "  make uninstall          Remove $(BIN) from $(DESTDIR)$(BINDIR)"
	@echo ""
	@echo "Variables:"
	@echo "  PREFIX=/usr/local       Install prefix"
	@echo "  BINDIR=\$$(PREFIX)/bin   Install directory"
	@echo "  DESTDIR=                Optional staging root"

check:
	bash -n $(SCRIPT)

install: check
	$(INSTALL) -d "$(DESTDIR)$(BINDIR)"
	$(INSTALL) -m 0755 $(SCRIPT) "$(DESTDIR)$(BINDIR)/$(BIN)"

uninstall:
	rm -f "$(DESTDIR)$(BINDIR)/$(BIN)"
