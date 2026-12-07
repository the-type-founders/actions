major := 4

.PHONY: all
all:

# Tags origin/main with the next v4.N.0, which never moves, and moves v4 to
# it. Repositories that pin these actions by SHA get Dependabot updates from
# the v4.N.0 tags; those that use @v4 keep following the latest release.
.PHONY: release
release:
	git fetch --tags --force origin main
	@last=$$(git tag --list 'v$(major).*.*' | sed 's/^v$(major)\.//; s/\..*//' | sort -n | tail -1); \
	version=v$(major).$$(( $${last:-0} + 1 )).0; \
	echo "Releasing $${version}"; \
	git tag --sign --message "Release $${version}" "$${version}" origin/main && \
	git tag --force v$(major) origin/main && \
	git push origin "$${version}" && \
	git push --force origin v$(major)
