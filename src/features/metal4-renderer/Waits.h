// Waits.h : generated from what each of BG3's stages declares, records and samples, read out of its executable (README.md). For each
// command list, the lists that run earlier in the frame and that it waits for. draws: its compute waits for their drawing. computes: its drawing
// waits for their compute and copies. vertex: the same, but its vertex work reads the result. same: lists of the same view, whose
// resources share memory only one after the other. other: more lists that count when they belong to another view of the frame.
// Drawing after drawing and compute after compute are always in order, and need no row. everything: waits for every list.
// unknown: and every list waits for it.
struct WaitRow {
    const char *name;
    struct {
        const char *draws[48], *computes[48], *vertex[48];
    } same, other;
    bool vertexAfterDraws, vertexAfterCompute, vertexOwn, everything, unknown;
};
constexpr WaitRow waitRows[] = {
    {"shadow 0",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"shadow 1",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"shadow 2",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"shadow 3a",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"shadow 3b",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"shadow 3c",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"shadow 3d",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"shadow 3e",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"vista",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc
    {"shadow setup", {{}, {}, {}}, {{}, {}, {}}, false, false, false, false, false}, // Uses nothing that another list writes
    {"shadow after",
     {{"shadow 0", "shadow 1", "shadow 2", "shadow 3a", "shadow 3b", "shadow 3c", "shadow 3d", "shadow 3e", "vista",
       "shadow mask", "lighting", "alpha", "local light shadows", "extra shadows"},
      {},
      {}},
     {{"SSAO"}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458, ShadowDepth 0x105d44dfc and 1 more; other view, its compute after drawing: cascade readback copy R16
             // in the memory of SSAO temp RGB10A2 0x105d44eb8
    {"prepass",
     {{}, {"surface mesh", "clouds", "SSR", "lighting", "alpha", "region room", "post-process", "vt resolve"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: received normal, RG16F 0x105dd60e4, DepthBuffer 0x105dd5c54, GBuffer1 0x105dd5d74 and 1
             // more
    {"G-buffer",
     {{}, {"surface mesh", "clouds", "SSR", "lighting", "alpha", "region room", "post-process", "vt resolve"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: received normal, RG16F 0x105dd60e4, DepthBuffer 0x105dd5c54, GBuffer1 0x105dd5d74 and 1
             // more
    {"surface mesh",
     {{"prepass", "G-buffer", "decal", "surface emissive"}, {}, {}},
     {{"velocity", "SSAO", "alpha"}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: received normal, RG16F 0x103200348, surface TilesBuffer, used as index buffer
             // 0x1031ffcd4; other view, its compute after drawing: received normal, RG16F in the memory of TAAVelocity
             // 0x103200348, received normal, RG16F in the memory of SSAO temp RGB10A2 0x103200348, LinearDepth in the memory of
             // Alpha R32F, read by DOF 0x103200388
    {"decal",
     {{}, {"clouds", "SSR", "lighting", "alpha", "region room", "post-process"}, {"surface mesh"}},
     {{}, {"vt resolve"}, {}},
     false,
     true,
     false,
     false,
     false}, // its drawing after compute: DepthBuffer 0x105dcf1dc, GBuffer1 0x105dcf23c; its vertex work after compute: surface
             // TilesBuffer, used as index buffer 0x1031ee280; other view, its drawing after compute: GBuffer1 in the memory of
             // FeedbackBuffer 0x105dcf23c
    {"sky",
     {{}, {"clouds", "SSR", "alpha", "region room", "post-process"}, {}},
     {{}, {"lighting"}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: DepthBuffer 0x106151390; other view, its drawing after compute: DepthBuffer in the
             // memory of SSAO result 0x106151390
    {"clouds",
     {{"prepass", "G-buffer", "decal", "sky", "clouds", "emissive", "surface emissive", "decal emissive", "velocity",
       "lighting combine", "alpha", "outline", "region room", "post-process", "unlit"},
      {"clouds", "SSR", "alpha", "region room", "post-process"},
      {}},
     {{"SSAO", "lighting", "debug world", "game UI"}, {"lighting"}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: DepthBuffer 0x10629df30; its drawing after compute: DepthBuffer 0x10629df30; other
             // view, its compute after drawing: DepthBuffer in the memory of SSAO temp RGB10A2 0x10629df30, HDR1 in the memory of
             // HDR2 0x10629ddec, DepthBuffer in the memory of FullResDepthBuffer 0x10629df30 and 1 more; other view, its drawing
             // after compute: DepthBuffer in the memory of SSAO result 0x10629df30
    {"emissive",
     {{}, {"clouds", "SSR", "alpha", "region room", "post-process"}, {}},
     {{}, {"lighting"}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: DepthBuffer 0x105df661c; other view, its drawing after compute: DepthBuffer in the
             // memory of SSAO result 0x105df661c
    {"surface emissive",
     {{}, {"clouds", "SSR", "alpha", "region room", "post-process"}, {"surface mesh"}},
     {{}, {"lighting"}, {}},
     false,
     true,
     false,
     false,
     false}, // its drawing after compute: DepthBuffer 0x1031f1ba8; its vertex work after compute: surface TilesBuffer, used as
             // index buffer 0x1031f214c; other view, its drawing after compute: DepthBuffer in the memory of SSAO result
             // 0x1031f1ba8
    {"decal emissive",
     {{}, {"clouds", "SSR", "alpha", "region room", "post-process"}, {}},
     {{}, {"lighting"}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: DepthBuffer 0x105df5828; other view, its drawing after compute: DepthBuffer in the
             // memory of SSAO result 0x105df5828
    {"velocity",
     {{}, {"surface mesh", "clouds", "SSR", "alpha", "region room", "post-process"}, {}},
     {{}, {"lighting"}, {}},
     false,
     true,
     false,
     false,
     false}, // its drawing after compute: TAAVelocity in the memory of received normal, RG16F 0x1062529c0, DepthBuffer
             // 0x106252a38; other view, its drawing after compute: DepthBuffer in the memory of SSAO result 0x106252a38; reads
             // the skinned vertices of the frame before (slot 17, 0x105f9065c)
    {"SSAO",
     {{}, {"shadow after", "surface mesh", "clouds", "lighting", "alpha", "vt resolve"}, {}},
     {{}, {"SSR", "region room", "post-process", "extra shadows"}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: SSAO half R16F in the memory of ShadowDepth 0x106103164, SSAO result in the memory of
             // received normal, RG16F 0x106103370, SSAO result in the memory of HDR1 0x106103370 and 2 more; other view, its
             // drawing after compute: SSAO half R16F in the memory of SSR_DDepth 0x106103164, SSAO result in the memory of
             // DepthBuffer 0x106103370, SSAO half R16F in the memory of GBuffer0 0x106103164 and 1 more
    {"SSR",
     {{"prepass", "G-buffer", "decal", "sky", "clouds", "emissive", "surface emissive", "decal emissive", "velocity", "SSAO",
       "lighting combine", "alpha", "outline", "region room", "post-process", "unlit"},
      {},
      {}},
     {{"shadow mask", "lighting", "debug world", "game UI"}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: DepthBuffer 0x10610f028, DepthBuffer in the memory of SSAO temp RGB10A2 0x10610f028;
             // other view, its compute after drawing: SSR_DDepth in the memory of LinearDepth 0x10610ebd4, 0x5ef9053c in the
             // memory of ClusteredTiles 0x106110008, DepthBuffer in the memory of FullResDepthBuffer 0x10610f028 and 1 more
    {"shadow mask",
     {{}, {"shadow after", "lighting", "alpha", "extra shadows"}, {}},
     {{}, {"SSR", "post-process", "vt resolve"}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: vista detail depth 1 or vista detail depth 0 0x105d47954, ShadowMask 0x105d477b0; other
             // view, its drawing after compute: LinearDepth in the memory of SSR_DDepth 0x105d47828, ShadowMask in the memory of
             // tile classification/FSR+CAS mask, 1/8 res R8 0x105d477b0, GBuffer2 in the memory of VT feedback resolved
             // 0x105d47858
    {"lighting",
     {{"shadow 0",
       "shadow 1",
       "shadow 2",
       "shadow 3a",
       "shadow 3b",
       "shadow 3c",
       "shadow 3d",
       "shadow 3e",
       "vista",
       "prepass",
       "G-buffer",
       "decal",
       "sky",
       "clouds",
       "emissive",
       "surface emissive",
       "decal emissive",
       "velocity",
       "SSAO",
       "shadow mask",
       "lighting",
       "lighting combine",
       "alpha",
       "region room",
       "post-process",
       "local light shadows",
       "extra shadows"},
      {"shadow after", "clouds", "SSR", "lighting", "region room", "post-process", "vt resolve", "light clusters",
       "extra shadows"},
      {}},
     {{"outline", "debug world", "unlit", "game UI"}, {"alpha"}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: vista detail depth 1 or vista detail depth 0 0x105ffb164, GBuffer1 0x1060022d8,
             // SSR_Result in the memory of HDR1 0x106003470 and 7 more; its drawing after compute: vista detail depth 1 or vista
             // detail depth 0 0x105ffb164, HDR2 in the memory of HDR1 0x10600201c, ClusteredTiles in the memory of 0xdb0f4677
             // 0x106002418 and 5 more; other view, its compute after drawing: GBuffer1 in the memory of 0x5ae0f2df 0x1060022d8,
             // SSAO result in the memory of LDR 0x106002aa4, GBuffer1 in the memory of UIBackBuffer 0x1060022d8; other view, its
             // drawing after compute: GBuffer1 in the memory of Alpha RGBA8 0x1060022d8
    {"lighting combine",
     {{}, {"clouds", "SSR", "lighting", "alpha", "region room", "post-process"}, {}},
     {{}, {"vt resolve"}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: DepthBuffer 0x10600d0bc, HDR2 0x10600b9f4; other view, its drawing after compute:
             // GBuffer1 in the memory of VT feedback resolved 0x10600ddf4
    {"alpha",
     {{"shadow 0",
       "shadow 1",
       "shadow 2",
       "shadow 3a",
       "shadow 3b",
       "shadow 3c",
       "shadow 3d",
       "shadow 3e",
       "vista",
       "prepass",
       "G-buffer",
       "decal",
       "sky",
       "clouds",
       "emissive",
       "surface emissive",
       "decal emissive",
       "velocity",
       "SSAO",
       "shadow mask",
       "lighting",
       "lighting combine",
       "alpha",
       "outline",
       "region room",
       "post-process",
       "unlit",
       "local light shadows",
       "extra shadows"},
      {"shadow after", "surface mesh", "clouds", "SSR", "lighting", "alpha", "region room", "post-process", "vt resolve",
       "light clusters", "extra shadows"},
      {}},
     {{"debug world", "game UI", "combine UI"}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: ShadowDepth 0x105c8bc04, DepthBuffer 0x105c8a2f4, SSAO result 0x105c8bb18 and 3 more;
             // its drawing after compute: ShadowDepth 0x105c8bc04, Alpha R32F, read by DOF in the memory of LinearDepth
             // 0x105c8a390, DepthBuffer 0x105c8a2f4 and 3 more; other view, its compute after drawing: DepthBuffer in the memory
             // of FullResDepthBuffer 0x105c8a2f4, DepthBuffer in the memory of Noesis depth 0x105c8a2f4, Alpha RGBA8 in the
             // memory of UIBackBuffer 0x105c8a43c
    {"outline",
     {{}, {"clouds", "SSR", "lighting", "alpha", "region room", "post-process", "vt resolve"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: DepthBuffer 0x1030a5d18, DepthBuffer in the memory of SSAO result 0x1030a5d18,
             // 0x5ae0f2df in the memory of FeedbackBuffer 0x1030a5ca4
    {"region room",
     {{"prepass", "G-buffer", "decal", "sky", "clouds", "emissive", "surface emissive", "decal emissive", "velocity", "SSAO",
       "lighting", "lighting combine", "alpha", "outline", "region room", "post-process", "unlit"},
      {"clouds", "SSR", "lighting", "alpha", "region room", "post-process"},
      {}},
     {{"debug world", "game UI"}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: DepthBuffer 0x1031094d8, DepthBuffer in the memory of SSAO temp RGB10A2 0x1031094d8,
             // HDR2 0x103109510; its drawing after compute: DepthBuffer 0x1031094d8, HDR2 0x103109510; other view, its compute
             // after drawing: DepthBuffer in the memory of FullResDepthBuffer 0x1031094d8, DepthBuffer in the memory of Noesis
             // depth 0x1031094d8
    {"debug world",
     {{}, {"clouds", "SSR", "lighting", "alpha", "region room", "post-process"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: FullResDepthBuffer in the memory of DepthBuffer 0x105dccb08, FullResDepthBuffer in the
             // memory of SSAO result 0x105dccb08, LDR 0x105dcca60
    {"post-process",
     {{"prepass",        "G-buffer",    "decal",       "sky",          "clouds",   "emissive",         "surface emissive",
       "decal emissive", "velocity",    "SSAO",        "shadow mask",  "lighting", "lighting combine", "alpha",
       "outline",        "region room", "debug world", "post-process", "unlit",    "combine UI"},
      {"clouds", "SSR", "lighting", "alpha", "region room", "post-process", "vt resolve"},
      {}},
     {{"game UI"}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: DepthBuffer 0x1060b62c8, InjectTexture in the memory of SSAO temp RGB10A2 0x1060ba488,
             // OutlineTemp in the memory of GBuffer2 0x1030fba34 and 3 more; its drawing after compute: DepthBuffer 0x1060b62c8,
             // tile classification/FSR+CAS mask, 1/8 res R8 0x106099700, 0x11666227 0x106093ec0 and 1 more; other view, its
             // compute after drawing: OutlineTemp in the memory of runtime id 0x1030fba34
    {"unlit",
     {{}, {"clouds", "SSR", "lighting", "alpha", "region room", "post-process"}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: DepthBuffer 0x10624d4f8, FullResDepthBuffer in the memory of SSAO result 0x10624d478
    {"game UI",
     {{}, {"vt resolve"}, {}},
     {{}, {"clouds", "SSR", "lighting", "alpha", "region room", "post-process"}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: FeedbackBuffer 0x105f92398; other view, its drawing after compute: Noesis depth in the
             // memory of DepthBuffer 0x1038c4e2c, Noesis depth in the memory of SSAO result 0x1038c4e2c
    {"vt resolve",
     {{"prepass", "G-buffer", "game UI"}, {}, {}},
     {{"decal", "SSAO", "shadow mask", "lighting", "lighting combine", "alpha", "outline", "post-process", "combine UI"}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: FeedbackBuffer 0x1062a1884; other view, its compute after drawing: FeedbackBuffer in
             // the memory of GBuffer1 0x1062a1884, FeedbackBuffer in the memory of SSAO temp RGB10A2 0x1062a1884, VT feedback
             // resolved in the memory of GBuffer2 0x1062a2988 and 5 more
    {"combine UI",
     {{}, {"post-process"}, {}},
     {{}, {"alpha", "vt resolve"}, {}},
     false,
     false,
     false,
     true,
     false}, // Waits for everything while MetalFX is on; its drawing after compute: LDR 0x105d98bc0; other view, its drawing
             // after compute: UIBackBuffer in the memory of Alpha RGBA8 0x105d98020, UIBackBuffer in the memory of VT feedback
             // resolved 0x105d98020
    {"skinning",
     {{"shadow 0",     "shadow 1",         "shadow 2",       "shadow 3a",
       "shadow 3b",    "shadow 3c",        "shadow 3d",      "shadow 3e",
       "vista",        "prepass",          "G-buffer",       "decal",
       "emissive",     "surface emissive", "decal emissive", "velocity",
       "alpha",        "outline",          "unlit",          "local light shadows",
       "extra shadows"},
      {},
      {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: skinned vertices (slots 16, 17 0x106259b18
    {"light clusters",
     {{"lighting", "alpha"}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // its compute after drawing: ClusterInfo 0x105d87af8
    {"shadow tiles", {{}, {}, {}}, {{}, {}, {}}, false, false, false, false, false},    // Uses nothing that another list writes
    {"effects prepare", {{}, {}, {}}, {{}, {}, {}}, false, false, false, false, false}, // Uses nothing that another list writes
    {"effects update", {{}, {}, {}}, {{}, {}, {}}, false, false, false, false, false},  // Uses nothing that another list writes
    {"local light shadows",
     {{}, {"lighting", "alpha"}, {}},
     {{}, {"shadow after", "extra shadows"}, {}},
     false,
     false,
     false,
     false,
     false}, // its drawing after compute: ShadowTileMap 0x106017030; other view, its drawing after compute: ShadowTileMap in the
             // memory of cascade readback copy R16 0x106017030
    {"extra shadows",
     {{"shadow 0", "shadow 1", "shadow 2", "shadow 3a", "shadow 3b", "shadow 3c", "shadow 3d", "shadow 3e", "vista", "SSAO",
       "shadow mask", "lighting", "alpha", "local light shadows", "extra shadows"},
      {"shadow after", "lighting", "alpha", "extra shadows"},
      {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     false}, // A view's second shadow stage, off; its compute after drawing: cascade readback copy R16 0x105d44eb8, cascade
             // readback copy R16 in the memory of SSAO temp RGB10A2 0x105d44eb8, vista detail depth 1 or vista detail depth 0
             // 0x105d3f458 and 2 more; its drawing after compute: cascade readback copy R16 0x105d44eb8, vista detail depth 1 or
             // vista detail depth 0 0x105d3f458, ShadowDepth 0x105d44dfc
    {"light cluster steps",
     {{"prepass", "G-buffer", "decal", "lighting", "post-process"}, {}, {}},
     {{"SSAO", "shadow mask", "alpha", "outline", "game UI"}, {}, {}},
     false,
     false,
     false,
     false,
     false}, // Not a list: the first dispatches of lighting, which wait for this much only; its compute after drawing: GBuffer2
             // step, tile classification/FSR+CAS mask, 1/8 res R8 step; other view, its compute after drawing: tile
             // classification/FSR+CAS mask, 1/8 res R8 in the memory of SSAO temp RGB10A2 step, tile classification/FSR+CAS mask,
             // 1/8 res R8 in the memory of ShadowMask step, tile classification/FSR+CAS mask, 1/8 res R8 in the memory of SSAO
             // result step and 2 more
    {"first view",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // The view's own list. Constant updates (0x105f7c82c, 0x102f0e180) and virtual calls that are not all followed
    {"view", {{}, {}, {}}, {{}, {}, {}}, false, false, false, true, true}, // As first view
    {"part 0",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 1",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 2",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 3",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 4",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 5",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 6",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 7",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 8",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
    {"part 9",
     {{}, {}, {}},
     {{}, {}, {}},
     false,
     false,
     false,
     true,
     true}, // A list of a lighting substage. This build records them into the stage's own list (0x1060dacdc, 0x1060dade4)
};
