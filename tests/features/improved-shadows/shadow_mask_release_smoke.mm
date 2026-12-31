// ShadowMask.mm after a failure of the renderer, on a made-up stage: BG3 has its own programs back and gets no more of ours.
#include "features/improved-shadows/ShadowMask.mm"
#include "features/metal4-renderer/RendererInternal.h"
#include <cstdio>
int main() {
    int bad = 0;
    auto expect = [&](bool ok, const char *s) {
        printf("%s  %s\n", ok ? "  ok " : " FAIL", s);
        bad += !ok;
    };
    static uint8_t one[4096], two[4096];
    for (size_t i = 0; i < Programs; i++) originals[i] = 100 + i, clones[i] = 200 + i;
    setPrograms(one, clones);
    setPrograms(two, clones);
    cloned = {one, two};
    ready = true;
    originalUnload = [](void *) {};
    unloadHook(two);
    expect(programs(two) == originals && cloned.size() == 1, "a stage that goes away has BG3's programs");
    expect(programs(one) == clones, "the other one keeps ours");
    BG3MFXRendererTook();
    BG3MFXRendererHasStopped();
    expect(BG3MFXRendererRelease(), "with nothing registered there is nothing to wait for");
    expect(release() && programs(one) == originals && cloned.empty() && released,
           "after a failure every stage has BG3's programs");
    originalLoad = [](void *) { return true; };
    setPrograms(two, originals);
    expect(loadHook(two) && programs(two) == originals && cloned.empty(), "a stage loaded later keeps BG3's");
    static int started = 0;
    originalStartRecording = [](void *) { started++; };
    startRecordingHook(one);
    expect(started == 1, "and nothing is bound for our shader any more");
    printf("%d failed\n", bad);
    return bad;
}
