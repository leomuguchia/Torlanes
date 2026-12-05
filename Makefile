.PHONY: help check lint test install uninstall

help:
	@echo "make check      lint + tests"
	@echo "make lint       bash -n and shellcheck (if installed)"
	@echo "make test       run tests/smoke.sh and tests/test_gateway.py"
	@echo "sudo make install | uninstall"

check: lint test

lint:
	@for f in bin/torlanes lib/*.sh install.sh tests/smoke.sh; do bash -n $$f || exit 1; done
	@python3 -m py_compile lib/gateway.py tests/test_gateway.py && echo "python ok"
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x -S warning bin/torlanes lib/*.sh install.sh tests/smoke.sh && echo "shellcheck ok"; \
	else echo "shellcheck not installed, skipped"; fi

test:
	@bash tests/smoke.sh
	@python3 tests/test_gateway.py

install:
	@./install.sh install

uninstall:
	@./install.sh uninstall
