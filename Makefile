.PHONY: test lint format

test:
	tests/run.sh

lint:
	stylua --check .
	selene lua plugin

format:
	stylua .
