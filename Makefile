.PHONY: app prepare test check install benchmark preview benchmark-indicator stress-indicator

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

benchmark-indicator:
	Tools/benchmark-indicator.sh

stress-indicator: prepare
	Tools/benchmark-indicator.sh --stress $(STRESS_ARGS)

preview: .build/TinySRPreview
	$< $(PREVIEW_ARGS)

.build/TinySRPreview: Sources/TinySR/Indicator.swift $(wildcard Sources/TinySR/Indicator/*.swift) Tools/SimulatedSpeech.swift Tools/Preview.swift
	mkdir -p .build
	MACOSX_DEPLOYMENT_TARGET=14.0 swiftc -parse-as-library -O -swift-version 6 $^ -o $@

.PHONY: gpu benchmark-gpu
gpu: prepare
	Tools/CoreML/build.sh

benchmark-gpu: gpu
	Tools/CoreML/swift.sh measure
	.build/encoder/venv/bin/python Tools/CoreML/benchmark.py
