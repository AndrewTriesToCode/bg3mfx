#pragma once
// Baldur's Gate 3 4.1.1.7854485 (GOG), universal executable: its ARM64
// addresses and the original words each installer checks. See
// SupportedBuild.h for what each value is.
namespace BG3MFXBuild {
inline constexpr Build GOG_4_1_1_7854485 = [] {
    Build b{};
    b.Version = "4.1.1.7854485 (GOG)";
    b.SHA256 = "bca78cecf302fd1613e50f65d61a3368324c7714aebe5ae5a3a47a43f5490bba";
    b.ARM64UUID = "437713F5-D9C7-3DB5-B9D0-D5A2FDF13FBA";
    b.HeaderCommandBytes = 0x1b20;
    b.Menu.ResolveText = 0x10653ba7c;
    b.Menu.SetQuality = 0x1064051a8;
    b.Menu.RefreshQuality = 0x103289acc;
    b.Menu.PublishSettings = 0x103288298;
    b.Menu.TranslationRepository = 0x108b1e7e8;
    b.Menu.MakeHandle = 0x10652b28c;
    b.Menu.AddTranslatedString = 0x10653e820;
    b.Menu.MakeText = 0x10653b15c;
    b.Menu.DestroyHandle = 0x1064c7e5c;
    b.Menu.DestroyText = 0x10653b32c;
    b.Menu.AppendComboValue = 0x10328c528;
    b.Menu.AddTickBox = 0x10309b4b0;
    b.Menu.AddCombo = 0x10309b940;
    b.Menu.AddSlider = 0x10309c278;
    b.Menu.Callbacks = 0x1087a0938;
    b.Menu.Init = 0x103280a90;
    b.Menu.ApplyCombo = 0x103287d54;
    b.Menu.GameplayCallbacks = 0x108795dd8;
    b.Menu.GameplayInit = 0x102f9b9cc;
    b.Temporal.PostProcessStageVTable = 0x10885f570;
    b.Temporal.FSRStepVTable = 0x108860350;
    b.Temporal.Settings = 0x108aec868;
    b.Temporal.ProjectionLoad = 0x105f83678;
    b.Temporal.CameraLoad = 0x105f82834;
    b.Temporal.VelocityLoad = 0x10624b1cc;
    b.Temporal.ProjectionLoadOriginal = 0xfc685923;
    b.Temporal.CameraLoadOriginal = 0xfc685921;
    b.Temporal.VelocityLoadOriginal = 0xfc685920;
    b.Temporal.PostProcessMethod = 0x106086e38;
    b.CASRendering.UpdateIsRendering = 0x106090ed4;
    b.CASRendering.UpdateIsRenderingFirst = 0xf9443508;
    b.CASRendering.ApplyTickBoxTypeCheck = 0x1032881e0;
    b.CASRendering.ApplyTickBoxTypeCheckOriginal = 0x54000083;
    b.PowerMode.ScheduleJob = 0x1065484e8;
    b.PowerMode.StealJob = 0x106548184;
    b.PowerMode.WaitForCompletion = 0x10654676c;
    b.PowerMode.WaitForEvent = 0x106548318;
    b.PowerMode.OpenDoor = 0x106533568;
    b.PowerMode.CapFrame = 0x1064c8d88;
    b.PowerMode.NotifyJobCompletion = 0x1065466b4;
    b.PowerMode.FinishCompletedJobs = 0x106548090;
    b.PowerMode.WorkerLoop = 0x106548bbc;
    b.PowerMode.WorkerSpare = 0x106548bec;
    b.PowerMode.WorkerFinish = 0x106548b4c;
    Set(b.PowerMode.ScheduleJobOriginal, {0xd10203ff, 0xa9026ffc, 0xa90367fa, 0xa9045ff8});
    Set(b.PowerMode.StealJobOriginal, {0x52800068, 0x71000c3f, 0x1a88b3ea, 0x52800028});
    Set(b.PowerMode.WaitForCompletionOriginal, {0xd101c3ff, 0xa9016ffc, 0xa90267fa, 0xa9035ff8});
    Set(b.PowerMode.WaitForEventOriginal, {0xd10143ff, 0xa9015ff8, 0xa90257f6, 0xa9034ff4});
    Set(b.PowerMode.OpenDoorOriginal, {0xd10103ff, 0xa90157f6, 0xa9024ff4, 0xa9037bfd});
    Set(b.PowerMode.CapFrameOriginal, {0xd101c3ff, 0xa9016ffc, 0xa90267fa, 0xa9035ff8});
    Set(b.PowerMode.WorkerLoopOriginal, {0x9100e268, 0xf90007e8, 0xd0012eba, 0xd0012ebb, 0xd29ef9fc, 0xf2bc6a7c});
    Set(b.PowerMode.WorkerSpareOriginal, {0xf94007e0, 0x12800001, 0x97fecb79, 0xaa1603e0, 0x9449e35e, 0x39403268});
    b.PowerMode.NotifyJobCompletionFirst = 0xd100c3ff;
    b.PowerMode.FinishCompletedJobsFirst = 0xa9bd57f6;
    b.PowerMode.WorkerFinishFirst = 0xf9402a75;
    b.UniformSlices.BindAlloc = 0x105cff734;
    b.UniformSlices.BindResume = 0x105cff970;
    b.UniformSlices.SetupAlloc = 0x1060d7a1c;
    b.UniformSlices.SetupResume = 0x1060d7a50;
    b.UniformSlices.FrameReset = 0x106454c68;
    Set(b.UniformSlices.BindOriginal, {0xf9401c39, 0x91002334, 0xaa1403e0, 0x946b08c9, 0xf9504b28, 0x4b0803e9, 0x92400d29, 0x8b080138, 0x8b150308, 0xf9104b28, 0xaa1403e0, 0x946b08c4, 0xf9406fe1, 0x14000082});
    Set(b.UniformSlices.SetupOriginal, {0xf9500277, 0x9107e2fb, 0xaa1b03e0, 0x945ba80f, 0xf95142e8, 0x4b0803e9, 0x92400d29, 0x8b08013c, 0x8b180388, 0xf91142e8, 0xaa1303f7, 0xaa1b03e0, 0x945ba809});
    b.UniformSlices.FrameResetOriginal = 0x3d882680;
    b.Lua.LongjmpCall = 0x100722824;
    b.Lua.SetjmpCall = 0x1007228fc;
    Set(b.Lua.LongjmpBefore, {0x91002100, 0x52800021});
    b.Lua.LongjmpInstruction = 0x95c27bdf;
    b.Lua.SetjmpBefore = 0x91002100;
    b.Lua.SetjmpInstruction = 0x95c27d62;
    b.Lua.Collect = 0x100718d50;
    b.Lua.CollectFirst = 0xa9bd57f6;
    b.ScriptFixes.LuaLoad = 0x100718c38;
    b.ScriptFixes.LuaLoadFirst = 0xd10183ff;
    b.ScriptFixes.FileReaderInit = 0x1064c1f84;
    b.ScriptFixes.FileReaderInitFirst = 0xd10103ff;
    b.Animation.Multiply4x3Slot = 0x1088a1078;
    b.Animation.Multiply4x3Generic = 0x1006ff830;
    b.Animation.Multiply4x3TransposeSlot = 0x1088a1080;
    b.Animation.Multiply4x3TransposeGeneric = 0x1006ffbdc;
    b.Animation.FullWorldPoseSlot = 0x1088a1060;
    b.Animation.FullWorldPoseGeneric = 0x1006e00cc;
    b.Animation.CompositeTransposeSlot = 0x1088a1070;
    b.Animation.CompositeTransposeGeneric = 0x1006e0190;
    b.Animation.MatrixEqualsQuaternion3x3 = 0x1006fdc50;
    b.Animation.CurveExtractKnotValuesD4nK16uC15u = 0x1006f23ec;
    b.Animation.FindKnotU8 = 0x1006fa470;
    b.Animation.FindKnotU16 = 0x1006fa3bc;
    b.Animation.FindKnotU32 = 0x1006fa308;
    b.Animation.Normalize4 = 0x1006e0e24;
    b.Animation.NormalizeWithTest4 = 0x1006fba08;
    b.Animation.QuadraticCoefficients = 0x1006e022c;
    b.Animation.SampleBSpline2x4n = 0x1006e1660;
    b.Animation.SampleBSpline2x3 = 0x1006e12cc;
    b.Animation.MatrixMultiply3x3 = 0x1006fde20;
    b.Animation.BuildCompositeTransform4x4 = 0x100710b34;
    b.Animation.BuildIndexedCompositeBufferTransposed = 0x100712da4;
    b.Animation.CurveExtractKnotValuesD4nK8uC7u = 0x1006f2044;
    b.Animation.CurveExtractKnotValuesD3K8uC8u = 0x1006ec110;
    Set(b.Animation.MatrixEqualsQuaternion3x3Entry, {0xd10103ff, 0xf9001fe0, 0xf9001be1, 0xf9401be8});
    Set(b.Animation.CurveExtractEntry, {0xd10303ff, 0xa90b7bfd, 0x9102c3fd, 0x9003e9e8});
    Set(b.Animation.FindKnotEntry, {0xd100c3ff, 0xa9027bfd, 0x910083fd, 0xb81fc3a0});
    Set(b.Animation.Normalize4Entry, {0xd10083ff, 0xa9017bfd, 0x910043fd, 0xf90007e0});
    Set(b.Animation.NormalizeWithTest4Entry, {0xd100c3ff, 0xa9027bfd, 0x910083fd, 0xf81f83a0});
    Set(b.Animation.QuadraticCoefficientsEntry, {0xd10183ff, 0xa9057bfd, 0x910143fd, 0xbc1fc3a0});
    Set(b.Animation.SampleBSplineEntry, {0xd10183ff, 0xa9057bfd, 0x910143fd, 0xf81f83a0});
    Set(b.Animation.MatrixMultiply3x3Entry, {0xd100c3ff, 0xf90017e0, 0xf90013e1, 0xf9000fe2});
    Set(b.Animation.BuildCompositeTransform4x4Entry, {0xd10203ff, 0xa9077bfd, 0x9101c3fd, 0xd003e8e8});
    Set(b.Animation.Frame0x80Entry, {0xd10203ff, 0xa9077bfd, 0x9101c3fd, 0xf81f83a0});
    Set(b.Animation.CurveD4nK8uC7uEntry, {0xd10303ff, 0xa90b7bfd, 0x9102c3fd, 0x9003e9e8});
    b.Animation.ScaleOffsetTable = 0x10784e2e0;
    b.Animation.IdentityTable = 0x10889e630;
    b.ImprovedDrawDistance.ResetConstant = 0x107867db0;
    Set(b.ImprovedDrawDistance.ResetConstantOriginal, {0x3c83126f, 0x3c9374bc, 0x3ca3d70a, 0x42480000});
    b.ImprovedDrawDistance.ResetDistanceMove = 0x1064c9f4c;
    b.ImprovedDrawDistance.ResetDistanceMoveOriginal = 0x52a84909; // mov w9, #0x42480000
    b.SSAOBlur.Bind = 0x1060fff70;
    Set(b.SSAOBlur.BindOriginal, {0x91002260, 0x52800115, 0x52800501, 0x52800102, 0x940e78a9, 0xf9000414, 0xd000bb28, 0x3dc37d00, 0x3d800400, 0x52801fe8, 0x39008008, 0x39000015, 0x1400000e});
    b.RenderScale.Table = 0x107867fa0;
    Set(b.RenderScale.TableOriginal, {1.3f, 1.5f, 1.7f, 2.0f});
    Set(b.RenderScale.Compares, {
        {0x1064116b0, 0x71000d1f, 0x7100111f},  // Resize: cmp w8, #3 -> #4 (b.gt)
        {0x1064116c0, 0x71000d1f, 0x7100111f},  // Resize: cmp w8, #3 -> #4 (b.hi)
        {0x105d10798, 0x71000d1f, 0x7100111f},  // InitAPI: cmp w8, #3 -> #4 (b.gt)
        {0x105d107a8, 0x71000d1f, 0x7100111f},  // InitAPI: cmp w8, #3 -> #4 (b.hi)
        {0x1060ad738, 0xf1000d1f, 0xf100111f},  // FSR kernel: cmp x8, #3 -> #4 (b.hi)
    });
    Set(b.RenderScale.Loads, {
        {0x1064116c8, 0xd000a2a9},  // Resize
        {0x105d107b0, 0xf000daa9},  // InitAPI
        {0x1060ad740, 0xd000bdc9},  // FSR kernel
    });
    b.RenderScale.AddTable = 0x913e8129;
    b.CustomRenderStages.AppInitSlot = 0x108699dc8;
    b.CustomRenderStages.AppAddSpanSlot = 0x108699dd0;
    b.CustomRenderStages.AppInit = 0x100bcf938;
    b.CustomRenderStages.AddSpan = 0x105d123f4;
    b.CustomRenderStages.FullScreenPack = 0x107895220;
    b.CustomRenderStages.ShadowPack = 0x107895223;
    b.CustomRenderStages.FirstPack = 0x107895224;
    b.CustomRenderStages.EarlyVtResolvePack = 0x10789522b;
    b.CustomRenderStages.SecondPack = 0x10789522c;
    b.CustomRenderStages.ThirdPack = 0x107895234;
    b.CustomRenderStages.AdditionalPack = 0x10789523c;
    Set(b.CustomRenderStages.StageMethods, {
        {0x03, 3, 0x108850860, 0x105d3d370},  // CascadedShadowMaskStage::Load
        {0x03, 4, 0x108850868, 0x105d3fe38},  // CascadedShadowMaskStage::Unload
        {0x03, 7, 0x108850880, 0x1060d09f4},  // CascadedShadowMaskStage::StartRecording (RenderStage's)
        {0x0b, 3, 0x108851bf0, 0x105dcd394},  // DeferredBufferStage::Load
        {0x0b, 4, 0x108851bf8, 0x105dcffc0},  // DeferredBufferStage::Unload
        {0x0b, 5, 0x108851c00, 0x105dd04b8},  // DeferredBufferStage::Submit
        {0x0b, 7, 0x108851c10, 0x105dd059c},  // DeferredBufferStage::StartRecording
    });
    b.CustomPipelineBundles.MakePath = 0x1020c3d2c;
    b.CustomPipelineBundles.DestroyPath = 0x100bb4e24;
    b.CustomPipelineBundles.DefaultShaderPath = 0x108aec850;
    b.CustomPipelineBundles.RendererData = 0x108aec7a0;
    b.CustomPipelineBundles.CreateShader = 0x106410f64;
    b.CustomPipelineBundles.CreateShaderFirst = 0xd10543ff;
    b.CustomPipelineBundles.CreateDepthState = 0x10645077c;
    b.CustomPipelineBundles.CreateDepthStateFirst = 0xd10283ff;
    b.CustomPipelineBundles.CreateBlendState = 0x106450294;
    b.CustomPipelineBundles.CreateBlendStateFirst = 0xd10243ff;
    b.CustomPipelineBundles.CreateRasterizerState = 0x106450e90;
    b.CustomPipelineBundles.CreateRasterizerStateFirst = 0xa9bc5ff8;
    b.ImprovedDisplay.InitTsParams = 0x105c80844;
    b.ImprovedDisplay.InitTsParamsFirst = 0xd10343ff;
    b.ImprovedDisplay.RenderViewUpdate = 0x105f74d3c;
    b.ImprovedDisplay.RenderViewUpdateFirst = 0xd10783ff;
    b.ImprovedDisplay.CalibrationFirstPhase = 0x1024dff34;
    b.ImprovedDisplay.CalibrationFirstPhaseOriginal = 0x52800028;
    b.Shadows.GetTextureSRV = 0x1064382e0;
    b.Shadows.SetTextureSafe = 0x1064237d4;
    return b;
}();
}
