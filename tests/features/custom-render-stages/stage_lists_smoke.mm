// Which stage lists custom-render-stages accepts, and what the duplicate shadow fix's lists give each view. BG3's calls are
// stand-ins.
#import "features/custom-render-stages/CustomRenderStages.mm"
#include <algorithm>
#include <cstdio>
using Codes = std::vector<uint8_t>;
using Kind = BG3MFXViewKind;
BOOL BG3MFXInstallDuplicateShadowFix(NSError **error);
static int bad;
static Codes got;
static int calls;
static void expect(bool ok, const char *what) {
    printf("%s %s\n", ok ? "  ok  " : "  FAIL", what);
    bad += !ok;
}
static void record(void *, void *, const Span *s) {
    calls++;
    got.insert(got.end(), s->begin, s->end);
}
static Codes bg3(Kind k) {
    Codes c;
    for (int p : native[size_t(k)]) c.insert(c.end(), packInfo[p].bytes, packInfo[p].bytes + packInfo[p].count);
    return c;
}
static Codes view(Kind k) {
    static int v;
    got.clear();
    calls = 0;
    for (int p : native[size_t(k)]) {
        Span s{packs[p], packs[p] + packInfo[p].count};
        dispatch(nullptr, &v, k, &s);
    }
    return got;
}
static bool rejects(Kind k, const Codes &c, const char *word) {
    NSError *e = nil;
    bool no = !BG3MFXSetViewStages(k, "test", c.data(), c.size(), &e);
    return no && [e.localizedDescription containsString:@(word)] && lists[size_t(k)].codes.empty();
}
int main() {
    @autoreleasepool {
        for (int i = 0; i < PackCount; i++) packs[i] = packInfo[i].bytes;
        original = record;
        const Kind all[] = {Kind::Game, Kind::Player, Kind::Fullscreen, Kind::Offscreen};
        for (Kind k : all)
            if (view(k) != bg3(k)) expect(false, "without a list a view gets BG3's stages");
        expect(!BG3MFXStageListRequested(), "without a list nothing is patched");
        Codes once = bg3(Kind::Game);
        once.erase(std::find(once.begin() + 8, once.end(), 0x02));
        expect(rejects(Kind::Game, bg3(Kind::Game), "repeats"), "BG3's own list with both shadow stages is refused");
        Codes c = once;
        c.push_back(0x45);
        expect(rejects(Kind::Game, c, "adds"), "a stage that BG3 has only in other views is refused");
        c = once;
        c.push_back(0x07);
        expect(rejects(Kind::Player, c, "adds"), "the final image's stage in a player's view is refused");
        c = once;
        c.push_back(0x36);
        expect(rejects(Kind::Game, c, "repeats"), "a second sky is refused");
        c = once;
        std::swap(*std::find(c.begin(), c.end(), 0x36), *std::find(c.begin(), c.end(), 0x44));
        expect(rejects(Kind::Game, c, "moves"), "sky and clouds in the other order are refused");
        c = once;
        c.push_back(0x99);
        expect(rejects(Kind::Game, c, "does not build"), "a stage that BG3 does not have is refused");
        NSError *e = nil;
        expect(BG3MFXInstallDuplicateShadowFix(&e), "the shadow fix's lists are accepted");
        if (e) puts(e.localizedDescription.UTF8String);
        for (Kind k : {Kind::Game, Kind::Player, Kind::Offscreen}) {
            Codes want = bg3(k);
            auto first = std::find(want.begin(), want.end(), 0x02);
            want.erase(std::find(first + 1, want.end(), 0x02));
            expect(view(k) == want && calls == 1, "one shadow stage, the first; every other stage as in BG3's list");
        }
        expect(view(Kind::Fullscreen) == bg3(Kind::Fullscreen), "the fullscreen view is BG3's");
        printf("%s\n", bad ? "NOT all passed" : "all passed");
        return bad != 0;
    }
}
