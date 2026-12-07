major := 4

.PHONY: all
all:

.PHONY: release
release:
	@.github/release.sh $(major)
