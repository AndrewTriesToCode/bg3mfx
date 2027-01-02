#pragma once
// Baldur's Gate 3 4.1.1.7631656 (Steam), universal executable: its ARM64
// addresses and the original words each installer checks. See
// SupportedBuild.h for what each value is.
namespace BG3MFXBuild {
inline constexpr Build Steam_4_1_1_7631656 = [] {
    Build b{};
    b.Version = "4.1.1.7631656";
    b.SHA256 = "d81e0420d9158e6e58c55af62e8490366768d7376a92868d3bf55d05d561519b";
    b.ARM64UUID = "3B6F6492-114E-3EA2-BC64-DFDDBD361434";
    b.HeaderCommandBytes = 0x1b28;
    b.Menu.ResolveText = 0x1065465e4;
    b.Menu.SetQuality = 0x10640df94;
    b.Menu.RefreshQuality = 0x103291ef8;
    b.Menu.PublishSettings = 0x1032906c4;
    b.Menu.TranslationRepository = 0x108b26098;
    b.Menu.MakeHandle = 0x106535df4;
    b.Menu.AddTranslatedString = 0x106549388;
    b.Menu.MakeText = 0x106545cc4;
    b.Menu.DestroyHandle = 0x1064d0c60;
    b.Menu.DestroyText = 0x106545e94;
    b.Menu.AppendComboValue = 0x103294954;
    b.Menu.AddTickBox = 0x1030a39bc;
    b.Menu.AddCombo = 0x1030a3e4c;
    b.Menu.AddSlider = 0x1030a4784;
    b.Menu.Callbacks = 0x1087ac1a0;
    b.Menu.Init = 0x103288fb8;
    b.Menu.ApplyCombo = 0x103290180;
    b.Menu.GameplayCallbacks = 0x1087a1640;
    b.Menu.GameplayInit = 0x102fa3e3c;
    b.Menu.SelectFromUI = 0x102868604;
    b.Menu.SelectFromUIFirst = 0xaa0103e3;
    b.Menu.AddAspectRatios = 0x10329339c;
    b.Menu.AddAspectRatiosFirst = 0xd10443ff;
    b.Menu.AddComboText = 0x1023d6f9c;
    b.Temporal.PostProcessStageVTable = 0x10886b5a0;
    b.Temporal.FSRStepVTable = 0x10886c380;
    b.Temporal.Settings = 0x108af4118;
    b.Temporal.ProjectionLoad = 0x105f8bdc8;
    b.Temporal.CameraLoad = 0x105f8af84;
    b.Temporal.VelocityLoad = 0x106253924;
    b.Temporal.ProjectionLoadOriginal = 0xfc685923;
    b.Temporal.CameraLoadOriginal = 0xfc685921;
    b.Temporal.VelocityLoadOriginal = 0xfc685920;
    b.Temporal.PostProcessMethod = 0x10608f590;
    b.CASRendering.UpdateIsRendering = 0x10609962c;
    b.CASRendering.UpdateIsRenderingFirst = 0xf9408d08;
    b.CASRendering.ApplyTickBoxTypeCheck = 0x10329060c;
    b.CASRendering.ApplyTickBoxTypeCheckOriginal = 0x54000083;
    b.PowerMode.ScheduleJob = 0x106553050;
    b.PowerMode.StealJob = 0x106552cec;
    b.PowerMode.WaitForCompletion = 0x1065512d4;
    b.PowerMode.WaitForEvent = 0x106552e80;
    b.PowerMode.OpenDoor = 0x10653e0d0;
    b.PowerMode.CapFrame = 0x1064d1b8c;
    b.PowerMode.NotifyJobCompletion = 0x10655121c;
    b.PowerMode.FinishCompletedJobs = 0x106552bf8;
    b.PowerMode.WorkerLoop = 0x106553724;
    b.PowerMode.WorkerSpare = 0x106553754;
    b.PowerMode.WorkerFinish = 0x1065536b4;
    Set(b.PowerMode.ScheduleJobOriginal, {0xd10203ff, 0xa9026ffc, 0xa90367fa, 0xa9045ff8});
    Set(b.PowerMode.StealJobOriginal, {0x52800068, 0x71000c3f, 0x1a88b3ea, 0x52800028});
    Set(b.PowerMode.WaitForCompletionOriginal, {0xd101c3ff, 0xa9016ffc, 0xa90267fa, 0xa9035ff8});
    Set(b.PowerMode.WaitForEventOriginal, {0xd10143ff, 0xa9015ff8, 0xa90257f6, 0xa9034ff4});
    Set(b.PowerMode.OpenDoorOriginal, {0xd10103ff, 0xa90157f6, 0xa9024ff4, 0xa9037bfd});
    Set(b.PowerMode.CapFrameOriginal, {0xd101c3ff, 0xa9016ffc, 0xa90267fa, 0xa9035ff8});
    Set(b.PowerMode.WorkerLoopOriginal, {0x9100e268, 0xf90007e8, 0xd0012e9a, 0xd0012e9b, 0xd29ef9fc, 0xf2bc6a7c});
    Set(b.PowerMode.WorkerSpareOriginal, {0xf94007e0, 0x12800001, 0x97fec421, 0xaa1603e0, 0x9449e667, 0x39403268});
    b.PowerMode.NotifyJobCompletionFirst = 0xd100c3ff;
    b.PowerMode.FinishCompletedJobsFirst = 0xa9bd57f6;
    b.PowerMode.WorkerFinishFirst = 0xf9402a75;
    b.UniformSlices.BindAlloc = 0x105d07dc0;
    b.UniformSlices.BindResume = 0x105d07ffc;
    b.UniformSlices.SetupAlloc = 0x1060e0174;
    b.UniformSlices.SetupResume = 0x1060e01a8;
    b.UniformSlices.FrameReset = 0x10645da54;
    Set(b.UniformSlices.BindOriginal, {0xf9401c39, 0x91002334, 0xaa1403e0, 0x946b1509, 0xf9504b28, 0x4b0803e9, 0x92400d29, 0x8b080138, 0x8b150308, 0xf9104b28, 0xaa1403e0, 0x946b1504, 0xf9406fe1, 0x14000082});
    Set(b.UniformSlices.SetupOriginal, {0xf9500277, 0x9107e2fb, 0xaa1b03e0, 0x945bb41c, 0xf95142e8, 0x4b0803e9, 0x92400d29, 0x8b08013c, 0x8b180388, 0xf91142e8, 0xaa1303f7, 0xaa1b03e0, 0x945bb416});
    b.UniformSlices.FrameResetOriginal = 0x3d882680;
    b.Lua.LongjmpCall = 0x100769e8c;
    b.Lua.SetjmpCall = 0x100769f64;
    Set(b.Lua.LongjmpBefore, {0x91002100, 0x52800021});
    b.Lua.LongjmpInstruction = 0x95c18c28;
    b.Lua.SetjmpBefore = 0x91002100;
    b.Lua.SetjmpInstruction = 0x95c18dab;
    b.Lua.Collect = 0x1007603b8;
    b.Lua.CollectFirst = 0xa9bd57f6;
    b.ScriptFixes.LuaLoad = 0x1007602a0;
    b.ScriptFixes.LuaLoadFirst = 0xd10183ff;
    b.ScriptFixes.FileReaderInit = 0x1064cad78;
    b.ScriptFixes.FileReaderInitFirst = 0xd10103ff;
    b.Animation.Multiply4x3Slot = 0x1088ad5b8;
    b.Animation.Multiply4x3Generic = 0x100746e98;
    b.Animation.Multiply4x3TransposeSlot = 0x1088ad5c0;
    b.Animation.Multiply4x3TransposeGeneric = 0x100747244;
    b.Animation.FullWorldPoseSlot = 0x1088ad5a0;
    b.Animation.FullWorldPoseGeneric = 0x100727734;
    b.Animation.CompositeTransposeSlot = 0x1088ad5b0;
    b.Animation.CompositeTransposeGeneric = 0x1007277f8;
    b.Animation.MatrixEqualsQuaternion3x3 = 0x1007452b8;
    b.Animation.CurveExtractKnotValuesD4nK16uC15u = 0x100739a54;
    b.Animation.FindKnotU8 = 0x100741ad8;
    b.Animation.FindKnotU16 = 0x100741a24;
    b.Animation.FindKnotU32 = 0x100741970;
    b.Animation.Normalize4 = 0x10072848c;
    b.Animation.NormalizeWithTest4 = 0x100743070;
    b.Animation.QuadraticCoefficients = 0x100727894;
    b.Animation.SampleBSpline2x4n = 0x100728cc8;
    b.Animation.SampleBSpline2x3 = 0x100728934;
    b.Animation.MatrixMultiply3x3 = 0x100745488;
    b.Animation.BuildCompositeTransform4x4 = 0x10075819c;
    b.Animation.BuildIndexedCompositeBufferTransposed = 0x10075a40c;
    b.Animation.CurveExtractKnotValuesD4nK8uC7u = 0x1007396ac;
    b.Animation.CurveExtractKnotValuesD3K8uC8u = 0x100733778;
    Set(b.Animation.MatrixEqualsQuaternion3x3Entry, {0xd10103ff, 0xf9001fe0, 0xf9001be1, 0xf9401be8});
    Set(b.Animation.CurveExtractEntry, {0xd10303ff, 0xa90b7bfd, 0x9102c3fd, 0xb003e808});
    Set(b.Animation.FindKnotEntry, {0xd100c3ff, 0xa9027bfd, 0x910083fd, 0xb81fc3a0});
    Set(b.Animation.Normalize4Entry, {0xd10083ff, 0xa9017bfd, 0x910043fd, 0xf90007e0});
    Set(b.Animation.NormalizeWithTest4Entry, {0xd100c3ff, 0xa9027bfd, 0x910083fd, 0xf81f83a0});
    Set(b.Animation.QuadraticCoefficientsEntry, {0xd10183ff, 0xa9057bfd, 0x910143fd, 0xbc1fc3a0});
    Set(b.Animation.SampleBSplineEntry, {0xd10183ff, 0xa9057bfd, 0x910143fd, 0xf81f83a0});
    Set(b.Animation.MatrixMultiply3x3Entry, {0xd100c3ff, 0xf90017e0, 0xf90013e1, 0xf9000fe2});
    Set(b.Animation.BuildCompositeTransform4x4Entry, {0xd10203ff, 0xa9077bfd, 0x9101c3fd, 0xd003e708});
    Set(b.Animation.Frame0x80Entry, {0xd10203ff, 0xa9077bfd, 0x9101c3fd, 0xf81f83a0});
    Set(b.Animation.CurveD4nK8uC7uEntry, {0xd10303ff, 0xa90b7bfd, 0x9102c3fd, 0xb003e808});
    b.Animation.ScaleOffsetTable = 0x10785a5a0;
    b.Animation.IdentityTable = 0x1088aab70;
    b.ImprovedDrawDistance.ResetConstant = 0x107872b50;
    Set(b.ImprovedDrawDistance.ResetConstantOriginal, {0x3c83126f, 0x3c9374bc, 0x3ca3d70a, 0x42480000});
    b.ImprovedDrawDistance.ResetDistanceMove = 0x1064d2d54;
    b.ImprovedDrawDistance.ResetDistanceMoveOriginal = 0x52a84909; // mov w9, #0x42480000
    b.TextureCache.SizeLoad = 0x1037dd448;
    Set(b.TextureCache.SizeLoadOriginal, {0xb94df263, 0xf94002a8, 0xf9402508, 0x910023e4, 0xaa1503e0, 0xaa1403e1, 0x52800082});
    b.TextureStreaming.DecodeSlots = 0x100088054;
    Set(b.TextureStreaming.DecodeSlotsOriginal, {0x52800809, 0xb9002269});
    b.ReduceDialogPopIn.UpdateVisual = 0x1033ef4c8;
    b.ReduceDialogPopIn.UpdateVisualFirst = 0xd100c3ff;
    b.ReduceDialogPopIn.UpdateSystem = 0x1037d392c;
    b.ReduceDialogPopIn.UpdateSystemFirst = 0xd101c3ff;
    b.ReduceDialogPopIn.TextureLevel = 0x10620bd98;
    b.ReduceDialogPopIn.TextureLevelFirst = 0x1e220821;
    b.ReduceDialogPopIn.IsInParty = 0x101c04b04;
    b.ReduceDialogPopIn.GetTransform = 0x103354f18;
    b.ReduceDialogPopIn.ReadLock = 0x106535eec;
    b.ReduceDialogPopIn.ReadUnlock = 0x10653613c;
    b.ReduceDialogPopIn.GetString = 0x1064d201c;
    b.ReduceDialogPopIn.Enter = 0x100091824;
    b.ReduceDialogPopIn.Leave = 0x100091888;
    b.ReduceDialogPopIn.IsTileResident = 0x1000793e0;
    b.ReduceDialogPopIn.MakeTileResident = 0x100079130;
    b.ReduceDialogPopIn.ResourceManager = 0x108ac8080;
    b.ReduceDialogPopIn.ResourceBank = 0x108986b78;
    b.ReduceDialogPopIn.Settings = 0x108af4118;
    b.ReduceDialogPopIn.Functions[0] = {0x101c04b04, 0xa9bd57f6};
    b.ReduceDialogPopIn.Functions[1] = {0x103354f18, 0xa942a001};
    b.ReduceDialogPopIn.Functions[2] = {0x106535eec, 0xd10103ff};
    b.ReduceDialogPopIn.Functions[3] = {0x10653613c, 0xd10103ff};
    b.ReduceDialogPopIn.Functions[4] = {0x1064d201c, 0xa9bc5ff8};
    b.ReduceDialogPopIn.Functions[5] = {0x100091824, 0x15dceef7};
    b.ReduceDialogPopIn.Functions[6] = {0x100091888, 0x15dceee4};
    b.ReduceDialogPopIn.Functions[7] = {0x1000793e0, 0xd10243ff};
    b.ReduceDialogPopIn.Functions[8] = {0x100079130, 0xd10283ff};
    b.SSAOBlur.Bind = 0x1061086c8;
    Set(b.SSAOBlur.BindOriginal, {0x91002260, 0x52800115, 0x52800501, 0x52800102, 0x940e7a50, 0xf9000414, 0x9000bb48, 0x3dc2e500, 0x3d800400, 0x52801fe8, 0x39008008, 0x39000015, 0x1400000e});
    b.RenderScale.Table = 0x107872d40;
    Set(b.RenderScale.TableOriginal, {1.3f, 1.5f, 1.7f, 2.0f});
    Set(b.RenderScale.Compares, {
        {0x10641a49c, 0x71000d1f, 0x7100111f},  // Resize: cmp w8, #3 -> #4 (b.gt)
        {0x10641a4ac, 0x71000d1f, 0x7100111f},  // Resize: cmp w8, #3 -> #4 (b.hi)
        {0x105d18e24, 0x71000d1f, 0x7100111f},  // InitAPI: cmp w8, #3 -> #4 (b.gt)
        {0x105d18e34, 0x71000d1f, 0x7100111f},  // InitAPI: cmp w8, #3 -> #4 (b.hi)
        {0x1060b5e90, 0xf1000d1f, 0xf100111f},  // FSR kernel: cmp x8, #3 -> #4 (b.hi)
    });
    Set(b.RenderScale.Loads, {
        {0x10641a4b4, 0x9000a2c9},  // Resize
        {0x105d18e3c, 0xd000dac9},  // InitAPI
        {0x1060b5e98, 0xb000bde9},  // FSR kernel
    });
    b.RenderScale.AddTable = 0x91350129;
    b.CustomRenderStages.AppInitSlot = 0x1086a5408;
    b.CustomRenderStages.AppAddSpanSlot = 0x1086a5410;
    b.CustomRenderStages.AppInit = 0x100bd6f30;
    b.CustomRenderStages.AddSpan = 0x105d1aa80;
    b.CustomRenderStages.FullScreenPack = 0x10789ffc0;
    b.CustomRenderStages.ShadowPack = 0x10789ffc3;
    b.CustomRenderStages.FirstPack = 0x10789ffc4;
    b.CustomRenderStages.EarlyVtResolvePack = 0x10789ffcb;
    b.CustomRenderStages.SecondPack = 0x10789ffcc;
    b.CustomRenderStages.ThirdPack = 0x10789ffd4;
    b.CustomRenderStages.AdditionalPack = 0x10789ffdc;
    Set(b.CustomRenderStages.StageMethods, {
        {0x03, 3, 0x10885c890, 0x105d45ac0},  // CascadedShadowMaskStage::Load
        {0x03, 4, 0x10885c898, 0x105d48588},  // CascadedShadowMaskStage::Unload
        {0x03, 7, 0x10885c8b0, 0x1060d914c},  // CascadedShadowMaskStage::StartRecording (RenderStage's)
        {0x0b, 3, 0x10885dc20, 0x105dd5ae4},  // DeferredBufferStage::Load
        {0x0b, 4, 0x10885dc28, 0x105dd8710},  // DeferredBufferStage::Unload
        {0x0b, 5, 0x10885dc30, 0x105dd8c08},  // DeferredBufferStage::Submit
        {0x0b, 7, 0x10885dc40, 0x105dd8cec},  // DeferredBufferStage::StartRecording
    });
    b.CustomPipelineBundles.MakePath = 0x1020cbcec;
    b.CustomPipelineBundles.DestroyPath = 0x100bb6abc;
    b.CustomPipelineBundles.DefaultShaderPath = 0x108af4100;
    b.CustomPipelineBundles.RendererData = 0x108af4050;
    b.CustomPipelineBundles.CreateShader = 0x106419d50;
    b.CustomPipelineBundles.CreateShaderFirst = 0xd10543ff;
    b.CustomPipelineBundles.CreateDepthState = 0x106459568;
    b.CustomPipelineBundles.CreateDepthStateFirst = 0xd10283ff;
    b.CustomPipelineBundles.CreateBlendState = 0x106459080;
    b.CustomPipelineBundles.CreateBlendStateFirst = 0xd10243ff;
    b.CustomPipelineBundles.CreateRasterizerState = 0x106459c7c;
    b.CustomPipelineBundles.CreateRasterizerStateFirst = 0xa9bc5ff8;
    b.ImprovedDisplay.InitTsParams = 0x105c88ed0;
    b.ImprovedDisplay.InitTsParamsFirst = 0xd10343ff;
    b.ImprovedDisplay.RenderViewUpdate = 0x105f7d48c;
    b.ImprovedDisplay.RenderViewUpdateFirst = 0xd10783ff;
    b.ImprovedDisplay.CalibrationFirstPhase = 0x1024e7e58;
    b.ImprovedDisplay.CalibrationFirstPhaseOriginal = 0x52800028;
    Set(b.Metal4Renderer.Granite, {{0x100165c0c, 30, 0x46c0b7a7b4efdf99ull}, {0x100165ef4, 4, 0xd074ddc758009002ull}, {0x100165834, 2, 0xc8ca08e378455120ull}, {0x100161e54, 8, 0x14bc3c3e0247c9ebull}});
    b.Shadows.GetTextureSRV = 0x1064410cc;
    b.Shadows.SetTextureSafe = 0x10642c5c0;
    b.Shadows.CullJobSlot = 0x10886f9d0;
    b.Shadows.CullJob = 0x1061353f4;
    b.Shadows.GetCamera = 0x102f0ffa8;
    b.Shadows.ReadLock = 0x106535eec;
    b.Shadows.ReadUnlock = 0x10653613c;
    Set(b.Shadows.GetFade, {0x102f9d194, 0x102f9d320});
    b.Shadows.GetCullTrigger = 0x105dbf69c;
    Set(b.Shadows.CullingFunctions, {{0x1061353f4, 0xd10183ff}, {0x102f0ffa8, 0xd10143ff}, {0x106535eec, 0xd10103ff}, {0x10653613c, 0xd10103ff},
        {0x102f9d194, 0xd100c3ff}, {0x102f9d320, 0xd100c3ff}, {0x105dbf69c, 0xd10143ff}});
    b.NotchArea.ManagerRender = 0x1038b3378;
    b.NotchArea.ManagerRenderFirst = 0xd10103ff;
    b.NotchArea.ViewUpdate = 0x10777cc70;
    b.NotchArea.ViewUpdateFirst = 0xd10203ff;
    b.NotchArea.GetName = 0x1004d868c;
    b.NotchArea.GetActualHeight = 0x1004d7c50;
    b.NotchArea.GetMargin = 0x1004d8238;
    b.NotchArea.SetMargin = 0x1004d8248;
    b.NotchArea.GetChildrenCount = 0x1006080f8;
    b.NotchArea.GetChild = 0x100608104;
    return b;
}();
}
