# Top-level makefile

.PHONY: all all-clean build build-clean update-files-json watch watch-files-json notes

TYPFILE = main.typ
BUILD_DIR = _build
DIRTY_SRCS = $(shell typst eval 'query(<meta:dirty-file>).map(it => it.value.file)' --in $(TYPFILE) | jq -r '.[]' | tr '\n' ' ' | sed 's/[[:space:]]*$$//')
TYPST_COMPILE = \
	typst compile $(TYPFILE) && \
	echo "" >> main.typ && \
	sleep 0.1 && \
	sed -i '$$d' main.typ

all: build 

refresh: build
	touch $(TYPFILE)

build: | $(BUILD_DIR)/Makefile
	@if [ -n "$(strip $(DIRTY_SRCS))" ]; then \
		$(MAKE) -C $(BUILD_DIR) DIRTY_SRCS='$(DIRTY_SRCS)'; \
	else \
		echo "No dirty files; skipping $(BUILD_DIR) sub-make."; \
	fi
	$(MAKE) update-files-json
	$(TYPST_COMPILE)

all-clean:
	# rm -f $(TYPFILE:.typ=.pdf)
	rm -rf $(BUILD_DIR)
	$(MAKE) update-files-json
	$(TYPST_COMPILE)

build-clean: | $(BUILD_DIR)/Makefile
	$(MAKE) -C $(BUILD_DIR) clean
	$(MAKE) update-files-json
	$(TYPST_COMPILE)

update-files-json:
	@set -e; \
	tmp=$$(mktemp files.json.XXXXXX); \
	trap 'rm -f -- "$$tmp"' EXIT; \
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

watch-files-json:
	@state=$$(stat -Lc '%d:%i:%s:%y:%z' -- "$(TYPFILE)") || exit 1; \
	$(MAKE) update-files-json || exit $$?; \
	while :; do \
		sleep 0.5; \
		new_state=$$(stat -Lc '%d:%i:%s:%y:%z' -- "$(TYPFILE)") || exit 1; \
		if [ "$$state" != "$$new_state" ]; then \
			state=$$new_state; \
			$(MAKE) update-files-json || exit $$?; \
		fi; \
	done

watch: SHELL := /bin/bash
watch: update-files-json
	+@typst watch "$(TYPFILE)" & \
	typst_pid=$$!; \
	$(MAKE) watch-files-json & \
	files_pid=$$!; \
	trap 'kill "$$typst_pid" "$$files_pid" 2>/dev/null; wait "$$typst_pid" "$$files_pid" 2>/dev/null' EXIT; \
	trap 'exit 130' INT; \
	trap 'exit 143' TERM; \
	wait -n "$$typst_pid" "$$files_pid"; \
	exit $$?

$(BUILD_DIR)/Makefile: $(TYPFILE)
	mkdir -p $(BUILD_DIR) && typst eval 'query(<meta:make-file>).map(it=>it.value.code)' --in $< | jq -r '.[]' > $@

notes: all
	cp main.pdf _notes.pdf


