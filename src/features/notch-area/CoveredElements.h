// The parts of BG3's UI that the notch would hide, from the game's layouts
// (Game.pak, 4.1.1.7854485). Included by NotchArea.mm only.
//
// Lengths are in the UI's units, 2160 to the screen's height: on a 16-inch
// MacBook Pro the notch is 62 high and 358 wide, in the middle. Full-screen
// backgrounds stay, so only the element in the way moves, by what it lacks.
struct CoveredElement {
    const char *widget;  // the widget's name; null: any widget that has no entry by name
    const char *anchor;  // the name of an element in it, which leads to the covered one:
    int up;              // this many parents up,
    int sibling;         // then this many siblings on
    float top;           // the covered element's top margin in the layout
    float clear;         // how far down what it shows begins
    float parentTop = 0; // move only while its parent's top margin is at least this
};
constexpr float notchGap = 8;      // left between the notch and a moved element
constexpr int framesToLoad = 120;  // a widget loads its layout within this

constexpr CoveredElement coveredElements[] = {
    // Combat's turn order, the one of turn-based mode, and the target's name
    // and health, which are right below either (and clear of the notch without).
    {"CombatantsOverlay", "CombatState", 0, 0, 0, 0},
    {"TurnModeInfo", "ParticipantsScroll", 2, 0, 0, 20},
    {"TargetInfo", "MainContainer", 0, 0, 0, 0, 200},
    {"Dialogue", "PollNotification", 0, 0, 20, 20},
    // The journal's tabs: their row grows, so the page below follows.
    {"JournalMap", "MapButton", 2, 0, 0, 0},
    {"JournalQuest", "MapButton", 2, 0, 0, 0},
    {"JournalInspiration", "MapButton", 2, 0, 0, 0},
    {"JournalDialogues", "MapButton", 2, 0, 0, 0},
    {"JournalTutorial", "MapButton", 2, 0, 0, 0},
    // The options' tabs, whose widgets have several names or none, and the
    // title of controller rebinding.
    {nullptr, "gameplayButton", 2, 0, 0, 44},
    {nullptr, "InputsList", 0, -2, 60, 60},
    // Titles of the full-screen menus.
    {"SaveGame", "CloseButton", 0, 1, 60, 60},
    {"LoadGame", "CloseButton", 0, 1, 60, 60},
    {"DMSettings", "carouselClipper", 0, -2, 0, 52},
    {"CharacterCreation", "waitingMessage", 0, -2, 64, 64},
    {"LobbyBrowser", "OnlineButton", 1, 0, 0, 0},
    {"ModBrowser", "HudRootPresenter", 0, -1, 0, 0},
    {"ModBrowserHome", "HudRootPresenter", 0, -1, 0, 0},
    {"ModBrowserInstalled", "HudRootPresenter", 0, -1, 0, 0},
    // With a controller: tab bars, 164 high with the text in the middle, and
    // the decoration behind them; then titles. The journal's own margin follows the
    // split screen, so what is inside it moves.
    {"JournalQuests_c", "PrevTabBtn", 1, 0, 0, 50},
    {"JournalQuests_c", "Navigation", 0, -2, 0, 50},
    {"JournalInspiration_c", "PrevTabBtn", 1, 0, 0, 50},
    {"JournalInspiration_c", "Navigation", 0, -2, 0, 50},
    {"JournalDialogues_c", "PrevTabBtn", 1, 0, 0, 50},
    {"JournalDialogues_c", "Navigation", 0, -2, 0, 50},
    {"JournalTutorials_c", "PrevTabBtn", 1, 0, 0, 50},
    {"JournalTutorials_c", "Navigation", 0, -2, 0, 50},
    {"Alchemy_c", "NavigationTabs", 0, 0, 0, 50},
    {"Alchemy_c", "NavigationTabs", 0, -2, 0, 50},
    {"SpellBook_c", "Header", 0, 0, 0, 50},
    {"SpellBook_c", "Header", 0, -1, 0, 50},
    {"LobbyBrowser_c", "HeaderCarouselList", 1, 0, 0, 50},
    {"ModBrowser_c", "HudRootPresenter", 0, -1, 0, 50},
    {"ModBrowserHome_c", "HudRootPresenter", 0, -1, 0, 50},
    {"ModBrowserInstalled_c", "HudRootPresenter", 0, -1, 0, 50},
    {"Options_c", "HeaderCarouselList", 2, 0, 0, 50},
    {nullptr, "HeaderCarouselList", 2, 0, 0, 50},
    {"CharacterCreation_c", "tabNavigation", 0, 0, 0, 40},
    {"CharacterCreation_c", "upperShading", 0, 2, 50, 50},
    {"SaveGame_c", "TitleText", 0, 0, 40, 40},
    {"LoadGame_c", "TitleText", 0, 0, 40, 40},
    {"DMSettings", "TitleText", 0, 0, 40, 40},
    {"ActiveRoll", "headerSection", 0, 0, 48, 48},
    {"Report_c", "Title", 0, 0, 48, 48},
    {"Lobby_c", "LobbyName", 1, 0, 60, 60},
};
static_assert(std::size(coveredElements) <= 64);
