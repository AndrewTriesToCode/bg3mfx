#pragma once
// The supported Steam executables. C/Objective-C, C++, and the Python
// development launcher consume these definitions.
//
// BG3MFX_SUPPORTED_BUILDS lists each supported build's version, universal
// executable SHA-256 and ARM64 runtime UUID, newest first. The launcher
// accepts any of them; the runtime picks the build whose UUID the running
// executable carries (BG3MFXBuild::Select) and installs its native features
// from that build's values (BG3MFXBuild::Active). Each build's values are in
// builds/<version>.h. Everything else here (object layouts, our own patch
// words, island reservations) is shared by every supported build: move a
// value into Build when a build needs a different one.
#define BG3MFX_SUPPORTED_BUILDS(X) \
    X("4.1.1.7854485", "043b073a3586bbf806da0dc2bee53a582f8c18306dedbba1221a14eef836cd59", "C3C09FA4-EDA7-31AB-9165-9EFD0288CBB6") \
    X("4.1.1.7631656", "d81e0420d9158e6e58c55af62e8490366768d7376a92868d3bf55d05d561519b", "3B6F6492-114E-3EA2-BC64-DFDDBD361434")
// "4.1.1.7854485, 4.1.1.7631656": every supported version, for messages.
#define BG3MFX_SUPPORTED_VERSION_ITEM(version, sha256, uuid) ", " version
#define BG3MFX_SUPPORTED_VERSIONS (&(BG3MFX_SUPPORTED_BUILDS(BG3MFX_SUPPORTED_VERSION_ITEM))[2])

