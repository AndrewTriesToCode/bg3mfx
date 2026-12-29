VERSION ?= 0.10.0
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

.PHONY: hook-overhead all install test test-python clean clean-evidence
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
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/spatial-hook-smoke: tests/features/metalfx/spatial-upscaling/spatial_hook_smoke.mm | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -framework AppKit -o $@

$(BIN_DIR)/new-character-crash-fix-smoke: tests/features/new-character-crash-fix/new_character_crash_fix_smoke.mm | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/temporal-hook-smoke: tests/features/metalfx/temporal-upscaling/temporal_hook_smoke.mm src/features/metalfx/temporal-upscaling/TemporalRecovery.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/temporal-replay-smoke: tests/features/metalfx/temporal-upscaling/temporal_replay_smoke.mm src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm src/common/gpu/MetalFXPipeline.h src/common/gpu/GPUResources.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) tests/features/metalfx/temporal-upscaling/temporal_replay_smoke.mm src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/temporal-quality-smoke: tests/features/metalfx/temporal-upscaling/temporal_quality_smoke.mm src/features/metalfx/temporal-upscaling/TemporalUpscaler.h src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm src/common/gpu/MetalFXPipeline.h src/common/gpu/GPUResources.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) tests/features/metalfx/temporal-upscaling/temporal_quality_smoke.mm src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/metal4-bridge-smoke: tests/common/metal4_bridge_smoke.mm src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm src/common/gpu/MetalFXPipeline.h src/common/gpu/GPUResources.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/temporal-jitter-smoke: tests/features/metalfx/temporal-upscaling/temporal_jitter_smoke.mm tests/features/metalfx/temporal-upscaling/temporal_jitter_wrappers.S src/features/metalfx/temporal-upscaling/TemporalJitter.mm src/features/metalfx/temporal-upscaling/TemporalJitter.S src/features/metalfx/ultra-performance/UltraPerformance.h src/common/native/CodePatch.mm src/common/native/CodePatch.h src/features/metalfx/MetalFX.h $(SUPPORTED_BUILD) src/common/Feature.h src/common/Notice.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) tests/features/metalfx/temporal-upscaling/temporal_jitter_smoke.mm src/features/metalfx/temporal-upscaling/TemporalJitter.S tests/features/metalfx/temporal-upscaling/temporal_jitter_wrappers.S -framework Foundation -o $@

$(BIN_DIR)/cas-rule-smoke: tests/features/metalfx/cas-sharpening/cas_rule_smoke.mm src/features/metalfx/cas-sharpening/CASSharpening.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

$(BIN_DIR)/metalfx-smoke: tests/common/metalfx_smoke.mm src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm src/common/gpu/MetalFXPipeline.h src/common/gpu/GPUResources.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) tests/common/metalfx_smoke.mm src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/spatial-upscaler-smoke: tests/features/metalfx/spatial-upscaling/spatial_upscaler_smoke.mm src/features/metalfx/spatial-upscaling/SpatialUpscaler.mm src/features/metalfx/spatial-upscaling/SpatialUpscaler.h src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm src/common/gpu/MetalFXPipeline.h src/common/gpu/GPUResources.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< src/features/metalfx/spatial-upscaling/SpatialUpscaler.mm src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/temporal-upscaler-smoke: tests/features/metalfx/temporal-upscaling/temporal_upscaler_smoke.mm src/features/metalfx/temporal-upscaling/TemporalUpscaler.mm src/features/metalfx/temporal-upscaling/TemporalUpscaler.h src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm src/common/gpu/MetalFXPipeline.h src/common/gpu/GPUResources.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< src/features/metalfx/temporal-upscaling/TemporalUpscaler.mm src/common/gpu/MetalFXPipeline.mm src/common/gpu/GPUResources.mm $(FRAMEWORKS) -o $@

$(BIN_DIR):
	mkdir -p "$(BIN_DIR)"

