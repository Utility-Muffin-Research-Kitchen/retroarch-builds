SHELL := /bin/bash

BUILD ?= build
PACKAGE_NAME := RetroArch.pak
PACKAGE_ROOT := $(BUILD)/package
PACKAGE_DIR := $(PACKAGE_ROOT)/$(PACKAGE_NAME)
PYTHON ?= python3
MLP1_SHADER_TOOL := scripts/mlp1_shader_bundle.py
MLP1_SHADER_OUTPUT ?= output/mlp1/shaders
MLP1_ASSET_TOOL := scripts/mlp1_asset_bundle.py
MLP1_ASSET_OUTPUT ?= output/mlp1/assets
WORKSPACE_ROOT ?= $(abspath ..)
JAWAKA_SDCARD_ROOT ?= $(WORKSPACE_ROOT)/Jawaka/mock-sdcard
SDCARD_PATH ?= $(JAWAKA_SDCARD_ROOT)
APPS_PATH ?= $(SDCARD_PATH)/Apps

.PHONY: package package-native package-platform package-mlp1 install-jawaka-app shaders-mlp1 validate-shaders-mlp1 test-shaders-mlp1 smoke-shaders-mlp1 performance-shader-mlp1 qualify-shader-recommendations-mlp1 qualify-shader-expansion-mlp1 assets-mlp1 validate-assets-mlp1 test-assets-mlp1 advanced-shader-menu-patch-test wayland-swap-interval-patch-test sdl-gl-attributes-patch-test sdl-gl-shared-context-patch-test hotkey-poll-block-patch-test rcheevos-long-chains-patch-test power-hold-sync-save-patch-test load-state-sync-smoke-mlp1 get-status-smoke-mlp1 clean

shaders-mlp1:
	$(PYTHON) "$(MLP1_SHADER_TOOL)" build --output "$(MLP1_SHADER_OUTPUT)"

assets-mlp1:
	$(PYTHON) "$(MLP1_ASSET_TOOL)" build --output "$(MLP1_ASSET_OUTPUT)"

validate-assets-mlp1:
	$(PYTHON) "$(MLP1_ASSET_TOOL)" validate --output "$(MLP1_ASSET_OUTPUT)"

test-assets-mlp1:
	$(PYTHON) -m unittest discover -s scripts -p 'test_mlp1_asset_bundle.py'

validate-shaders-mlp1:
	$(PYTHON) "$(MLP1_SHADER_TOOL)" validate --output "$(MLP1_SHADER_OUTPUT)"

test-shaders-mlp1:
	$(PYTHON) -m unittest discover -s scripts -p 'test_mlp1_shader_bundle.py'

advanced-shader-menu-patch-test:
	bash scripts/check-advanced-shader-menu-patch.sh

wayland-swap-interval-patch-test:
	bash scripts/check-wayland-swap-interval-patch.sh

sdl-gl-attributes-patch-test:
	bash scripts/check-sdl-gl-attributes-patch.sh

sdl-gl-shared-context-patch-test:
	bash scripts/check-sdl-gl-shared-context-patch.sh

hotkey-poll-block-patch-test:
	bash scripts/check-hotkey-poll-block-patch.sh

rcheevos-long-chains-patch-test:
	bash scripts/check-rcheevos-long-chains-patch.sh

power-hold-sync-save-patch-test:
	bash scripts/check-power-hold-sync-save-patch.sh

# Needs output/mlp1 from ./build-mlp1.sh with the command-menu patch and the
# MLP1 toolchain image; runs the binary against a test core in that image.
load-state-sync-smoke-mlp1:
	./smoke-mlp1-load-state-sync.sh

get-status-smoke-mlp1:
	./smoke-mlp1-get-status.sh

smoke-shaders-mlp1:
	./smoke-mlp1-shaders.sh

performance-shader-mlp1:
	./performance-mlp1-shader.sh

qualify-shader-recommendations-mlp1:
	./qualify-mlp1-shader-recommendations.sh

qualify-shader-expansion-mlp1:
	./qualify-mlp1-shader-expansion.sh

package package-native package-mlp1:
	@rm -rf "$(PACKAGE_ROOT)"
	@mkdir -p "$(PACKAGE_DIR)"
	@cp -f "pak/launch.sh" "$(PACKAGE_DIR)/launch.sh"
	@cp -f "pak/pak.json" "$(PACKAGE_DIR)/pak.json"
	@cp -R "pak/res" "$(PACKAGE_DIR)/res"
	@chmod 755 "$(PACKAGE_DIR)/launch.sh"
	@find "$(PACKAGE_DIR)" -maxdepth 2 -type f -print | sort

package-platform:
	@test -n "$(PLATFORM)" || { echo "usage: make package-platform PLATFORM=<platform>" >&2; exit 1; }
	@case "$(PLATFORM)" in \
		mlp1|rgdsplus|mac|tg5040|tg5050|my355) $(MAKE) package-mlp1 ;; \
		*) echo "unsupported RetroArch pak platform: $(PLATFORM)" >&2; exit 1 ;; \
	esac

install-jawaka-app: package-native
	@mkdir -p "$(APPS_PATH)/shared"
	@rm -rf "$(APPS_PATH)/shared/$(PACKAGE_NAME)"
	@cp -R "$(PACKAGE_DIR)" "$(APPS_PATH)/shared/$(PACKAGE_NAME)"
	@echo "Installed $(PACKAGE_NAME) to $(APPS_PATH)/shared"

clean:
	rm -rf "$(BUILD)"
