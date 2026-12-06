.PHONY: test build app run install release setup-cert clean

test:
	swift test

build:
	swift build

setup-cert:
	./scripts/setup-cert.sh

app:
	./scripts/build-app.sh release

run: app
	pkill -x TrackballScroll 2>/dev/null || true
	open build/TrackballScroll.app

install: app
	pkill -x TrackballScroll 2>/dev/null || true
	rm -rf /Applications/TrackballScroll.app
	cp -R build/TrackballScroll.app /Applications/TrackballScroll.app
	open /Applications/TrackballScroll.app

release: app
	./scripts/package-release.sh "$${APP_VERSION:-1.0.0}"

clean:
	rm -rf .build build
