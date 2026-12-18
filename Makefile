NVIM_BIN ?= nvim

.PHONY: test
test:
	$(NVIM_BIN) --clean --headless -l tests/run.lua $(FILTER)