RUNTIME_SOURCES = \
	src/features/new-character-crash-fix/NewCharacterCrashFix.mm \
	src/features/render-thread-optimizations/RenderThreadOptimizations.mm \
	src/features/metalfx/spatial-upscaling/SpatialUpscaler.mm \
	src/features/metalfx/temporal-upscaling/TemporalUpscaler.mm \
	src/features/metalfx/temporal-upscaling/TemporalJitter.mm \
	src/features/metalfx/temporal-upscaling/TemporalJitter.S \
	src/features/metalfx/frame-generation/FrameInterpolation.mm \
	src/features/power-mode/JobSystem.cpp \
	src/features/power-mode/ThreadPriorities.cpp \
	src/features/power-mode/PowerMode.mm \
	src/features/reduce-locking/UniformSlices.mm \
	src/features/scripting-engine-improvements/ScriptingEngineImprovements.mm \
	src/features/script-fixes/ScriptFixes.mm \
	src/features/animation-optimizations/AnimationOptimizations.mm \
	src/features/ssao-blur-fix/SSAOBlurFix.mm \
	src/features/improved-draw-distance/ImprovedDrawDistance.mm \
	src/features/metalfx/ultra-performance/UltraPerformance.mm \
	src/features/metalfx/cas-sharpening/CASSharpening.mm \
	src/features/improved-shadows/ImprovedShadows.mm \
	src/features/improved-shadows/ShadowMask.mm \
	src/features/improved-shadows/PointLightShadowFix.mm \
	src/features/improved-shadows/DuplicateShadowFix.mm \
	src/features/metalfx/MetalFX.mm \
	src/features/metalfx/MetalFXOptions.mm \
	src/features/metal-hud/MetalHUD.mm \
	src/features/max-frame-rate/MaxFrameRate.mm \
	src/features/improved-display/ImprovedDisplay.mm \
	src/features/custom-menu/CustomMenu.mm \
	src/features/custom-menu/RenderViewFocus.mm \
	src/features/custom-menu/RefreshRepair.mm \
	src/features/custom-menu/FullscreenFit.mm \
	src/common/gpu/GPUResources.mm \
	src/common/gpu/MetalFXPipeline.mm \
	src/common/native/CodePatch.mm \
	src/common/Notice.mm \
	src/common/ScreenTiming.mm \
	src/features/custom-render-stages/CustomRenderStages.mm \
	src/features/custom-pipeline-bundles/CustomPipelineBundles.mm \
	src/features/metalfx/renderer/MetalFXRenderer.mm \
	src/features/metal-hooks/MetalHooks.mm \
	src/features/root/Root.mm
# Root.mm stays last: its constructor, which installs every feature, must run
# after the other files' static initializers (dyld runs them in link order).

RUNTIME_HEADERS = \
	src/features/metalfx/temporal-upscaling/TemporalRecovery.h \
	$(SUPPORTED_BUILD) \
	src/common/Feature.h \
	src/common/Notice.h \
	src/common/ScreenTiming.h \
	src/features/new-character-crash-fix/NewCharacterCrashFix.h \
	src/features/metal-hooks/BindFilter.h \
	src/features/metalfx/spatial-upscaling/SpatialUpscaler.h \
	src/features/metalfx/temporal-upscaling/TemporalUpscaler.h \
	src/features/metalfx/frame-generation/FrameInterpolation.h \
	src/features/power-mode/JobSystem.h \
	src/features/power-mode/ThreadPriorities.h \
	src/features/reduce-locking/UniformSlices.h \
	src/features/scripting-engine-improvements/ScriptingEngineImprovements.h \
	src/features/script-fixes/ScriptFixes.h \
	src/features/animation-optimizations/AnimationOptimizations.h \
	src/features/animation-optimizations/GrannyKernels.h \
	src/features/ssao-blur-fix/SSAOBlurFix.h \
	src/features/improved-draw-distance/ImprovedDrawDistance.h \
	src/features/metalfx/ultra-performance/UltraPerformance.h \
	src/features/metalfx/cas-sharpening/CASSharpening.h \
	src/features/improved-shadows/ShadowMask.h \
	src/features/improved-shadows/ImprovedShadowsShader.h \
	src/features/improved-shadows/PointLightShadowFix.h \
	src/features/improved-shadows/DuplicateShadowFix.h \
	src/features/improved-display/ImprovedDisplayShader.h \
	src/common/gpu/GPUResources.h \
	src/common/gpu/MetalFXPipeline.h \
	src/common/native/CodePatch.h \
	src/features/metalfx/MetalFX.h \
	src/features/custom-menu/CustomMenu.h \
	src/features/custom-render-stages/CustomRenderStages.h \
	src/features/custom-pipeline-bundles/CustomPipelineBundles.h src/features/custom-pipeline-bundles/PipelineRecord.h \
	src/features/custom-menu/RenderViewFocus.h \
	src/features/custom-menu/RefreshRepair.h \
	src/features/custom-menu/FullscreenFit.h \
	src/features/metal-hooks/MetalHooks.h \
	src/features/metal-hooks/MetalHooksInternal.h

$(BIN_DIR)/libBG3MetalFX.dylib: $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) -dynamiclib $(RUNTIME_SOURCES) $(FRAMEWORKS) -o $@
	codesign --force --sign - $@

