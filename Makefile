.PHONY: test hooks privacy doctor version probes-check playtest-check

test: playtest-check
	python3 -I tests/privacy_check_test.py
	bash tests/board_test.sh
	bash tests/doctor_test.sh
	bash tests/release_test.sh

doctor:
	scripts/doctor

privacy:
	scripts/privacy-check tree HEAD

hooks:
	git config core.hooksPath .githooks

version: export RELEASE_VERSION := $(value V)
version: export RELEASE_FROM := $(value FROM)
version:
	./scripts/version.sh "$$RELEASE_VERSION"

probes-check:
	$$(command -v lua5.3 || command -v lua) probes/engine/tests/collect_test.lua
	luac=$$(command -v luac5.3 || command -v luac); for f in $$(find probes/engine/server -name '*.lua'); do "$$luac" -p "$$f" || exit 1; done
	for f in $$(find probes/engine/client-base probes/engine/client-game -name '*.lua'); do luajit -bl "$$f" >/dev/null || exit 1; done
	luajit probes/engine/tests/versions_test.lua
	bash -n probes/engine/install.sh
	bash probes/engine/tests/install_test.sh

playtest-check:
	bash probes/playtest/tests/provision_server_test.sh
	bash probes/playtest/tests/app_test.sh
	luajit probes/playtest/tests/runner_test.lua
	luajit probes/playtest/tests/extension_test.lua
	luajit probes/playtest/tests/joinkit_test.lua
	luajit probes/playtest/tests/mailbox_test.lua
	luajit probes/playtest/tests/multi_test.lua
	luajit probes/playtest/tests/kit_test.lua
	luajit probes/playtest/tests/pump_test.lua
	luajit probes/playtest/tests/conductor_base_test.lua
	luajit probes/playtest/tests/conductor_clients_test.lua
	luajit probes/playtest/tests/conductor_main_test.lua
	for f in $$(find probes/playtest -name '*.lua'); do luajit -bl "$$f" >/dev/null || exit 1; done
	bash -n probes/playtest/install.sh
	bash probes/playtest/tests/install_test.sh
	bash -n probes/playtest/clients
	bash -n probes/playtest/lib/clients-common.sh
	bash -n probes/playtest/lib/clients-ns.sh
	bash -n probes/playtest/lib/discovery.sh
	bash -n probes/playtest/lib/service-run
	bash -n probes/playtest/run
	bash -n probes/playtest/tests/fake-service-run
	bash probes/playtest/tests/clients_test.sh
	bash probes/playtest/tests/clients_ns_test.sh
	bash probes/playtest/tests/discovery_test.sh
	bash probes/playtest/tests/run_test.sh
