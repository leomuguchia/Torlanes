.PHONY: help check lint test install uninstall

help:
	@echo "make check      lint + tests"
	@echo "make lint       bash -n and shellcheck (if installed)"
	@echo "make test       run tests/smoke.sh"
	@echo "sudo make install | uninstall"

check: lint test

lint:
	@for f in bin/torlanes lib/*.sh install.sh tests/smoke.sh; do bash -n $$f || exit 1; done
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x -S warning bin/torlanes lib/*.sh install.sh tests/smoke.sh && echo "shellcheck ok"; \
	else echo "shellcheck not installed, skipped"; fi

test:
	@bash tests/smoke.sh

install:
	@./install.sh install

uninstall:
	@./install.sh uninstall