# The same runtime, with standalone fixture exports unavailable to players.
$(BIN_DIR)/libBG3MetalFXTest.dylib: $(RUNTIME_SOURCES) $(RUNTIME_HEADERS) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) -DBG3MFX_STANDALONE_TEST_HOOKS=1 -dynamiclib $(RUNTIME_SOURCES) $(FRAMEWORKS) -o $@
	codesign --force --sign - $@

# Synthetic BG3/Metal 4 bridge handshake scenarios (developer probe; several
# deliberately stall for seconds, so it is not part of make test).
$(BIN_DIR)/bridge-handshake-sim: tools/probes/bridge_handshake_sim.mm src/common/gpu/GPUResources.mm src/common/gpu/GPUResources.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< src/common/gpu/GPUResources.mm $(FRAMEWORKS) -o $@

$(BIN_DIR)/metalfx-probe: tools/probes/metalfx_probe.m | $(BIN_DIR)
	xcrun clang -fobjc-arc -mmacosx-version-min=26.0 $< $(FRAMEWORKS) -o $@

$(BIN_DIR)/uniform-lock-sim: tools/probes/uniform_lock_sim.cpp | $(BIN_DIR)
	xcrun clang++ -std=c++17 -O2 -Wall -Wextra -mmacosx-version-min=26.0 $< -o $@

test: $(BIN_DIR)/supported-build-smoke $(BIN_DIR)/power-mode-smoke $(BIN_DIR)/script-fixes-smoke $(BIN_DIR)/scripting-engine-improvements-smoke $(BIN_DIR)/improved-display-smoke $(BIN_DIR)/root-smoke $(BIN_DIR)/custom-render-stages-smoke $(BIN_DIR)/custom-pipeline-bundles-smoke $(BIN_DIR)/duplicate-shadow-fix-smoke $(BIN_DIR)/improved-shadows-smoke $(BIN_DIR)/native-shadows-smoke $(BIN_DIR)/point-light-shadow-fix-smoke $(BIN_DIR)/ssao-blur-fix-smoke $(BIN_DIR)/improved-draw-distance-smoke $(BIN_DIR)/animation-optimizations-smoke $(BIN_DIR)/bind-filter-smoke $(BIN_DIR)/frame-generation-hook-smoke $(BIN_DIR)/frame-interpolation-smoke $(BIN_DIR)/metal4-bridge-smoke $(BIN_DIR)/runtime-smoke $(BIN_DIR)/metalfx-smoke $(BIN_DIR)/cas-rule-smoke $(BIN_DIR)/temporal-quality-smoke $(BIN_DIR)/temporal-jitter-smoke $(BIN_DIR)/spatial-upscaler-smoke $(BIN_DIR)/temporal-upscaler-smoke $(BIN_DIR)/spatial-hook-smoke $(BIN_DIR)/temporal-hook-smoke $(BIN_DIR)/new-character-crash-fix-smoke $(BIN_DIR)/libBG3MetalFX.dylib $(BIN_DIR)/libBG3MetalFXTest.dylib $(BIN_DIR)/libBG3MetalFXTest.dylib
	$(BIN_DIR)/supported-build-smoke
	$(BIN_DIR)/power-mode-smoke
	$(BIN_DIR)/script-fixes-smoke $(SCRIPTS_DIR)
	$(BIN_DIR)/scripting-engine-improvements-smoke
	$(BIN_DIR)/root-smoke
	$(BIN_DIR)/custom-render-stages-smoke
	$(BIN_DIR)/custom-pipeline-bundles-smoke
	$(BIN_DIR)/duplicate-shadow-fix-smoke
	$(BIN_DIR)/improved-shadows-smoke
	$(BIN_DIR)/improved-display-smoke
	$(BIN_DIR)/native-shadows-smoke
	$(BIN_DIR)/point-light-shadow-fix-smoke
	$(BIN_DIR)/ssao-blur-fix-smoke
	$(BIN_DIR)/improved-draw-distance-smoke
	$(BIN_DIR)/animation-optimizations-smoke
	$(BIN_DIR)/bind-filter-smoke
	$(BIN_DIR)/frame-generation-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib
	$(BIN_DIR)/frame-generation-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib hdr
	$(BIN_DIR)/frame-generation-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib scaled
	$(BIN_DIR)/frame-generation-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib overlays
	$(BIN_DIR)/frame-generation-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib startup-reset
	$(BIN_DIR)/frame-interpolation-smoke
	BG3MFX_TEST_DIRECT_INPUTS=1 $(BIN_DIR)/frame-interpolation-smoke
	$(BIN_DIR)/metal4-bridge-smoke
	BG3MFX_TEMPORAL_METAL3=1 $(BIN_DIR)/metal4-bridge-smoke
	$(BIN_DIR)/temporal-jitter-smoke
	$(BIN_DIR)/metalfx-smoke
	BG3MFX_TEMPORAL_METAL3=1 $(BIN_DIR)/metalfx-smoke
	$(BIN_DIR)/cas-rule-smoke
	mkdir -p "$(EVIDENCE_DIR)"
	quality_evidence=$$(mktemp -d "$(EVIDENCE_DIR)/$$(date +%F)-temporal-quality-XXXXXX"); \
		$(BIN_DIR)/temporal-quality-smoke "$$quality_evidence/regression"
	$(BIN_DIR)/spatial-upscaler-smoke
	$(BIN_DIR)/temporal-upscaler-smoke
	BG3MFX_TEST_DIRECT_OUTPUT=1 $(BIN_DIR)/temporal-upscaler-smoke
	$(BIN_DIR)/runtime-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib
	BG3MFX_ENABLE=1 BG3MFX_FEATURE_METAL_HOOKS=1 $(BIN_DIR)/runtime-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib
	$(BIN_DIR)/spatial-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib
	$(BIN_DIR)/spatial-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib no-taa
	$(BIN_DIR)/spatial-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib resize
	$(BIN_DIR)/spatial-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib tonemap
	BG3MFX_TEST_ERRORS_STDERR=1 $(BIN_DIR)/spatial-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib bad-format
	$(BIN_DIR)/temporal-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib
	BG3MFX_TEMPORAL_METAL3=1 $(BIN_DIR)/temporal-hook-smoke $(BIN_DIR)/libBG3MetalFXTest.dylib
	$(BIN_DIR)/new-character-crash-fix-smoke $(BIN_DIR)/libBG3MetalFX.dylib

