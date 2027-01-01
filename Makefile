# Top-level makefile

.PHONY: all all-clean build build-clean update-files-json rebuild-and-update watch watch-files-json notes

TYPFILE = main.typ
BUILD_DIR = _build
# The dirty-file query runs exactly once per rebuild-and-update invocation
# (each typst query re-lays out the whole document, so repeated evaluation is
# expensive). The same eval also returns the generated _build/Makefile text
# (<meta:make-file>), so a clean build needs no second query to create it.
# The full result ({dirty: ..., make: ...}) is saved to a temporary file
# outside $(BUILD_DIR) so that files.json never lists it.
TYPST_COMPILE = \
	typst compile $(TYPFILE) && \
	echo "" >> main.typ && \
	sleep 0.1 && \
	sed -i '$$d' main.typ

all: build 

refresh: build
	touch $(TYPFILE)

# _build/Makefile is generated (once) inside rebuild-and-update when needed.
build:
	$(MAKE) rebuild-and-update
	$(TYPST_COMPILE)

# One typst eval returns the full <meta:dirty-file> data. From it we derive
# the dirty source names and pre-write $(BUILD_DIR)/srcs-data.json in exactly
# the format that the srcs-data.json rule of $(BUILD_DIR)/Makefile would
# produce for SRCS = the dirty sources (same compact JSON, same order, label
# "<meta:code-file>"). The pre-written file is newer than main.typ, so the
# sub-make finds srcs-data.json up to date and skips its own code-file query.
# The rule itself is unchanged, so a standalone 'make -C $(BUILD_DIR)' still
# runs its own query whenever srcs-data.json is missing or older than main.typ.
# The pre-written srcs-data.json only holds the dirty sources. A later
# standalone 'make -C $(BUILD_DIR)' for a different source set (for example
# all sources) must not reuse it, so after the sub-make its mtime is moved
# SRCS_DATA_STALE_AGE seconds into the past. It is then older than main.typ
# and gets regenerated. The next rebuild-and-update writes it again anyway.
# Limitation: this relies on main.typ not being back-dated by more than that.
SRCS_DATA_STALE_AGE = 3600
rebuild-and-update:
	@dirty_json=$$(mktemp); \
	trap 'rm -f -- "$$dirty_json"' EXIT; \
	typst eval --input query=true '(dirty: query(<meta:dirty-file>), make: query(<meta:make-file>).map(it => it.value.code))' --in $(TYPFILE) > "$$dirty_json" || exit $$?; \
	dirty_srcs=$$(jq -r '.dirty[].value.file' "$$dirty_json" | tr '\n' ' ' | sed 's/[[:space:]]*$$//'); \
	if [ -n "$$dirty_srcs" ]; then \
		regen=; \
		if [ ! -f $(BUILD_DIR)/Makefile ]; then \
			echo "$(BUILD_DIR)/Makefile missing; generating it"; \
			regen=1; \
		else \
			current_files=$$(jq -r '.[] | .file' files.json 2>/dev/null | tr '\n' ' '); \
			for src in $$dirty_srcs; do \
				if ! echo " $$current_files " | grep -q " $$src "; then \
					echo "File $$src not in files.json; regenerating $(BUILD_DIR)/Makefile"; \
					regen=1; \
					break; \
				fi; \
			done; \
		fi; \
		if [ -n "$$regen" ]; then \
			mkdir -p $(BUILD_DIR); \
			mk_tmp=$$(mktemp $(BUILD_DIR)/Makefile.XXXXXX) || exit $$?; \
			if jq -r '.make[]' "$$dirty_json" > "$$mk_tmp"; then \
				chmod "$$(printf '%03o' $$((0666 & ~0$$(umask))))" "$$mk_tmp"; \
				mv -f -- "$$mk_tmp" $(BUILD_DIR)/Makefile || exit $$?; \
			else \
				rm -f -- "$$mk_tmp"; exit 1; \
			fi; \
		fi; \
		mkdir -p $(BUILD_DIR); \
		jq -c '.dirty | map(.label = "<meta:code-file>")' "$$dirty_json" > $(BUILD_DIR)/srcs-data.json || exit $$?; \
		if [ ! $(BUILD_DIR)/srcs-data.json -nt $(TYPFILE) ]; then touch $(BUILD_DIR)/srcs-data.json; fi; \
		$(MAKE) -C $(BUILD_DIR) DIRTY_SRCS="$$dirty_srcs" || exit $$?; \
	else \
		echo "No dirty files; skipping $(BUILD_DIR) sub-make."; \
	fi
	@if [ -f $(BUILD_DIR)/srcs-data.json ]; then touch -d '-$(SRCS_DATA_STALE_AGE) seconds' $(BUILD_DIR)/srcs-data.json; fi
ifeq ($(SKIP_UPDATE_FILES_JSON),1)
	@echo "Skipping update-files-json (files.json is maintained by files-json.py --watch)."
else
	$(MAKE) update-files-json
endif

all-clean:
	# rm -f $(TYPFILE:.typ=.pdf)
	rm -rf $(BUILD_DIR)
	$(MAKE) update-files-json
	$(TYPST_COMPILE)