#ifdef __cplusplus
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <initializer_list>
#include <strings.h>
namespace BG3MFXBuild {
// Addresses are unslid ARM64 virtual addresses; callers add the validated
// image slide. Installers keep their instruction and shape guards: a value
// here says where to look, the guard checks what is there.
inline constexpr uintptr_t ImageBase = 0x100000000;
inline constexpr uintptr_t HeaderPadding = 0x100004000;

// CAS sharpening (src/features/metalfx/cas-sharpening/). ls::PostProcessStep_CAS::
// UpdateIsRenderingInternal is `adrp x8, settings page; ldr x8, [x8, #0x118]; if
// settings+0xa1 (CAS enabled) is clear, the step is off; else the step is on
// only while settings+0x97 (the upscaling type) < 1, Off`. The hook replaces
// the function at its second instruction (`ldr x8, [x8, #0x118]`, which can move
// to an island) and writes the step's rendering byte itself.
namespace CASRendering {
inline constexpr size_t SettingsCASEnabled = 0xa1, SettingsUpscalingType = 0x97, StepIsRendering = 0x18;
// Video options: the CAS tick box (id 105) and sharpness slider (id 106).
inline constexpr uint16_t TickBoxID = 105, SliderID = 106;
// VideoOptionsManager::ApplyTickBox stores the CAS tick (manager +0x101, which
// PublishSettings copies to settings +0xa1) only when the native upscaling type
// (+0xf7) is not 1 to 3, else it drops a ticked box: its `b.lo` skips the store
// and becomes a nop. (Its anti-aliasing check never applies: TAA is value 2.)
// rf::GraphicSettings::SetResolutionUpscaleFSR1 (Menu SetQuality) always
// clears CAS (+0xa1), so metalfx puts the player's choice back after it.
inline constexpr uint32_t ApplyTickBoxTypeCheckPatched = 0xd503201f;
}
// Lua garbage collection (src/features/scripting-engine-improvements/): Lua
// 5.3's lua_gc, luaC_step and global_State, the same code in every supported build.
namespace LuaGarbageCollection {
inline constexpr int OptionStep = 5; // LUA_GCSTEP
// Instructions, by offset from lua_gc, that use the layout below: `ldr x19,
// [x0, #0x18]`; `ldp x8, x9, [x19, #0x10]` and `add x8, x9, x8` (LUA_GCCOUNT);
// `ldrb w8, [x19, #0x55]`, `cmp w8, #0x7` and `cset w0, eq` (LUA_GCSTEP's
// result); and luaC_step's `ldr x8, [x20, #0x28]` (setpause).
struct Guard { size_t offset; uint32_t word; };
inline constexpr Guard Guards[] = {{0x1c, 0xf9400c13}, {0xa0, 0xa9412668}, {0xa4, 0x8b080128},
    {0x1b4, 0x39415668}, {0x1b8, 0x71001d1f}, {0x1bc, 0x1a9f17e0}, {0xd06c, 0xf9401688}};
}
namespace LuaGarbageCollection::Layout {
// lua_State's l_G. In global_State: totalbytes and GCdebt (their sum is the
// memory in use), GCestimate (what the last cycle kept) and gcstate, which is
// GCSpause between cycles.
inline constexpr size_t StateGlobal = 0x18, TotalBytes = 0x10, Debt = 0x18, Estimate = 0x28, Phase = 0x55;
inline constexpr uint8_t PhasePause = 7;
}
namespace ScriptFixes::Layout {
// ls::FileReader: loaded flag (u8), data, size (u64). For a packaged file the
// data can be the FileManager's own copy, shared by every reader.
inline constexpr size_t ReaderLoaded = 0x00, ReaderData = 0x08, ReaderSize = 0x18;
// ls::Path is an ls::STDString: when byte 15 is negative, a pointer at 0 and
// a u32 length at 8; otherwise the characters inline, length in byte 15.
inline constexpr size_t StringLong = 0x0f, StringLength = 0x08;
}
// reduce-dialog-pop-in (src/features/reduce-dialog-pop-in/). Offsets, and vtable
// slots in bytes.
namespace ReduceDialogPopIn::Layout {
// ecl::Character: its entity id and world. ls::TransformComponent: x, y, z.
inline constexpr size_t CharacterEntity = 0x28, CharacterWorld = 0x30, TransformPosition = 0x10;
// ls::Visual, as TimelineSystem::Update and CollectVirtualTextureResourceIds
// read it: its type (the first virtual), objects with an AppliedMaterial each,
// and attached visuals; the material's textures.
inline constexpr uint32_t VisualType = 0x1001;
inline constexpr size_t VisualObjects = 0x98, VisualObjectCount = 0xa4, ObjectStride = 0x10, ObjectMaterial = 0xc0, ObjectFlags = 0x89;
inline constexpr uint8_t ObjectSkip = 0x10;
inline constexpr size_t VisualAttachments = 0xb8, VisualAttachmentCount = 0xc4, AttachmentStride = 0x30, AttachmentUsed = 0x18;
inline constexpr size_t MaterialTextures = 0x198, MaterialTextureCount = 0x1a4, TextureStride = 0x18, TextureId = 0x4;
// ls::MoveableObject, which these are: its bounds, as ls::TextureCullStage passes them.
inline constexpr size_t ObjectBounds = 0x40;
// ls::ResourceManager's containers, one a bank; ls::VirtualTextureResource.
inline constexpr size_t ResourceBanks = 0x28, GetResource = 0x30, ResourceTileSet = 0x21, ResourceName = 0x54;
inline constexpr uint32_t VirtualTexture = 0x17;
// vt::GraniteManager.
inline constexpr size_t ManagerLock = 0x110, ManagerTileSets = 0xe0, ManagerTileSetCount = 0xec, TileSetStride = 0x1e0;
// Granite's TileSetImplementation, IStreamingTexture, GpuCache (its tile
// count) and ContextImplementation (its lock, and the Transcoder's free slots).
inline constexpr size_t FindTexture = 0x08, TileWidth = 0x10, TileHeight = 0x14, TileBorder = 0x18, TileSetLevels = 0x1c, TileSetLayers = 0x28,
    TileSetColumns = 0x84, TileSetRows = 0xbc, TileSetId = 0x100, TileSetContext = 0x108, TileSetCaches = 0xca0;
inline constexpr size_t TextureWidth = 0x18, TextureHeight = 0x20, TextureLevels = 0x28, TextureX = 0x30, TextureY = 0x38;
inline constexpr size_t CacheCapacity = 0x100;
inline constexpr size_t ContextTileSets = 0x28, ContextTileSetCount = 0x30, ContextFreeSlots = 0xf0, ContextLock = 0x1714, ContextBusy = 0x1754;
// ls graphics settings.
inline constexpr size_t SettingsTextureQuality = 0x36;
}
// draw-distance (src/features/improved-draw-distance/): ls::GlobalSwitches::Reset sets
// the size cull's full-strength distance, one per Detail Distance value, at
// switches +0x80/+0x84/+0x88. +0x80 is the last float of the 16-byte constant
// `ldr q0` loads for +0x74 (its first three floats are the size thresholds);
// +0x84/+0x88 come from `mov w9, #0x42480000` (50.0) and `dup.2s v0, w9`.
// Nothing else reads that constant.
namespace ImprovedDrawDistance {
inline constexpr size_t ResetConstantDistanceWord = 3;
}
// Larger texture cache (src/features/larger-texture-cache/):
// vt::GraniteManager keeps the byte size of Granite's GPU tile cache at +0xdf0
// (32-bit), picked by Init and OnGraphicsSettingsChange. GetOrCreateGpuCache
// alone hands it to Granite, as a 64-bit argument.
// Faster texture streaming (src/features/faster-texture-streaming/): how many
// tiles Granite decodes at once, and the level and time limit of the preload of
// a dialogue actor's textures.
// SSAO blur fix (src/features/ssao-blur-fix/): rf::RendererCommandBuffer::
// CompareSetAndBindConstantBuffer<ls::sb::PPSAO_Blur::blur>.
// A changed value goes to the DynamicCB's next ring slot at once (counter
// +0x28, slots at +0x00). With unified memory it then records op 0x08 with
// the DynamicCB itself, and replay binds the slot of the counter at replay:
// the frame's last write, the vertical direction, for both blur passes
// Bind is that branch, from its AddCommand setup to its `b` to the tail. Its
// `str x20, [x0, #0x8]` (the record's buffer) becomes a call to
// BG3MFXSSAOBind, which records op 0x07 with the slot just written.
namespace SSAOBlur {
inline constexpr size_t BufferWord = 5;
}
// Ultra Performance's render scale (src/features/metalfx/ultra-performance/). BG3's
// FSR resolution code reads render scale = Table[quality] (four floats: 1.3, 1.5,
// 1.7, 2.0) inline in rf::RenderFrame::Resize, BaseApp::InitAPI and
// ls::PostProcessStep_FSR::ExecuteWTKernel, after `cmp quality, #3` sends any
// higher quality to scale 1.0 (the kernel's constant is the table value x 8,
// and 8 above 3). Each site is patched to compare against 4 and to load the
// table through a pointer in an island (adrp x9, island page; ldr x9, [x9,
// slot]) in place of adrp x9, table page; add x9, x9, table offset.
namespace RenderScale {
struct Compare { uintptr_t address; uint32_t original, patched; };
struct Load { uintptr_t address; uint32_t adrp; }; // the adrp x9; the next word is the add
}

// View stage lists (src/features/custom-render-stages/). BaseApp::
// InitFrameStages(view) passes fixed packs of AppStageType codes, one virtual
// call each, to BaseApp::InitFrameStages(view, Span); App's vtable (the only
// subclass) holds both. Packs are function-local statics in __TEXT,__const.
namespace CustomRenderStages {
// Stage methods features can override: the stage class's vtable entry (vtable
// + 0x10 + slot * 8) and BG3's method in it. Slots count from the address
// point of ls::RenderStage's primary vtable.
struct StageMethodSlot { uint8_t type, slot; uintptr_t entry, method; };
}
namespace CustomRenderStages::Layout {
// BaseApp's default ("default") and Fullscreen views; a view's RenderFrame,
// whose +0x38 (RenderFrameDesc +0x28) is set for offscreen frames.
inline constexpr size_t AppDefaultView = 0x88;
inline constexpr size_t AppFullscreenView = 0x90;
inline constexpr size_t ViewFrame = 0x8;
inline constexpr size_t FrameOffscreen = 0x38;
}
// A pipeline record (0x2b, 0x88 bytes): the rf::PrepareDrawData that
// SetPipelineState builds from an rf::PipelineState, from record +0x08.
// MetalRenderer::PrepareDraw copies it into the renderer's pending state:
// the program (BG3's ShaderID, pending +0x20e0), the depth-stencil state
// handle (+0x20f8), the stencil reference (u32, +0x2104), the rasterizer
// state pointer (+0x20e8) and the blend state handle (+0x20f0). AcquirePass
// builds the Metal pipeline from the program and the blend state, which are
// in its cache key; the depth-stencil state and rasterizer are encoder state.
// +0x80 is the PipelineState's descriptor hash.
namespace PipelineRecord {
inline constexpr uint8_t Op = 0x2b;
inline constexpr size_t Bytes = 0x88;
inline constexpr size_t Program = 0x08, DepthState = 0x10, StencilRef = 0x18, Rasterizer = 0x20, Blend = 0x28;
}

// Custom pipeline bundles (src/features/metal4-renderer/pipeline-bundles/). BG3 calls
// a program a shader (ShaderID, CreateShader); its pieces of a pipeline are
// made by the functions in Build::CustomPipelineBundles. ls::Path::Path is
// called as RenderStage::LoadEngineShader calls it, with root 1 and
// *DefaultShaderPath.
namespace CustomPipelineBundles {
inline constexpr int EngineShaderRoot = 1;
}
// metal4-renderer: functions, vtable slots and data that are at the same place in
// every supported build. Stages.h has the stages' vtables and Queue.h the code
// that its stand-in relies on, also the same in each; Build::Metal4Renderer has
// what moved.
namespace Metal4Renderer {
inline constexpr uintptr_t
    // ls::GameRenderView::FinishRecording(), and the two vtable slots that hold it.
    FinishView = 0x105f7d304, FinishViewSlot = 0x1088677c0, FinishGameViewSlot = 0x1087a05e0,
    // ls::ShadowStageJob::ExecuteWTKernel()'s thunk, and its slot.
    ShadowKernel = 0x105d3d46c, ShadowKernelSlot = 0x10885c788,
    // ls::WorkerThreadBatch::WaitForCompletion(bool), and
    // LeaveGameDrawScopeBatch::s_WorkerThreadBatch, the frame's last batch.
    WaitForBatch = 0x1065512d4, LastFrameBatch = 0x108ac8048,
    // rf::metal::MetalRenderer::EndBlitPass(bool).
    EndBlitPass = 0x10645f56c,
    // rf::metal::GPUDevice::HashPipelineDescriptor and CreatePipelineState.
    HashPipelineDescriptor = 0x10645bf48, CreatePipeline = 0x10645c0d8,
    // ls::SRWKernelLock::ReadLock() and ReadUnlock().
    ReadLock = 0x106535eec, ReadUnlock = 0x10653613c,
    // rf::tex::GetSRGBCounterpartFormat(EFormat).
    SRGBFormat = 0x106497fec,
    // GPUDevice::HasUnifiedMemory()'s cached answer, GlobalRenderResources::
    // s_DefaultTransparentTextureID, _GraphicSettings and RendererBase::s_Instance.
    UnifiedMemory = 0x108af4128, DefaultTexture = 0x108af42b8, Settings = 0x108af4118, RendererInstance = 0x108af4120,
    // vtables of vt::GraniteManager and Graphine::Granite::Metal::MTLDevice.
    GraniteManagerVTable = 0x1087b9960, GraniteDeviceVTable = 0x1085dc150;
}
// improved-display: entry hooks on two functions and one patched instruction.
// The calibration's first phase `mov w8, #1` becomes `mov w8, #2`.
namespace ImprovedDisplay {
inline constexpr uint32_t CalibrationFirstPhasePatched = 0x52800048;  // mov w8, #2
}
// notch-area (src/features/notch-area/): Build::NotchArea has the functions.
namespace NotchArea::Layout {
// ui::NoesisUIManager: its view, a Noesis::IView *.
inline constexpr size_t ManagerView = 0x70;
// Noesis::View: its IView base (the thunks subtract 0x10) and its content.
inline constexpr size_t ViewInterface = 0x10;
inline constexpr size_t ViewContent = 0x20;
}
namespace ImprovedDisplay::Layout {
// GraphicSettings (Temporal Settings): HDR paper white (float, nits), which
// PostProcessStep_ComputeLUTs applies to the display LUT's output (x / 100).
inline constexpr size_t SettingsPaperWhite = 0x80;
// GameRenderView: the state-changed flag (u8) Update consumes.
inline constexpr size_t RenderViewStateChanged = 0x2b78;
}
namespace CustomPipelineBundles::Layout {
// s_Data's GPU device, and its ObjectContainers: each with entry pages, salt
// pages and entries per page, at +0x00, +0x08 and +0x10.
inline constexpr size_t DataDevice = 0x2128;
inline constexpr size_t Programs = 0x08, BlendStates = 0x1e8, DepthStates = 0x278;
inline constexpr size_t Pages = 0x00, Salts = 0x08, PageSize = 0x10;
inline constexpr size_t CoreLibrary = 0x840;                     // Core.metallib; +0x848 Materials.metallib
// A program's entry and its stage functions; +0x28 is a third stage,
// presumably compute.
inline constexpr size_t ProgramBytes = 0x50, Vertex = 0x18, Fragment = 0x20;
// Blend and depth-stencil entries: 16 bytes, the entry's own handle at +0x08.
// A depth-stencil entry holds its id<MTLDepthStencilState> at +0x00; a blend
// entry its seven bytes (Metal makes blending part of the pipeline).
inline constexpr size_t StateBytes = 0x10;
// ls::Path: 16 bytes, an ls::STDString. Byte +0x0f negative:
// heap text at +0x00, length u32 at +0x08; otherwise inline text, length in
// byte +0x0f (ResourceManager::InstantiateShader reads it so).
inline constexpr size_t PathBytes = 0x10, PathHeapLength = 0x08, PathInlineLength = 0x0f;
}

// Improved shadows (src/features/improved-shadows/ShadowMask.mm): ls::CascadedShadowMaskStage's
// kernel records into the list embedded at List. It picks this frame's
// program from the table into Current, begins its render pass and subpass
// (BeginRenderSubPass resets MetalRenderer's highest bound slots, not its
// texture table), binds fragment textures 0-5 and 36, and draws.
// GetTextureSRV(out, sceneGraph, hash, -1, 0) is called as the kernel calls
// it; SetTextureSafe(list, sb::Binding by value, info*) records a texture
// bind, or binds it at once when the list's byte +0x82 is set, and binds
// GlobalRenderResources' transparent default texture for a texture it
// doesn't know (null included). Load gets its programs with
// ShaderManager::GetShader by name; Unload calls RemoveShader on each.
namespace Shadows {
inline constexpr uint8_t StageType = 0x03;
inline constexpr uint32_t GBuffer0 = 0x4c0d1b61;               // view-space normal, RG16Float
}
namespace Shadows::Layout {
// Load's 12 programs: 3 quality rows (PCSS 2048, PCSS 1024, PCF 1024) of
// 1-4 cascades. The kernel copies one to Current.
inline constexpr size_t Programs = 0x2198, Current = 0x2190;
// RenderStage::StartRecording schedules the kernel only when
// this byte is set; otherwise it calls Cancel without beginning the list.
inline constexpr size_t RecordingEnabled = 0x18;
inline constexpr size_t SceneGraphOwner = 0x10;
inline constexpr size_t List = 0x30;
// Shadow culling. ls::ShadowCullStage, one for each sun shadow map, and its job
// (a base at +0xd0): the render frame, which map (0 to 3), and the planes that
// CascadedShadowBufferStage::StartRecording sets and Cull copies: the map's four
// sides, near and far, then the camera planes that face away from the sun; 11
// at most, inside where n.p + w >= 0.
inline constexpr size_t CullJob = 0xd0, CullFrame = 0x08, CullCascade = 0x1f4, CullPlanes = 0x230, CullPlaneCount = 0x2e0;
// The render frame: its kind (0 and 1 are drawn with a scene), view and scene.
inline constexpr size_t FrameKind = 0x2268, FrameView = 0x21d8, FrameScene = 0x2b80;
// The view's camera entity and world; ls::CameraComponent's rf::CameraController:
// its planes in world space, and the virtual that returns its position.
inline constexpr size_t ViewCamera = 0x308, ViewWorld = 0x310, ComponentCamera = 0x08, CameraPlanes = 0x200, CameraPosition = 10;
// ls::Scene: whether it is in use, its lock, and the group of its ls::TerrainROs
// (ls::SceneCullData): the objects, and for each the kinds of frame it is drawn in.
inline constexpr size_t SceneReady = 0x08, SceneLock = 0x40, SceneTerrains = 0xb40, GroupObjects = 0x160, GroupFlags = 0x170;
inline constexpr uint32_t DrawnIn[] = {0x200, 0x400}; // by FrameKind
inline constexpr uint32_t CastsSunShadow = 0x1e;      // one for each of the four maps
// Planes that a cull trigger adds to what the camera sees, as CullStage's kernel
// reads them: the trigger's entity and world, and the component's switch. The
// component starts with the planes, inside where n.p + w >= 0.
inline constexpr size_t FrameCullTrigger = 0x2328, TriggerEntity = 0x20, TriggerWorld = 0x28, TriggerActive = 0x60;
// ls::Visual, which ls::Terrain is, as GetFadeOpacity reads it: its entity and
// world, and the visual it hangs from. ls::FadingView0Component and
// FadingView1Component, by FrameKind, start with the opacity.
inline constexpr size_t VisualEntity = 0x108, VisualWorld = 0x110, VisualParent = 0xc8;
// ls::DynamicArray's count.
inline constexpr size_t ArrayCount = 0x0c;
// ls::TerrainRO: its rotation, position and scale, its bounds and its
// ls::Terrain. ls::Terrain's ls::TerrainPatches: their
// place, size and row length, and the terrain's heights, as
// TerrainPatch::UpdateBound reads them.
inline constexpr size_t ObjectRotation = 0x08, ObjectBounds = 0x40, ObjectTerrain = 0x90, TerrainPatches = 0x1a0,
    PatchHeights = 0x30;
}

namespace Menu::Layout {
inline constexpr size_t Items = 0x30;
inline constexpr size_t ItemCount = 0x3c;
inline constexpr size_t ItemID = 0x88;
inline constexpr size_t CheckboxValue = 0xa8;
// A tick box's value observers (called with the new bool) and their count.
inline constexpr size_t CheckboxObservers = 0x98, CheckboxObserverCount = 0xa4;
inline constexpr size_t ItemEnabled = 0x2c;
inline constexpr size_t EnabledObservers = 0x78;
inline constexpr size_t EnabledObserverCount = 0x84;
inline constexpr size_t ObserverStride = 0x48;
inline constexpr size_t ComboCount = 0x9c;
inline constexpr size_t ComboItems = 0x90;
inline constexpr size_t ComboItemStride = 0x24;
inline constexpr size_t ComboItemValue = 0x20;
// RefreshUIUpscaleMode notifies these (no argument) after rebuilding a combo's items.
inline constexpr size_t ComboItemsObservers = 0xa8;
inline constexpr size_t ComboItemsObserverCount = 0xb4;
inline constexpr size_t ComboSelection = 0xd0;
// Whether the page lists each item's name and description below the option's
// own (VMComboBoxSetting::ShowComboItemsDescriptions); InitOptions sets it on
// Display Mode.
inline constexpr size_t ComboShowsItemDescriptions = 0xd4;
inline constexpr size_t SelectionCallback = 0x38;
inline constexpr size_t SelectionObservers = 0xc0;
inline constexpr size_t SelectionObserverCount = 0xcc;
inline constexpr size_t NativeUpscalingType = 0xf7;
// VideoOptionsManager: the width and height in use (int32), and its displays, each
// with aspect ratios, each with resolutions (width and height, int32, then the refresh
// rates). Arrays are a malloc'd pointer, a capacity and a count.
inline constexpr size_t CurrentWidth = 0x70, CurrentHeight = 0x74;
inline constexpr size_t Displays = 0x108, DisplayCount = 0x114, DisplayStride = 0x38;
inline constexpr size_t Ratios = 0x28, RatioCount = 0x34, RatioStride = 0x20;
inline constexpr size_t Resolutions = 0x10, ResolutionCapacity = 0x18, ResolutionCount = 0x1c, ResolutionStride = 0x18;
inline constexpr size_t NativeQuality = 0xf8;
// Upscaling Sharpness (slider 101): the manager's FSR RCAS sharpness (0-1),
// which SetResolutionUpscaleFSR1 resets to 0.8 whenever the quality changes,
// and the slider's displayed value (0-100) with its value observers.
inline constexpr size_t UpscaleSharpness = 0xfc;
inline constexpr size_t SliderValue = 0xb8;
inline constexpr size_t SliderObservers = 0xa8;
inline constexpr size_t SliderObserverCount = 0xb4;
inline constexpr size_t SettingsStorage = 0x60;
// VSync (SettingsStorage + 0x28): ApplyComboBox of combo 82 writes the halfword
// 0 (Off), 0x0001 (Double) or 0x0101 (Triple, +0x89).
inline constexpr size_t VSync = 0x88;
// PublishSettings(manager, bool) copies the storage's first 0xa8 bytes (two
// ls::STDStrings at +0x60 and +0x70 by copy construction) and reads +0x131.
inline constexpr size_t PublishedSettingsBytes = 0xa8, PublishedManagerBytes = 0x140;
inline constexpr size_t CallbackManager = 0x18;
inline constexpr size_t CapturedManager = 0x50;
inline constexpr size_t ItemType = 8, VTable = 0, ObserverContext = 8, TranslationMap = 8;
inline constexpr size_t InitSlot = 4, ApplyComboSlot = 7;
}

namespace Temporal::Layout {
inline constexpr size_t ViewStages = 0x20;
inline constexpr size_t ViewStageCount = 0x2c;
inline constexpr size_t Enabled = 0x18;
inline constexpr size_t StageSteps = 0x2150;
inline constexpr size_t StageStepCount = 0x215c;
inline constexpr size_t ViewFrame = 0x2050;
inline constexpr size_t ViewCamera = 0x21d8;
inline constexpr size_t ViewSize = 0x2180;
inline constexpr size_t CameraUnjittered = 0xa;
inline constexpr size_t SettingsQuality = 0x98;
// Menu::SetQuality resets it to 0.8 when the quality changes.
inline constexpr size_t SettingsSharpness = 0x9c;
// Video options, live: the refresh rate (int32 numerator, denominator), VSync
// (+0x28) with triple buffering (+0x29), and the frame cap's toggle (byte) and
// frames per second (uint16).
inline constexpr size_t SettingsRefreshNumerator = 0x18, SettingsRefreshDenominator = 0x1c;
inline constexpr size_t SettingsVSync = 0x28;
inline constexpr size_t SettingsFrameCapEnabled = 0x5b, SettingsFrameCap = 0x5c;
inline constexpr size_t ClassifierMethodSlot = 0x10;
inline constexpr size_t VTable = 0, FrameIndex = 8, FrameIndexOffset = 12;
inline constexpr size_t JitterIslandStride = 64;
}

// Power Mode (src/features/power-mode/) replaces how BG3's job system queues
// and waits, and keeps its threads and objects.
namespace PowerMode::Layout {
// ls::WorkerThreadJob: the batch it belongs to, and its run method's slot.
inline constexpr size_t JobBatch = 0x8, JobRunSlot = 2;
// ls::WorkerThreadBatch: unfinished jobs (int32) and state (u32), the
// completion event, flags (4: keeps no list of finished jobs) and priority.
inline constexpr size_t BatchEvent = 0x8, BatchFlags = 0x4a0, BatchPriority = 0x4a4;
inline constexpr uint8_t BatchKeepsNoList = 4;
// ls::WorkerThreadWorker: the stop flag (u8), the event Terminate opens after
// setting it, and the id (its sign bit set for the Low group).
inline constexpr size_t WorkerStop = 0xc, WorkerEvent = 0x38, WorkerID = 0x48;
// ls::ThreadEvent: a semaphore, then flags (1 open, 2 closes itself after a wait).
inline constexpr size_t EventFlags = 0x8;
inline constexpr uint8_t EventOpen = 1, EventClosesItself = 2;
// GameClock: a word CapFrame clears, its start (mach ticks) and whether that is
// set, the period, and in microseconds the time CapFrame took and its overrun.
inline constexpr size_t ClockCleared = 0x0, ClockStart = 0x8, ClockStarted = 0x10, ClockPeriod = 0x18,
    ClockElapsed = 0x20, ClockOverrun = 0x28;
// Workers in a group: BG3 makes 1 to 6 and has room for 16.
inline constexpr int WorkersPerGroup = 16;
}

// rf::metal::MetalRenderer: an os_unfair_lock guarding the bump offset into the
// frame's uniform buffer (BufferBytes each, four in a ring; with unified memory
// the GPU reads it directly). SetupEngineParameters reaches the renderer at
// SetupRenderer past the object it loads.
namespace UniformSlices::Layout {
inline constexpr size_t Lock = 0x8, Offset = 0x2090, SetupRenderer = 0x1f0;
inline constexpr uint64_t BufferBytes = 0x1500000;
}

// Reserved half-open ranges relative to HeaderPadding. Validate every island
// against its own zero bytes before patching, in addition to these overlap checks.
struct Island { size_t offset, bytes; };
namespace Islands {
inline constexpr Island Temporal{0x000, 3 * 64};
inline constexpr Island Lua{0x700, 32};
inline constexpr Island UniformSlices{0xa00, 64};
inline constexpr Island RenderScale{0xa40, 8};
inline constexpr Island SSAOBlur{0xac0, 24};
inline constexpr Island CustomPipelineBundles{0xad8, 2 * 24};
inline constexpr Island ImprovedDisplay{0xb08, 2 * 24};
inline constexpr Island ScriptFixes{0xb38, 2 * 24};
inline constexpr Island CASRendering{0xb68, 24};
inline constexpr Island LuaGarbageCollection{0xb80, 24};
inline constexpr Island LargerTextureCache{0xb98, 24};
inline constexpr Island ReduceDialogPopIn{0xbb0, 3 * 24};
inline constexpr Island NotchArea{0xbf8, 2 * 24};
inline constexpr Island ComboSelection{0xc28, 24};
inline constexpr Island AspectRatios{0xc40, 24};
inline constexpr Island All[] = {Temporal, Lua, UniformSlices, RenderScale, SSAOBlur, CustomPipelineBundles, ImprovedDisplay, ScriptFixes, CASRendering, LuaGarbageCollection, LargerTextureCache, ReduceDialogPopIn, NotchArea, ComboSelection, AspectRatios};
constexpr bool valid(const Island *ranges, size_t count) {
    for (size_t i=0; i<count; ++i) {
        const Island current = ranges[i];
        if (!current.bytes || current.offset % 4 || current.bytes % 4 ||
            current.offset > 0x4000 || current.bytes > 0x4000 - current.offset) return false;
        for (size_t j=0; j<i; ++j)
            if (current.offset < ranges[j].offset + ranges[j].bytes && ranges[j].offset < current.offset + current.bytes) return false;
    }
    return true;
}
static_assert(valid(All,sizeof(All)/sizeof(All[0])), "Native branch-island reservations must be aligned, disjoint, and within header padding");
}

// One supported build's values: where BG3's code and data are, and the
// original instructions and data each installer checks before patching.
// builds/<version>.h fills one with Set, which rejects a list of the wrong
// length at compile time.
struct Build {
    const char *Version, *SHA256, *ARM64UUID;
    // The executable's load-command bytes: the header padding (and the
    // islands in it) follows them.
    uint32_t HeaderCommandBytes;
    struct MenuSites {
        uintptr_t ResolveText, SetQuality, RefreshQuality, PublishSettings, TranslationRepository, MakeHandle,
            AddTranslatedString, MakeText, DestroyHandle, DestroyText, AppendComboValue, AddTickBox;
        // OptionManagerBase::AddComboBoxOption(id, name, description): returns the
        // combo, filled with ComboBoxManager::AddComboItem (AppendComboValue).
        uintptr_t AddCombo;
        // OptionManagerBase::AddSliderOption(id, name, description, value, min, max,
        // bool): Max Frame Rate (id 0x54) passes 10, 240 and true.
        uintptr_t AddSlider;
        // VideoOptionsManager's vtable, and its InitOptions and ApplyComboBox.
        uintptr_t Callbacks, Init, ApplyCombo;
        // GameOptionsManager's (the Gameplay tab): its vtable and InitOptions. Its
        // ApplyComboBox ignores ids it does not know.
        uintptr_t GameplayCallbacks, GameplayInit;
        // gui::VMComboBoxSetting::SetFromUISelectedItem(item): what a drop-down sends
        // when its selection changes. `mov x3, x1`.
        uintptr_t SelectFromUI;
        uint32_t SelectFromUIFirst;
        // ecl::VideoOptionsManager::AddAspectRatioOptions(this, combo, display): fills
        // the Aspect Ratio combo, `sub sp, sp, #0x110`; and ComboBoxManager::
        // AddComboItem<int>(value, STDString const &), which it adds each ratio with.
        uintptr_t AddAspectRatios;
        uint32_t AddAspectRatiosFirst;
        uintptr_t AddComboText;
    } Menu;
    struct TemporalSites {
        uintptr_t PostProcessStageVTable, FSRStepVTable, Settings;
        // The jitter sampling loads (`ldr q<n>, [x9, #0x...]`) and their words.
        uintptr_t ProjectionLoad, CameraLoad, VelocityLoad;
        uint32_t ProjectionLoadOriginal, CameraLoadOriginal, VelocityLoadOriginal;
        uintptr_t PostProcessMethod;
    } Temporal;
    struct CASRenderingSites {
        // UpdateIsRenderingInternal's second instruction, `ldr x8, [x8, #0x118]`.
        uintptr_t UpdateIsRendering;
        uint32_t UpdateIsRenderingFirst;
        // ApplyTickBox's upscaling-type `b.lo`.
        uintptr_t ApplyTickBoxTypeCheck;
        uint32_t ApplyTickBoxTypeCheckOriginal;
    } CASRendering;
    struct PowerModeSites {
        // WorkerThreadScheduler::ScheduleJob(job, priority), StealJob(priority,
        // job&), WaitForEventAndDoWork(event, priority, timeout) and
        // FinishCompletedJobs(batch); WorkerThreadBatch::WaitForCompletion(bool)
        // and NotifyJobCompletion(job); ThreadEvent::OpenDoor();
        // GameClock::CapFrame(used us).
        uintptr_t ScheduleJob, StealJob, WaitForCompletion, WaitForEvent, OpenDoor, CapFrame;
        uintptr_t NotifyJobCompletion, FinishCompletedJobs;
        // WorkerThreadWorker::DoWork (x19 is the worker): its loop, later code
        // only that loop reaches, and what follows the loop once stopped.
        uintptr_t WorkerLoop, WorkerSpare, WorkerFinish;
        uint32_t ScheduleJobOriginal[4], StealJobOriginal[4], WaitForCompletionOriginal[4], WaitForEventOriginal[4],
            OpenDoorOriginal[4], CapFrameOriginal[4], WorkerLoopOriginal[6], WorkerSpareOriginal[6];
        // The first instruction of each function called or branched to.
        uint32_t NotifyJobCompletionFirst, FinishCompletedJobsFirst, WorkerFinishFirst;
    } PowerMode;
    struct UniformSlicesSites {
        // The uniform allocator inlined in AppliedMaterial::BindMaterialParameters
        // (14 instructions, then `b BindResume`) and RenderableObject::
        // SetupEngineParameters (13, falling through to SetupResume), and
        // MetalRenderer::BeginFrame's reset of the offset (`str q0, [x20,
        // #0x2090]`).
        uintptr_t BindAlloc, BindResume, SetupAlloc, SetupResume, FrameReset;
        uint32_t BindOriginal[14], SetupOriginal[13], FrameResetOriginal;
    } UniformSlices;
    struct LuaSites {
        // `bl _longjmp` in luaD_throw, after `add x0, x8, #0x8; mov w1, #0x1`,
        // and `bl _setjmp` in luaD_rawrunprotected, after `add x0, x8, #0x8`.
        uintptr_t LongjmpCall, SetjmpCall;
        uint32_t LongjmpBefore[2], LongjmpInstruction, SetjmpBefore, SetjmpInstruction;
        uintptr_t Collect; // lua_gc
        uint32_t CollectFirst;
    } Lua;
    struct ScriptFixesSites {
        // Lua 5.3's lua_load, through which Khonsu compiles every Thoth and
        // Anubis script, and ls::FileReader::FileReader(Path const&, EType,
        // EnumFlags) (C1; returns this), through which
        // (anonymous)::LoadModifiersFromDisk reads AI archetypes: their first
        // instructions.
        uintptr_t LuaLoad;
        uint32_t LuaLoadFirst;
        uintptr_t FileReaderInit;
        uint32_t FileReaderInitFirst;
    } ScriptFixes;
    // Animation optimizations (src/features/animation-optimizations/): the Granny
    // 3D runtime, linked unoptimized. Multiply4x3Slot and Multiply4x3TransposeSlot
    // are the writable granny::ColumnMatrixMultiply4x3Impl and
    // ColumnMatrixMultiply4x3TransposeImpl pointers, initially the _Generic
    // functions; the others are functions whose first four instructions are
    // replaced by a jump through x16 (no branch targets them).
    struct AnimationSites {
        uintptr_t Multiply4x3Slot, Multiply4x3Generic, Multiply4x3TransposeSlot, Multiply4x3TransposeGeneric;
        uintptr_t FullWorldPoseSlot, FullWorldPoseGeneric, CompositeTransposeSlot, CompositeTransposeGeneric;
        uintptr_t MatrixEqualsQuaternion3x3, CurveExtractKnotValuesD4nK16uC15u, FindKnotU8, FindKnotU16, FindKnotU32;
        uintptr_t Normalize4, NormalizeWithTest4, QuadraticCoefficients, SampleBSpline2x4n, SampleBSpline2x3;
        uintptr_t MatrixMultiply3x3, BuildCompositeTransform4x4, BuildIndexedCompositeBufferTransposed;
        uintptr_t CurveExtractKnotValuesD4nK8uC7u, CurveExtractKnotValuesD3K8uC8u;
        uint32_t MatrixEqualsQuaternion3x3Entry[4], CurveExtractEntry[4], FindKnotEntry[4], Normalize4Entry[4];
        uint32_t NormalizeWithTest4Entry[4], QuadraticCoefficientsEntry[4];
        // SampleBSpline2x4n and SampleBSpline2x3.
        uint32_t SampleBSplineEntry[4];
        uint32_t MatrixMultiply3x3Entry[4], BuildCompositeTransform4x4Entry[4];
        // BuildIndexedCompositeBufferTransposed and CurveExtractKnotValuesD3K8uC8u.
        uint32_t Frame0x80Entry[4];
        // CurveExtractKnotValuesD4nK8uC7u, as D4nK16uC15u.
        uint32_t CurveD4nK8uC7uEntry[4];
        // granny's quaternion ScaleOffsetTable, which the D4n curve decoders read,
        // and the identity float table (0..255) they convert values through.
        uintptr_t ScaleOffsetTable, IdentityTable;
    } Animation;
    struct ImprovedDrawDistanceSites {
        // GlobalSwitches::Reset's 16-byte constant and its `mov w9, #0x42480000`.
        uintptr_t ResetConstant;
        uint32_t ResetConstantOriginal[4];
        uintptr_t ResetDistanceMove;
        uint32_t ResetDistanceMoveOriginal;
    } ImprovedDrawDistance;
    struct TextureCacheSites {
        // GetOrCreateGpuCache's `ldr w3, [x19, #0xdf0]` (the size) and the six
        // instructions up to `mov w2, #4`, which set every register the call
        // to SuggestGpuCacheCreationParameters reads.
        uintptr_t SizeLoad;
        uint32_t SizeLoadOriginal[7];
    } TextureCache;
    struct TextureStreamingSites {
        // Granite's ContextImplementation::Initialize: `mov w9, #0x40`, the tiles
        // decoded at once when the game gives no number, and its store.
        uintptr_t DecodeSlots;
        uint32_t DecodeSlotsOriginal[2];
    } TextureStreaming;
    struct ReduceDialogPopInSites {
        // (anonymous)::UpdateCharacterVisual, called by CharacterManager::Update,
        // and vt::GraniteManager::UpdateSystem, called through the vtable by a job,
        // or else by EndFrame, and ls::TextureCache::CalculateTextureLOD, called by
        // ls::TextureCullStage; all hooked at entry.
        uintptr_t UpdateVisual, UpdateSystem, TextureLevel;
        uint32_t UpdateVisualFirst, UpdateSystemFirst, TextureLevelFirst;
        // eoc::party::LEGACY_IsInParty, ecl::Character::GetTransform,
        // ls::SRWKernelLock's ReadLock and ReadUnlock, ls::gst::Get, and Granite's
        // CriticalSection::Enter and Leave, IsTileResident and MakeTileResident.
        uintptr_t IsInParty, GetTransform, ReadLock, ReadUnlock, GetString, Enter, Leave, IsTileResident, MakeTileResident;
        // ls::ResourceManager::m_ptr, the thread-local bank's descriptor, and the
        // graphics settings' pointer.
        uintptr_t ResourceManager, ResourceBank, Settings;
        // The nine functions called, with their first instruction.
        struct { uintptr_t address; uint32_t first; } Functions[9];
    } ReduceDialogPopIn;
    struct SSAOBlurSites {
        uintptr_t Bind;
        uint32_t BindOriginal[13];
    } SSAOBlur;
    struct RenderScaleSites {
        uintptr_t Table;
        float TableOriginal[4];
        // Resize (b.gt, b.hi), InitAPI (b.gt, b.hi), the FSR kernel (b.hi).
        RenderScale::Compare Compares[5];
        // Resize, InitAPI, the FSR kernel.
        RenderScale::Load Loads[3];
        uint32_t AddTable; // add x9, x9, #table offset
    } RenderScale;
    struct CustomRenderStagesSites {
        uintptr_t AppInitSlot;    // vtable for App + 0x10 + 0x2c0
        uintptr_t AppAddSpanSlot; // + 0x2c8
        uintptr_t AppInit;        // App::InitFrameStages(view)
        uintptr_t AddSpan;        // BaseApp::InitFrameStages(view, Span)
        uintptr_t FullScreenPack, ShadowPack, FirstPack, EarlyVtResolvePack, SecondPack, ThirdPack, AdditionalPack;
        // CascadedShadowMaskStage's Load, Unload and StartRecording (RenderStage's);
        // DeferredBufferStage's Load, Unload, Submit and StartRecording.
        CustomRenderStages::StageMethodSlot StageMethods[7];
    } CustomRenderStages;
    struct CustomPipelineBundlesSites {
        // ls::Path::Path<STDString, _StringView>(root, prefix, name) and
        // ls::Path::~Path(); rf::details::RendererBase::s_DefaultShaderPath and
        // (anonymous namespace)::s_Data.
        uintptr_t MakePath, DestroyPath, DefaultShaderPath, RendererData;
        // rf::DataLoader::CreateShader(Path const&): reads a .bshd and has the device
        // make a program, uncached. ShaderManager::GetShader calls it for each path
        // it hasn't cached (the path's string is its cache key).
        uintptr_t CreateShader;
        uint32_t CreateShaderFirst;
        // rf::metal::GPUDevice::CreateDepthState(device, bool depth, bool write,
        // compare (MTLCompareFunction's values), bool stencil, u8 readMask, u8
        // writeMask, StencilOpDesc front, StencilOpDesc back).
        uintptr_t CreateDepthState;
        uint32_t CreateDepthStateFirst;
        // rf::metal::GPUDevice::CreateBlendState(device, srcRGB, dstRGB, rgbOp,
        // writeMask, srcAlpha, dstAlpha, alphaOp): stores the seven bytes in that
        // order at the entry's +0x00; both bools of the symbol are gone. Blending is
        // off for the invalid handle and on for any other.
        uintptr_t CreateBlendState;
        uint32_t CreateBlendStateFirst;
        // rf::metal::GPUDevice::CreateRasterizerState(cull, fill, scissor, depthBias,
        // depthClip): no device; mallocs 16 bytes: cull, fill, 0, scissor, depth
        // bias, depth clip, then the invalid handle at +0x08. Never freed.
        uintptr_t CreateRasterizerState;
        uint32_t CreateRasterizerStateFirst;
    } CustomPipelineBundles;
    struct ImprovedDisplaySites {
        // ampas::init_TsParams(TsParams *out, int hdr, float minNits, float mid,
        // float maxNits, float, float): the ACES SSTS tone scale. The symbol's
        // (float x5, int) is the source; the code takes `out` in x0 and `hdr` in w1.
        uintptr_t InitTsParams;
        uint32_t InitTsParamsFirst;
        // ls::GameRenderView::Update(this, GameTime const&), each frame: when its
        // state-changed flag is set it clears it and calls every stage's
        // OnStateChanged (rf::StageGroup::OnStateChanged). PostProcessStep_ComputeLUTs's
        // reads the HDR settings, builds TsParams (HDR: init_TsParams(minNits, 20,
        // maxNits, 150, HDRGamma, 1)) and rebuilds the display LUT when they changed.
        uintptr_t RenderViewUpdate;
        uint32_t RenderViewUpdateFirst;
        // Noesis::MakePtr<gui::DCHDRCalibration, ...>, the HDR calibration's
        // constructor: `mov w8, #1` before `str w8, [x19, #0x8c8]`, its first Phase.
        // OnChangePhase steps it 1 (peak luminance), 2 (paper white and contrast),
        // 3 (done); DoInit and OnChangePhase select phase 1's pattern with
        // GraphicSettings+0x8d and phase 2's with +0x8c.
        uintptr_t CalibrationFirstPhase;
        uint32_t CalibrationFirstPhaseOriginal; // mov w8, #1
    } ImprovedDisplay;
    // Entry hooks on BG3's UI manager render and Noesis's view update, and the
    // Noesis calls that move the UI behind the notch below it.
    struct NotchAreaSites {
        // ui::NoesisUIManager::Render(this), each frame on the render thread: renders
        // the view at Layout::ManagerView. `sub sp, sp, #0x40`.
        uintptr_t ManagerRender;
        uint32_t ManagerRenderFirst;
        // Noesis::View::Update(this, double time), each frame for every view on the
        // thread that may change its tree; it lays the tree out. `sub sp, sp, #0x80`.
        uintptr_t ViewUpdate;
        uint32_t ViewUpdateFirst;
        // Noesis::FrameworkElement::GetName, GetActualHeight, GetMargin, SetMargin,
        // and Noesis::VisualTreeHelper::GetChildrenCount and GetChild.
        uintptr_t GetName, GetActualHeight, GetMargin, SetMargin, GetChildrenCount, GetChild;
    } NotchArea;
    struct Metal4RendererSites {
        // Code of Granite's Metal back end that the renderer's stand-in queue relies
        // on, with the FNV-1a of its bytes: MTLDevice::CreateOrGetCommandBuffer and
        // SubmitCommandBuffer (the queue at +0x10, the buffer at +0x18, unretained);
        // CreateTextureInternal ([queue commandBuffer], blitCommandEncoder);
        // Initialize (the new queue goes to +0x10); MtlRingBufferUploader::Reserve
        // (SubmitCommandBuffer, then waitUntilCompleted on the old buffer).
        struct Code {
            uintptr_t address;
            size_t words;
            uint64_t hash;
        } Granite[4];
    } Metal4Renderer;
    struct ShadowsSites {
        uintptr_t GetTextureSRV, SetTextureSafe;
        // ls::ShadowCullStage's vtable entry for its job's kernel, and that
        // kernel; EntityWorld::GetComponent<CameraComponent const>;
        // ls::SRWKernelLock's ReadLock and ReadUnlock.
        uintptr_t CullJobSlot, CullJob, GetCamera, ReadLock, ReadUnlock;
        // GetComponent for FadingView0Component and FadingView1Component, and for
        // CullTriggerPlanesComponent, all const.
        uintptr_t GetFade[2], GetCullTrigger;
        // The functions called, with their first instruction.
        struct { uintptr_t address; uint32_t first; } CullingFunctions[7];
    } Shadows;
};

// Copies a list into a fixed array; a list of another length is a compile-time
// error in a constexpr build.
template <class T> struct Same { using type = T; };
template <class T, size_t N> constexpr void Set(T (&out)[N], std::initializer_list<typename Same<T>::type> in) {
    if (in.size() != N) throw "Set: wrong number of values";
    size_t i = 0;
    for (const T &value : in) out[i++] = value;
}
}

