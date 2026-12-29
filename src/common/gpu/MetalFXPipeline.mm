#import "common/gpu/MetalFXPipeline.h"
#import "common/gpu/GPUResources.h"
#import <MetalFX/MetalFX.h>
#include <algorithm>
#include <mutex>
#include <cmath>
#include <cstdlib>
#include <cstring>

BOOL BG3MFXTemporalMetal3(void) {
    static const bool enabled = [] {
        const char *value = getenv("BG3MFX_TEMPORAL_METAL3");
        return value && !strcmp(value,"1");
    }();
    return enabled;
}

@interface BG3MFXFrame ()
@property(nonatomic, readwrite) id<MTLTexture> rendered;
@end

@implementation BG3MFXFrame
@end

static void failure(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"BG3MetalFX" code:1
        userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation BG3MFXPipeline {
    id<MTLDevice> _device;
    id<MTLFXTemporalScalerBase> _temporal;
    id<MTLCommandQueue> _temporalQueue;
    std::mutex _submissionLock;
    BG3MFXMetal4Bridge *_bridge;
    BG3MFXTexturePool *_outputs;
    id<MTL4FXSpatialScaler> _spatial;
    NSUInteger _inputWidth, _inputHeight, _outputWidth, _outputHeight;
    MTLPixelFormat _outputFormat;
    BOOL _reset;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device inputWidth:(NSUInteger)width inputHeight:(NSUInteger)height
                   outputWidth:(NSUInteger)outputWidth outputHeight:(NSUInteger)outputHeight
                   colorFormat:(MTLPixelFormat)colorFormat depthFormat:(MTLPixelFormat)depthFormat
                  motionFormat:(MTLPixelFormat)motionFormat outputFormat:(MTLPixelFormat)outputFormat error:(NSError **)error {
    return [self initWithDevice:device mode:BG3MFXScalingModeTemporal
        colorProcessingMode:MTLFXSpatialScalerColorProcessingModeHDR inputWidth:width inputHeight:height
        outputWidth:outputWidth outputHeight:outputHeight colorFormat:colorFormat depthFormat:depthFormat
        motionFormat:motionFormat outputFormat:outputFormat error:error];
}

- (instancetype)initWithDevice:(id<MTLDevice>)device mode:(BG3MFXScalingMode)mode
           colorProcessingMode:(MTLFXSpatialScalerColorProcessingMode)colorProcessingMode
                    inputWidth:(NSUInteger)width inputHeight:(NSUInteger)height
                   outputWidth:(NSUInteger)outputWidth outputHeight:(NSUInteger)outputHeight
                   colorFormat:(MTLPixelFormat)colorFormat depthFormat:(MTLPixelFormat)depthFormat
                  motionFormat:(MTLPixelFormat)motionFormat outputFormat:(MTLPixelFormat)outputFormat error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    if (!device || (mode != BG3MFXScalingModeTemporal && mode != BG3MFXScalingModeSpatial)) {
        failure(error, @"Unknown MetalFX scaler or device"); return nil;
    }
    if (!width || !height || width > outputWidth || height > outputHeight ||
        (double)outputWidth / width > 3 || (double)outputHeight / height > 3) {
        failure(error, @"Unsupported input/output dimensions"); return nil;
    }
    id<MTL4Compiler> compiler=nil;
    if (mode == BG3MFXScalingModeSpatial || !BG3MFXTemporalMetal3()) {
        NSError *compilerError=nil;
        compiler=[device newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&compilerError];
        if (!compiler) { failure(error,compilerError.localizedDescription ?: @"Could not create the Metal 4 compiler"); return nil; }

        _bridge = [[BG3MFXMetal4Bridge alloc] initWithDevice:device label:@"BG3MFX upscaling" error:&compilerError];
        if (!_bridge) { failure(error,@"Could not create the Metal 4 upscaling queue"); return nil; }
    }
    if (mode == BG3MFXScalingModeSpatial) {
        if (![MTLFXSpatialScalerDescriptor supportsMetal4FX:device]) {
            failure(error, @"This GPU does not support Metal 4 MetalFX spatial upscaling"); return nil;
        }
        if (colorProcessingMode < MTLFXSpatialScalerColorProcessingModePerceptual ||
            colorProcessingMode > MTLFXSpatialScalerColorProcessingModeHDR) {
            failure(error, @"Unknown spatial color processing mode"); return nil;
        }
        MTLFXSpatialScalerDescriptor *descriptor = [MTLFXSpatialScalerDescriptor new];
        descriptor.inputWidth = width; descriptor.inputHeight = height;
        descriptor.outputWidth = outputWidth; descriptor.outputHeight = outputHeight;
        descriptor.colorTextureFormat = colorFormat; descriptor.outputTextureFormat = outputFormat;
        descriptor.colorProcessingMode = colorProcessingMode;
        _spatial = [descriptor newSpatialScalerWithDevice:device compiler:compiler];
        if (!_spatial) { failure(error, @"MetalFX could not create the spatial scaler for these formats"); return nil; }
    } else {
        if (!(compiler ? [MTLFXTemporalScalerDescriptor supportsMetal4FX:device] : [MTLFXTemporalScalerDescriptor supportsDevice:device])) {
            failure(error, @"This GPU does not support MetalFX temporal upscaling"); return nil;
        }
        MTLFXTemporalScalerDescriptor *descriptor = [MTLFXTemporalScalerDescriptor new];
        descriptor.inputWidth = width; descriptor.inputHeight = height;
        descriptor.outputWidth = outputWidth; descriptor.outputHeight = outputHeight;
        descriptor.colorTextureFormat = colorFormat; descriptor.depthTextureFormat = depthFormat;
        descriptor.motionTextureFormat = motionFormat; descriptor.outputTextureFormat = outputFormat;
        descriptor.autoExposureEnabled = NO;
        descriptor.requiresSynchronousInitialization = YES;
        if (compiler) _temporal = [descriptor newTemporalScalerWithDevice:device compiler:compiler];
        else _temporal = [descriptor newTemporalScalerWithDevice:device];
        if (!_temporal) { failure(error, @"MetalFX could not create the temporal scaler for these formats"); return nil; }
    }
    _device = device;
    _inputWidth = width; _inputHeight = height;
    _outputWidth = outputWidth; _outputHeight = outputHeight;
    _outputFormat = outputFormat;
    MTLTextureDescriptor *output = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:outputFormat
        width:outputWidth height:outputHeight mipmapped:NO];
    output.storageMode = MTLStorageModePrivate;
    output.usage = (_spatial ? _spatial.outputTextureUsage : _temporal.outputTextureUsage) | MTLTextureUsageShaderRead;
    _outputs = [[BG3MFXTexturePool alloc] initWithDevice:device descriptor:output];
    _reset = YES;
    return self;
}