build-clean: | $(BUILD_DIR)/Makefile
	$(MAKE) -C $(BUILD_DIR) clean
	$(MAKE) update-files-json
	$(TYPST_COMPILE)

# Implementation of files.json generation: 'shell' (default; find/stat/sha256sum/jq)
# or 'python' (files-json.py, standard library only). Both write identical files.
FILES_JSON_IMPL ?= shell

update-files-json:
ifeq ($(FILES_JSON_IMPL),python)
	@python3 files-json.py --build-dir $(BUILD_DIR) --output files.json
else
	@set -e; \
	tmp=$$(mktemp files.json.XXXXXX); \
	trap 'rm -f -- "$$tmp"' EXIT; \
	if [ -e files.json ]; then \
		chmod --reference=files.json "$$tmp"; \
	else \
		chmod "$$(printf '%03o' $$((0666 & ~0$$(umask))))" "$$tmp"; \
	fi; \
	if [ -d "$(BUILD_DIR)" ] && [ -n "$$(find $(BUILD_DIR) -maxdepth 1 -type f ! -name 'files.json' -print -quit)" ]; then \
		find $(BUILD_DIR) -maxdepth 1 -type f ! -name 'files.json' | sort | while IFS= read -r file; do \
			rel=$$(basename "$$file"); \
			size=$$(stat -c '%s' "$$file"); \
			mtime=$$(stat -c '%y' "$$file"); \
			sha256=$$(tr -d '\r' < "$$file" | sha256sum | cut -d' ' -f1); \
			jq -n --arg file "$$rel" --arg modified_at "$$mtime" --arg sha256 "$$sha256" --argjson size "$$size" --rawfile content "$$file" '{file: $$file, size: $$size, modified_at: $$modified_at, content: ($$content | gsub("\r\n"; "\n")), sha256: $$sha256}'; \
		done | jq -s . > "$$tmp"; \
	else \
		echo '[]' > "$$tmp"; \
	fi; \
	mv -f -- "$$tmp" files.json
endif

watch-files-json:
	@state=$$(stat -Lc '%d:%i:%s:%y:%z' -- "$(TYPFILE)") || exit 1; \
	$(MAKE) rebuild-and-update SKIP_UPDATE_FILES_JSON=1 || exit $$?; \
	while :; do \
		sleep 0.5; \
		new_state=$$(stat -Lc '%d:%i:%s:%y:%z' -- "$(TYPFILE)") || exit 1; \
		if [ "$$state" != "$$new_state" ]; then \
			state=$$new_state; \
			$(MAKE) rebuild-and-update SKIP_UPDATE_FILES_JSON=1 || exit $$?; \
		fi; \
	done

# Watch mode: 'files-json.py --watch' (a child process) maintains files.json
# from inotify events on _build/, replacing the update-files-json calls that
# rebuild-and-update would otherwise run (skipped via SKIP_UPDATE_FILES_JSON=1).
# The watcher writes files.json once at startup, which replaces the former
# 'update-files-json' prerequisite. The whole recipe is one shell so that the
# traps can kill and wait for every child on exit, Ctrl-C (INT), TERM and HUP.
watch: SHELL := /bin/bash
watch:
	+@files_before=$$(stat -c '%i:%y' files.json 2>/dev/null || echo none); \
	python3 files-json.py --watch --build-dir "$(BUILD_DIR)" --output files.json & \
	watcher_pid=$$!; \
	typst_pid=; files_pid=; \
	cleanup() { \
		trap - EXIT; \
		for pid in "$$typst_pid" "$$files_pid" "$$watcher_pid"; do \
			[ -n "$$pid" ] && kill "$$pid" 2>/dev/null; \
		done; \
		for pid in "$$typst_pid" "$$files_pid" "$$watcher_pid"; do \
			[ -n "$$pid" ] && wait "$$pid" 2>/dev/null; \
		done; \
		return 0; \
	}; \
	trap cleanup EXIT; \
	trap 'exit 130' INT; \
	trap 'exit 143' TERM; \
	trap 'exit 129' HUP; \
	for _ in $$(seq 1 600); do \
		files_now=$$(stat -c '%i:%y' files.json 2>/dev/null || echo none); \
		if [ "$$files_now" != none ] && [ "$$files_now" != "$$files_before" ]; then break; fi; \
		if ! kill -0 "$$watcher_pid" 2>/dev/null; then echo "files-json.py --watch exited during startup" >&2; exit 1; fi; \
		sleep 0.05; \
	done; \
	typst watch "$(TYPFILE)" & \
	typst_pid=$$!; \
	$(MAKE) watch-files-json & \
	files_pid=$$!; \
	wait -n "$$typst_pid" "$$files_pid" "$$watcher_pid"; \
	exit $$?

# No prerequisites: rebuild-and-update writes it from the make-file data of
# its single eval exactly once when it is missing or a dirty source file is
# not yet listed in files.json. This rule is kept for standalone use
# ('make $(BUILD_DIR)/Makefile'); build-clean still creates it via its
# order-only prerequisite if missing.
$(BUILD_DIR)/Makefile:
	mkdir -p $(BUILD_DIR) && typst eval --input query=true 'query(<meta:make-file>).map(it=>it.value.code)' --in $(TYPFILE) | jq -r '.[]' > $@