# These exercise the development launch helper, not rendering acceptance.
test-python: $(BIN_DIR)/bg3mfx
	python3 -m unittest discover -s tests -v

clean:
	python3 tools/build/cleanup.py bin "$(BIN_DIR)" "$(EVIDENCE_DIR)"

clean-evidence:
	python3 tools/build/cleanup.py evidence "$(BIN_DIR)" "$(EVIDENCE_DIR)"

$(BIN_DIR)/frame-interpolation-smoke: tests/features/metalfx/frame-generation/frame_interpolation_smoke.mm src/features/metalfx/frame-generation/FrameInterpolation.mm src/features/metalfx/frame-generation/FrameInterpolation.h src/common/gpu/GPUResources.mm src/common/gpu/GPUResources.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< src/features/metalfx/frame-generation/FrameInterpolation.mm src/common/gpu/GPUResources.mm $(FRAMEWORKS) -Isrc -o $@

$(BIN_DIR)/frame-generation-hook-smoke: tests/features/metalfx/frame-generation/frame_generation_hook_smoke.mm | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< $(FRAMEWORKS) -o $@

$(BIN_DIR)/improved-shadows-smoke: tests/features/improved-shadows/improved_shadows_smoke.mm src/features/improved-shadows/ImprovedShadowsShader.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/improved-display-smoke: tests/features/improved-display/improved_display_smoke.mm src/features/improved-display/ImprovedDisplayShader.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/native-shadows-smoke: tests/features/improved-shadows/native_shadows_smoke.mm src/features/improved-shadows/ShadowMask.mm src/features/improved-shadows/ShadowMask.h src/features/improved-shadows/ImprovedShadowsShader.h src/features/custom-pipeline-bundles/CustomPipelineBundles.h src/features/custom-pipeline-bundles/PipelineRecord.h src/features/custom-render-stages/CustomRenderStages.h src/common/Feature.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/point-light-shadow-fix-smoke: tests/features/improved-shadows/point_light_shadow_fix_smoke.mm src/features/improved-shadows/PointLightShadowFix.mm src/features/improved-shadows/PointLightShadowFix.h src/features/metal-hooks/MetalHooks.h src/common/Feature.h src/common/Notice.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

# Developer probe, not part of make test: timings depend on the machine and load.
$(BIN_DIR)/hook-overhead: tools/probes/hook_overhead.mm | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

