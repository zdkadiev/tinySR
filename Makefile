.PHONY: app prepare test check install benchmark preview

app: prepare
	swift build -c release
	Tools/bundle.sh

prepare:
	Tools/prepare.sh

test: prepare
	Tools/test.sh

check: test app
	Tools/smoke.sh

install: app
	Tools/install.sh

benchmark: app
	Tools/smoke.sh --measure

preview: .build/KeyMicPreview
	$< $(PREVIEW_ARGS)

.build/KeyMicPreview: Sources/KeyMic/Indicator.swift $(wildcard Sources/KeyMic/Indicator/*.swift) Tools/SimulatedSpeech.swift Tools/Preview.swift
	mkdir -p .build
	MACOSX_DEPLOYMENT_TARGET=14.0 swiftc -parse-as-library -O -swift-version 6 $^ -o $@