#include "common/native/builds/4.1.1.7854485.h"
#include "common/native/builds/4.1.1.7631656.h"

namespace BG3MFXBuild {
// Every supported build, in BG3MFX_SUPPORTED_BUILDS's order.
inline constexpr const Build *Builds[] = {&Steam_4_1_1_7854485, &Steam_4_1_1_7631656};
inline constexpr size_t BuildCount = sizeof Builds / sizeof Builds[0];

namespace Detail {
constexpr bool same(const char *a, const char *b) {
    while (*a && *a == *b) ++a, ++b;
    return *a == *b;
}
struct Identity { const char *version, *sha256, *uuid; };
#define BG3MFX_BUILD_IDENTITY(version, sha256, uuid) Identity{version, sha256, uuid},
inline constexpr Identity Identities[] = {BG3MFX_SUPPORTED_BUILDS(BG3MFX_BUILD_IDENTITY)};
#undef BG3MFX_BUILD_IDENTITY
constexpr bool matchesList() {
    if (sizeof Identities / sizeof Identities[0] != BuildCount) return false;
    for (size_t i = 0; i < BuildCount; ++i)
        if (!same(Builds[i]->Version, Identities[i].version) || !same(Builds[i]->SHA256, Identities[i].sha256) ||
            !same(Builds[i]->ARM64UUID, Identities[i].uuid))
            return false;
    return true;
}
static_assert(matchesList(), "Builds must match BG3MFX_SUPPORTED_BUILDS, in order");
inline const Build *active = nullptr;
}

inline constexpr const char *SupportedVersions = BG3MFX_SUPPORTED_VERSIONS;
// The build whose ARM64 UUID is `uuid` (as text, any case), or null.
inline const Build *Find(const char *uuid) {
    for (const Build *build : Builds)
        if (strcasecmp(build->ARM64UUID, uuid) == 0) return build;
    return nullptr;
}
// Root selects the running executable's build before any feature installs.
inline void Select(const Build *build) { Detail::active = build; }
// The selected build. Native code runs only after Select; reaching this
// without one is a bug, so it stops rather than patch with no build.
inline const Build &Active() {
    if (!Detail::active) __builtin_trap();
    return *Detail::active;
}
}
#endif