hook-overhead: $(BIN_DIR)/hook-overhead $(BIN_DIR)/libBG3MetalFX.dylib $(BIN_DIR)/libBG3MetalFXTest.dylib
	$(BIN_DIR)/hook-overhead
	BG3MFX_FEATURE_METAL_HOOKS=1 $(BIN_DIR)/hook-overhead $(BIN_DIR)/libBG3MetalFX.dylib
	BG3MFX_FEATURE_RENDER_THREAD_OPTIMIZATIONS=1 BG3MFX_FEATURE_IMPROVED_SHADOWS=1 BG3MFX_FEATURE_NEW_CHARACTER_CRASH_FIX=1 $(BIN_DIR)/hook-overhead $(BIN_DIR)/libBG3MetalFX.dylib
	BG3MFX_FEATURE_RENDER_THREAD_OPTIMIZATIONS=1 BG3MFX_FEATURE_IMPROVED_SHADOWS=1 BG3MFX_FEATURE_NEW_CHARACTER_CRASH_FIX=1 BG3MFX_FEATURE_METALFX=1 $(BIN_DIR)/hook-overhead $(BIN_DIR)/libBG3MetalFXTest.dylib 3

$(BIN_DIR)/bind-filter-smoke: tests/features/metal-hooks/bind_filter_smoke.mm src/features/metal-hooks/BindFilter.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/root-smoke: tests/features/root/root_smoke.mm src/features/root/Root.mm src/common/Feature.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

$(BIN_DIR)/custom-render-stages-smoke: tests/features/custom-render-stages/custom_render_stages_smoke.mm src/features/custom-render-stages/CustomRenderStages.mm src/features/custom-render-stages/CustomRenderStages.h src/common/Feature.h src/common/native/CodePatch.mm src/common/native/CodePatch.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

$(BIN_DIR)/custom-pipeline-bundles-smoke: tests/features/custom-pipeline-bundles/custom_pipeline_bundles_smoke.mm src/features/custom-pipeline-bundles/CustomPipelineBundles.mm src/features/custom-pipeline-bundles/CustomPipelineBundles.h src/features/custom-pipeline-bundles/PipelineRecord.h src/common/native/CodePatch.mm src/common/Feature.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -framework Metal -o $@

$(BIN_DIR)/duplicate-shadow-fix-smoke: tests/features/improved-shadows/duplicate_shadow_fix_smoke.mm src/features/improved-shadows/DuplicateShadowFix.mm src/features/improved-shadows/DuplicateShadowFix.h src/features/custom-render-stages/CustomRenderStages.mm src/features/custom-render-stages/CustomRenderStages.h src/common/Feature.h src/common/native/CodePatch.mm $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@

$(BIN_DIR)/power-mode-smoke: tests/features/power-mode/power_mode_smoke.cpp src/features/power-mode/JobSystem.cpp src/features/power-mode/ThreadPriorities.cpp src/features/power-mode/JobSystem.h src/features/power-mode/ThreadPriorities.h | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -mmacosx-version-min=26.0 $(filter %.cpp,$^) -o $@

$(BIN_DIR)/supported-build-smoke: tests/common/supported_build_smoke.cpp $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra $< -o $@


$(BIN_DIR)/animation-optimizations-smoke: tests/features/animation-optimizations/animation_optimizations_smoke.cpp src/features/animation-optimizations/GrannyKernels.h | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $< -o $@

$(BIN_DIR)/ssao-blur-fix-smoke: tests/features/ssao-blur-fix/ssao_blur_fix_smoke.cpp tests/features/ssao-blur-fix/ssao_blur_island_wrappers.S $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 tests/features/ssao-blur-fix/ssao_blur_fix_smoke.cpp tests/features/ssao-blur-fix/ssao_blur_island_wrappers.S -o $@

$(BIN_DIR)/improved-draw-distance-smoke: tests/features/improved-draw-distance/improved_draw_distance_smoke.cpp src/features/improved-draw-distance/ImprovedDrawDistance.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $< -o $@

$(BIN_DIR)/scripting-engine-improvements-smoke: tests/features/scripting-engine-improvements/scripting_engine_improvements_smoke.cpp src/features/scripting-engine-improvements/ScriptingEngineImprovements.h $(SUPPORTED_BUILD) | $(BIN_DIR)
	$(CXX) $(CPPFLAGS) -std=c++17 -O2 -Wall -Wextra -arch arm64 $< -o $@

$(BIN_DIR)/script-fixes-smoke: tests/features/script-fixes/script_fixes_smoke.mm src/features/script-fixes/ScriptFixes.h | $(BIN_DIR)
	$(CXX) $(CXXFLAGS) $< -framework Foundation -o $@
