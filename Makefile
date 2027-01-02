VERSION ?= 1.0.0
PREFIX ?= /usr/local
BIN_DIR ?= build/bin
EVIDENCE_DIR ?= build/evidence
# Thoth helpers extracted from the game's paks, local only: script-fixes-smoke
# checks its table against them when they are there.
SCRIPTS_DIR ?= build/evidence/game-scripts
CXX = xcrun clang++
CPPFLAGS = -Isrc
CXXFLAGS = $(CPPFLAGS) -std=c++17 -fobjc-arc -O2 -Wall -Wextra -mmacosx-version-min=26.0
FRAMEWORKS = -framework Foundation -framework Metal -framework MetalFX -framework AppKit -framework QuartzCore
# The supported builds: the shared header and each build's values.
SUPPORTED_BUILD = src/common/native/SupportedBuild.h $(wildcard src/common/native/builds/*.h)

.PHONY: all install test test-present test-python clean clean-evidence run-script-fixes run-runtime
# The runtime players use, and bg3mfx, its launcher, with BG3MFX.app's icon.
all: $(BIN_DIR)/libBG3MetalFX.dylib $(BIN_DIR)/bg3mfx $(BIN_DIR)/BG3MFX.icns

$(BIN_DIR)/bg3mfx: src/launcher/main.m $(SUPPORTED_BUILD) | $(BIN_DIR)
	xcrun clang $(CPPFLAGS) -fobjc-arc -O2 -Wall -Wextra -mmacosx-version-min=26.0 -DBG3MFX_VERSION=\"$(VERSION)\" $< \
		-framework AppKit -framework UniformTypeIdentifiers -o $@

# The icon is drawn at build time (src/launcher/Icon.m), so no image is checked in.
$(BIN_DIR)/bg3mfx-icon: src/launcher/Icon.m | $(BIN_DIR)
	xcrun clang -fobjc-arc -O2 -Wall -Wextra -mmacosx-version-min=26.0 $< \
		-framework AppKit -framework UniformTypeIdentifiers -o $@

$(BIN_DIR)/BG3MFX.icns: $(BIN_DIR)/bg3mfx-icon
	$< $@

# Player install (used by the Homebrew formula): launcher, runtime and icon.
install: $(BIN_DIR)/libBG3MetalFX.dylib $(BIN_DIR)/bg3mfx $(BIN_DIR)/BG3MFX.icns
	install -d "$(PREFIX)/bin" "$(PREFIX)/lib/bg3mfx" "$(PREFIX)/share/bg3mfx"
	install -m 755 $(BIN_DIR)/bg3mfx "$(PREFIX)/bin/bg3mfx"
	install -m 644 $(BIN_DIR)/libBG3MetalFX.dylib "$(PREFIX)/lib/bg3mfx/libBG3MetalFX.dylib"
	install -m 644 $(BIN_DIR)/BG3MFX.icns "$(PREFIX)/share/bg3mfx/BG3MFX.icns"

$(BIN_DIR)/runtime-smoke: tests/integration/runtime_smoke.mm | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -framework QuartzCore -o $@

$(BIN_DIR)/temporal-jitter-smoke: tests/features/metalfx/temporal-upscaling/temporal_jitter_smoke.mm tests/features/metalfx/temporal-upscaling/temporal_jitter_wrappers.S src/features/metalfx/temporal-upscaling/TemporalJitter.mm src/features/metalfx/temporal-upscaling/TemporalJitter.S src/features/metalfx/ultra-performance/UltraPerformance.h src/common/native/CodePatch.mm src/common/native/CodePatch.h src/features/metalfx/MetalFX.h $(SUPPORTED_BUILD) src/common/Feature.h src/common/Notice.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) tests/features/metalfx/temporal-upscaling/temporal_jitter_smoke.mm src/features/metalfx/temporal-upscaling/TemporalJitter.S tests/features/metalfx/temporal-upscaling/temporal_jitter_wrappers.S -framework Foundation -o $@

$(BIN_DIR)/cas-rule-smoke: tests/features/metalfx/cas-sharpening/cas_rule_smoke.mm src/features/metalfx/cas-sharpening/CASSharpening.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

$(BIN_DIR):
	mkdir -p "$(BIN_DIR)"

RUNTIME_SOURCES = \
	src/features/metal4-renderer/Install.mm \
	src/features/metal4-renderer/State.mm \
	src/features/metal4-renderer/Shaders.mm \
	src/features/metal4-renderer/pipeline-bundles/CustomPipelineBundles.mm \
	src/features/metalfx/MetalFX.mm \
	src/features/metalfx/MetalFXOptions.mm \
	src/features/metalfx/temporal-upscaling/TemporalJitter.mm \
	src/features/metalfx/temporal-upscaling/TemporalJitter.S \
	src/features/metalfx/ultra-performance/UltraPerformance.mm \
	src/features/metalfx/cas-sharpening/CASSharpening.mm \
	src/features/max-frame-rate/MaxFrameRate.mm \
	src/features/improved-shadows/ImprovedShadows.mm \
	src/features/improved-shadows/ShadowMask.mm \
	src/features/improved-shadows/PointLightShadowFix.mm \
	src/features/improved-shadows/DuplicateShadowFix.mm \
	src/features/improved-shadows/ShadowCulling.mm \
	src/features/improved-display/ImprovedDisplay.mm \
	src/features/ssao-blur-fix/SSAOBlurFix.mm \
	src/features/power-mode/JobSystem.cpp \
	src/features/power-mode/ThreadPriorities.cpp \
	src/features/power-mode/PowerMode.mm \
	src/features/reduce-locking/UniformSlices.mm \
	src/features/scripting-engine-improvements/ScriptingEngineImprovements.mm \
	src/features/script-fixes/ScriptFixes.mm \
	src/features/animation-optimizations/AnimationOptimizations.mm \
	src/features/improved-draw-distance/ImprovedDrawDistance.mm \
	src/features/larger-texture-cache/LargerTextureCache.mm \
	src/features/faster-texture-streaming/FasterTextureStreaming.mm \
	src/features/reduce-dialog-pop-in/ReduceDialogPopIn.mm \
	src/features/metal-hud/MetalHUD.mm \
	src/features/custom-menu/CustomMenu.mm \
	src/features/custom-menu/RenderViewFocus.mm \
	src/features/custom-menu/FullscreenFit.mm \
	src/features/custom-menu/ComboSelection.mm \
	src/features/custom-menu/AspectRatios.mm \
	src/features/custom-render-stages/CustomRenderStages.mm \
	src/features/notch-area/NotchArea.mm \
	src/features/notch-area/GameSpace.mm \
	src/common/native/CodePatch.mm \
	src/common/Notice.mm \
	src/common/ScreenTiming.mm \
	src/features/root/Root.mm
# Root.mm stays last: its constructor, which installs every feature, must run
# after the other files' static initializers (dyld runs them in link order).
RUNTIME_HEADERS = $(shell find src/common src/features -name '*.h')

# The renderer's encoder: Frame.mm and the parts it includes. C++20, and nothing
# of it is destroyed at exit, while BG3's threads and the GPU may still use it.
RENDERER = src/features/metal4-renderer
RENDERER_HEADERS = $(wildcard $(RENDERER)/*.h $(RENDERER)/metalfx/*.h) src/common/Notice.h src/common/ScreenTiming.h src/common/native/CodePatch.h $(SUPPORTED_BUILD)
RENDERER_FLAGS = $(CPPFLAGS) -std=c++20 -fc++-static-destructors=thread-local -fobjc-arc -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=26.0
$(BIN_DIR)/Frame.o: $(RENDERER)/Frame.mm $(RENDERER_HEADERS) | $(BIN_DIR)
	$(CXX) $(RENDERER_FLAGS) -O2 -c $< -o $@

$(BIN_DIR)/libBG3MetalFX.dylib: $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) $(BIN_DIR)/Frame.o | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) -dynamiclib $(BIN_DIR)/Frame.o $(RUNTIME_SOURCES) $(FRAMEWORKS) -o $@
	codesign --force --sign - $@

$(BIN_DIR)/metalfx-probe: tools/probes/metalfx_probe.m | $(BIN_DIR)
	xcrun clang -fobjc-arc -mmacosx-version-min=26.0 $< $(FRAMEWORKS) -o $@

$(BIN_DIR)/uniform-lock-sim: tools/probes/uniform_lock_sim.cpp | $(BIN_DIR)
	xcrun clang++ -std=c++17 -O2 -Wall -Wextra -mmacosx-version-min=26.0 $< -o $@

# The renderer's tests draw made-up frames with Metal's API and shader
# validation on. They and the runtime test need a Mac with Metal 4.
RENDERER_TESTS = frame barrier granite queue queue_compare metalfx shaders shadow_mask
TESTS = supported-build power-mode scripting-engine-improvements root custom-render-stages stage-lists pipeline-bundles duplicate-shadow-fix improved-shadows shadow-culling native-shadows shadow-mask-release improved-display display-pipelines ssao-blur-fix improved-draw-distance larger-texture-cache faster-texture-streaming reduce-dialog-pop-in animation-optimizations temporal-jitter cas-rule metalfx-options
METAL_CHECKS = MTL_DEBUG_LAYER=1 MTL_SHADER_VALIDATION=1
.PHONY: $(TESTS:%=run-%) $(RENDERER_TESTS:%=run-renderer-%)

# One target for each program, so `make -j8 test` runs them side by side.
test: $(TESTS:%=run-%) $(RENDERER_TESTS:%=run-renderer-%) run-script-fixes run-runtime
$(TESTS:%=run-%): run-%: $(BIN_DIR)/%-smoke
	MTL_DEBUG_LAYER=1 $<
$(RENDERER_TESTS:%=run-renderer-%): run-renderer-%: $(BIN_DIR)/renderer/%
	$(METAL_CHECKS) $<
run-script-fixes: $(BIN_DIR)/script-fixes-smoke
	$< $(SCRIPTS_DIR)
run-runtime: $(BIN_DIR)/runtime-smoke $(BIN_DIR)/libBG3MetalFX.dylib
	BG3MFX_ENABLE=1 BG3MFX_FEATURE_METALFX=1 BG3MFX_FEATURE_IMPROVED_SHADOWS=1 BG3MFX_FEATURE_IMPROVED_DISPLAY=1 $^

# Presenting needs a screen: a small window shows for about a minute.
test-present: $(BIN_DIR)/renderer/present
	MTL_HUD_ENABLED=1 $(METAL_CHECKS) $<
	MTL_HUD_ENABLED=1 $(METAL_CHECKS) $< rgba16float

$(BIN_DIR)/renderer/shaders: RENDERER_TEST_SOURCES = $(RENDERER)/Shaders.mm $(RENDERER)/State.mm src/features/improved-shadows/PointLightShadowFix.mm
$(BIN_DIR)/renderer/%: tests/features/metal4-renderer/%_smoke.mm tests/features/metal4-renderer/FrameFixture.inc $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) $(RENDERER)/Frame.mm | $(BIN_DIR)
	mkdir -p $(@D)
	$(CXX) $(RENDERER_FLAGS) -Wno-unused -Wno-misleading-indentation -Wno-sign-compare -Wno-missing-field-initializers -O1 -g $< $(RENDERER_TEST_SOURCES) $(FRAMEWORKS) -o $@

# These exercise the development launch helper, not rendering acceptance.
test-python: $(BIN_DIR)/bg3mfx
	python3 -m unittest discover -s tests -v

clean:
	python3 tools/build/cleanup.py bin "$(BIN_DIR)" "$(EVIDENCE_DIR)"

clean-evidence:
	python3 tools/build/cleanup.py evidence "$(BIN_DIR)" "$(EVIDENCE_DIR)"

$(BIN_DIR)/improved-shadows-smoke: tests/features/improved-shadows/improved_shadows_smoke.mm src/features/improved-shadows/ImprovedShadowsShader.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/shadow-culling-smoke: tests/features/improved-shadows/shadow_culling_smoke.cpp src/features/improved-shadows/ShadowReach.h | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra $< -o $@

$(BIN_DIR)/improved-display-smoke: tests/features/improved-display/improved_display_smoke.mm src/features/improved-display/ImprovedDisplayShader.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/native-shadows-smoke: tests/features/improved-shadows/native_shadows_smoke.mm src/features/improved-shadows/ShadowMask.mm src/features/improved-shadows/ShadowMask.h src/features/improved-shadows/ImprovedShadowsShader.h $(wildcard $(RENDERER)/pipeline-bundles/*.h) $(RENDERER)/Renderer.h src/features/custom-render-stages/CustomRenderStages.h src/common/Feature.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/root-smoke: tests/features/root/root_smoke.mm src/features/root/Root.mm src/common/Feature.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

$(BIN_DIR)/custom-render-stages-smoke: tests/features/custom-render-stages/custom_render_stages_smoke.mm src/features/custom-render-stages/CustomRenderStages.mm src/features/custom-render-stages/CustomRenderStages.h src/common/Feature.h src/common/native/CodePatch.mm src/common/native/CodePatch.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

$(BIN_DIR)/duplicate-shadow-fix-smoke: tests/features/improved-shadows/duplicate_shadow_fix_smoke.mm src/features/improved-shadows/DuplicateShadowFix.mm src/features/improved-shadows/DuplicateShadowFix.h src/features/custom-render-stages/CustomRenderStages.mm src/features/custom-render-stages/CustomRenderStages.h src/common/Feature.h src/common/native/CodePatch.mm $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

$(BIN_DIR)/power-mode-smoke: tests/features/power-mode/power_mode_smoke.cpp src/features/power-mode/JobSystem.cpp src/features/power-mode/ThreadPriorities.cpp src/features/power-mode/JobSystem.h src/features/power-mode/ThreadPriorities.h | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -mmacosx-version-min=26.0 $(filter %.cpp,$^) -o $@

$(BIN_DIR)/supported-build-smoke: tests/common/supported_build_smoke.cpp $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra $< -o $@

$(BIN_DIR)/animation-optimizations-smoke: tests/features/animation-optimizations/animation_optimizations_smoke.cpp src/features/animation-optimizations/GrannyKernels.h | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $< -o $@

$(BIN_DIR)/improved-draw-distance-smoke: tests/features/improved-draw-distance/improved_draw_distance_smoke.cpp src/features/improved-draw-distance/ImprovedDrawDistance.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $< -o $@

$(BIN_DIR)/larger-texture-cache-smoke: tests/features/larger-texture-cache/larger_texture_cache_smoke.cpp src/features/larger-texture-cache/LargerTextureCache.h src/common/native/CodePatch.mm src/common/native/CodePatch.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $(filter %.cpp %.mm,$^) -o $@

$(BIN_DIR)/faster-texture-streaming-smoke: tests/features/faster-texture-streaming/faster_texture_streaming_smoke.cpp src/features/faster-texture-streaming/FasterTextureStreaming.h src/common/native/CodePatch.mm src/common/native/CodePatch.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $(filter %.cpp %.mm,$^) -o $@

$(BIN_DIR)/reduce-dialog-pop-in-smoke: tests/features/reduce-dialog-pop-in/reduce_dialog_pop_in_smoke.cpp src/features/reduce-dialog-pop-in/ReduceDialogPopIn.h src/common/native/CodePatch.mm src/common/native/CodePatch.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $(filter %.cpp %.mm,$^) -o $@

$(BIN_DIR)/scripting-engine-improvements-smoke: tests/features/scripting-engine-improvements/scripting_engine_improvements_smoke.cpp src/features/scripting-engine-improvements/ScriptingEngineImprovements.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $< -o $@

$(BIN_DIR)/script-fixes-smoke: tests/features/script-fixes/script_fixes_smoke.mm src/features/script-fixes/ScriptFixes.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

# These include a feature's source and call it. The BG3 menu calls that they do
# not reach stay undefined.
FEATURE_TEST = -Wno-unused -Wl,-undefined,dynamic_lookup
$(BIN_DIR)/metalfx-options-smoke: tests/features/metalfx/options_smoke.mm $(RENDERER)/State.mm $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $(FEATURE_TEST) $< $(RENDERER)/State.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/display-pipelines-smoke: tests/features/improved-display/pipelines_smoke.mm $(RENDERER)/Shaders.mm $(RENDERER)/State.mm $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $(FEATURE_TEST) $< $(RENDERER)/Shaders.mm $(RENDERER)/State.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/shadow-mask-release-smoke: tests/features/improved-shadows/shadow_mask_release_smoke.mm $(RENDERER)/Shaders.mm $(RENDERER)/State.mm $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $(FEATURE_TEST) $< $(RENDERER)/Shaders.mm $(RENDERER)/State.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/ssao-blur-fix-smoke: tests/features/ssao-blur-fix/ssao_blur_fix_smoke.mm $(RENDERER)/Shaders.mm $(RENDERER)/State.mm src/common/native/CodePatch.mm $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $(FEATURE_TEST) $< $(RENDERER)/Shaders.mm $(RENDERER)/State.mm src/common/native/CodePatch.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/stage-lists-smoke: tests/features/custom-render-stages/stage_lists_smoke.mm src/features/improved-shadows/DuplicateShadowFix.mm src/common/native/CodePatch.mm $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $(FEATURE_TEST) $< src/features/improved-shadows/DuplicateShadowFix.mm src/common/native/CodePatch.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/pipeline-bundles-smoke: tests/features/metal4-renderer/pipeline-bundles/pipeline_bundles_smoke.mm $(wildcard $(RENDERER)/pipeline-bundles/*) src/common/native/CodePatch.mm src/common/Feature.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@
