.PHONY: app prepare test check install benchmark

app: prepare
	swift build -c release
	Tools/bundle.sh

prepare:
	Tools/prepare.sh

test: prepare
	Tools/test.sh

check: test app
	Tools/smoke.sh
	Tests/install-permissions.sh

install: app
	Tools/install.sh

benchmark: app
	Tools/smoke.sh --measure