- (BOOL)usesMetal4 { return _bridge != nil; }
- (void)resetHistory { _reset = YES; }
- (void)releaseIdleResources { [_bridge releaseResidency]; }

- (BOOL)validTexture:(id<MTLTexture>)texture format:(MTLPixelFormat)format usage:(MTLTextureUsage)usage {
    return texture.device == _device && texture.textureType == MTLTextureType2D && texture.sampleCount == 1 &&
        texture.width == _inputWidth && texture.height == _inputHeight && texture.pixelFormat == format &&
        (texture.usage & usage) == usage && texture.storageMode != MTLStorageModeMemoryless && !texture.framebufferOnly &&
        texture.hazardTrackingMode != MTLHazardTrackingModeUntracked;
}

- (MTLTextureUsage)outputTextureUsage { return _spatial ? _spatial.outputTextureUsage : _temporal.outputTextureUsage; }
- (BG3MFXFrame *)encodeColor:(id<MTLTexture>)color depth:(id<MTLTexture>)depth motion:(id<MTLTexture>)motion
                 parameters:(BG3MFXFrameParameters)parameters
              commandBuffer:(id<MTLCommandBuffer>)buffer error:(NSError **)error {
    return [self encodeColor:color depth:depth motion:motion parameters:parameters output:nil commandBuffer:buffer error:error];
}
- (BG3MFXFrame *)encodeColor:(id<MTLTexture>)color depth:(id<MTLTexture>)depth motion:(id<MTLTexture>)motion
                 parameters:(BG3MFXFrameParameters)parameters output:(id<MTLTexture>)explicitOutput
              commandBuffer:(id<MTLCommandBuffer>)buffer error:(NSError **)error {
    if (buffer.device != _device || buffer.status != MTLCommandBufferStatusNotEnqueued || !buffer.retainedReferences) {
        failure(error, @"Expected an uncommitted command buffer with retained resources on the same device"); return nil;
    }
    if (![self validTexture:color format:(_spatial ? _spatial.colorTextureFormat : _temporal.colorTextureFormat)
        usage:(_spatial ? _spatial.colorTextureUsage : _temporal.colorTextureUsage)] ||
        (_temporal && (![self validTexture:depth format:_temporal.depthTextureFormat usage:_temporal.depthTextureUsage] ||
                       ![self validTexture:motion format:_temporal.motionTextureFormat usage:_temporal.motionTextureUsage]))) {
        [self resetHistory];
        failure(error, @"Input textures do not match MetalFX dimensions, formats, usage, or hazard tracking requirements");
        return nil;
    }
    if (_temporal && (!std::isfinite(parameters.jitterX) || !std::isfinite(parameters.jitterY) ||
        !std::isfinite(parameters.motionScaleX) || !std::isfinite(parameters.motionScaleY) ||
        parameters.motionScaleX == 0 || parameters.motionScaleY == 0)) {
        failure(error, @"Invalid jitter or motion-vector scale"); return nil;
    }

    id<MTLTexture> output = explicitOutput;
    if (output) {
        MTLTextureUsage required = self.outputTextureUsage;
        if (output.device != _device || output.width != _outputWidth || output.height != _outputHeight ||
            output.pixelFormat != _outputFormat || (output.usage & required) != required || output.framebufferOnly ||
            output.storageMode == MTLStorageModeMemoryless || output.hazardTrackingMode == MTLHazardTrackingModeUntracked) {
            failure(error, @"The output texture does not match the MetalFX output format, size, or usage"); return nil;
        }
    } else {
        // The output is valid until `buffer` completes; consumers encode into it.
        output = [_outputs acquire];
        if (!output) { failure(error, @"Output texture allocation failed"); return nil; }
        [_outputs relinquish:output afterCommandBuffer:buffer];
    }

    BG3MFXFrame *frame = [BG3MFXFrame new];
    frame.rendered = output;
    if (_spatial) {
        _spatial.colorTexture = color;
        _spatial.outputTexture = output;
        id<MTL4FXSpatialScaler> scaler=_spatial;
        BOOL encoded=[_bridge encodeIntoBuffer:buffer allocations:@[color,output] retained:@[scaler]
                encode:^(id<MTL4CommandBuffer> commands) {
                    commands.label=@"BG3 Metal 4 Spatial upscale"; [scaler encodeToCommandBuffer:commands];
                } failure:self.gpuFailureHandler error:error];
        // The scaler retains its textures; the command buffer keeps them for the GPU.
        _spatial.colorTexture = nil; _spatial.outputTexture = nil;
        if (!encoded) return nil;
    } else {
        parameters.reset |= _reset;
        if (_bridge) {
            // The default path also supports frame interpolation.
            BOOL encoded=[_bridge encodeIntoBuffer:buffer allocations:@[color,depth,motion,output] retained:@[_temporal]
                encode:^(id<MTL4CommandBuffer> commands) {
                    [self encodeTemporal:color depth:depth motion:motion output:output parameters:parameters into:commands];
                } failure:self.gpuFailureHandler error:error];
            if (!encoded) { [self resetHistory]; return nil; }
        } else if (!BG3MFXMetal4CommitHooked || !BG3MFXMetal4CommitHooked(buffer)) {
            // Standalone callers submit their own command buffers.
            [self encodeTemporal:color depth:depth motion:motion output:output parameters:parameters into:buffer];
        } else {
            // MetalFX can retain a buffer forever if it is encoded but never committed.
            // Record only the synchronization points now, not the scaler commands.
            if (!_temporalQueue) _temporalQueue = [_device newCommandQueue];
            id<MTLSharedEvent> event = [_device newSharedEvent];
            // Use the descriptor API so the game's commandBuffer hook does
            // not treat this private submission as the start of a game frame.
            id<MTLCommandBuffer> work = [_temporalQueue commandBufferWithDescriptor:[MTLCommandBufferDescriptor new]];
            if (!event || !work) { failure(error, @"Could not allocate temporal command resources"); return nil; }
            [buffer encodeSignalEvent:event value:1];
            [buffer encodeWaitForEvent:event value:2];
            [buffer addCompletedHandler:^(id<MTLCommandBuffer> game) {
                if (game.error && event.signaledValue < 1) event.signaledValue = 1;
            }];
            void (^report)(NSError *) = self.gpuFailureHandler;
            BG3MFXOnCommit(buffer, ^{
                std::lock_guard<std::mutex> lock(self->_submissionLock);
                [work encodeWaitForEvent:event value:1];
                [self encodeTemporal:color depth:depth motion:motion output:output parameters:parameters into:work];
                [work encodeSignalEvent:event value:2];
                [work addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                    if (completed.error) {
                        if (event.signaledValue < 2) event.signaledValue = 2;
                        if (report) report(completed.error);
                    }
                }];
                [work commit];
            });
        }
    }
    _reset = NO;
    return frame;
}

- (void)encodeTemporal:(id<MTLTexture>)color depth:(id<MTLTexture>)depth motion:(id<MTLTexture>)motion
                output:(id<MTLTexture>)output parameters:(BG3MFXFrameParameters)parameters
                  into:(id)buffer {
    _temporal.colorTexture = color;
    _temporal.depthTexture = depth;
    _temporal.motionTexture = motion;
    _temporal.outputTexture = output;
    _temporal.jitterOffsetX = parameters.jitterX;
    _temporal.jitterOffsetY = parameters.jitterY;
    _temporal.motionVectorScaleX = parameters.motionScaleX;
    _temporal.motionVectorScaleY = parameters.motionScaleY;
    _temporal.depthReversed = parameters.depthReversed;
    _temporal.preExposure = 1.0f;
    _temporal.reset = parameters.reset;
    if (_bridge) [(id<MTL4FXTemporalScaler>)_temporal encodeToCommandBuffer:buffer];
    else [(id<MTLFXTemporalScaler>)_temporal encodeToCommandBuffer:buffer];
    _temporal.colorTexture = nil; _temporal.depthTexture = nil;
    _temporal.motionTexture = nil; _temporal.outputTexture = nil;
}
@end
