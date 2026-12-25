"""Generate a separate simulator-only project without editing the shipping project."""
from pathlib import Path
import plistlib
import re

ROOT = Path(__file__).resolve().parents[1]
original = ROOT / "OurDays.xcodeproj"
project = ROOT / "OurDaysWidgetLab.xcodeproj"
output = project / "Fixture"
output.mkdir(parents=True, exist_ok=True)
name = "OurDaysAgendaWidget"


def read(path):
    return (ROOT / path).read_text(encoding="utf8")


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError("Expected a unique project anchor: " + old)
    return text.replace(old, new)


def write(path, text):
    (output / path).write_text(text, encoding="utf8")


def prefix(text, anchor):
    if text.count(anchor) != 1:
        raise ValueError("Expected a unique source anchor: " + anchor)
    return text.split(anchor)[0]


# Use the real card and tokens, omitting unrelated app-only dependencies.
theme = read("OurDays/Views/DesignSystem.swift")
colors = theme[theme.index("extension Color {"):]
write("Theme.swift", prefix(theme, "extension AvatarBackground") + colors)
write("Language.swift", prefix(read("OurDays/Resources/ShareCalStrings.swift"), "enum CalendarMode:"))
card = prefix(read("OurDays/Views/PartnerAgendaCard.swift"), "#if DEBUG")
# WidgetKit owns refresh, not the foreground app's TimelineView.
card = replace_once(card, "TimelineView(.everyMinute) { context in", "Group {")
card = replace_once(card, "max(Date(), context.date)", "Date()")
write("Card.swift", card)
app = read("OurDays/App/OurDaysApp.swift")
app = replace_once(app, "RootView()", "WidgetLabHost()")
app = replace_once(app, "if let profileName = ShareCalLaunchDiagnosticPolicy.seedProfileName() {",
                   'do {\n            let profileName = "Viewer"')
write("OurDaysApp.swift", app)

# Keep the actual scene, URL handler, tab navigation, day view and scroll logic.
# Supply only the initial state and local calendar input in the generated lab.
tab = read("OurDays/Views/CalendarTabView.swift")
tab = replace_once(tab, "private var selectedDate = Date()",
                   "private var selectedDate = WidgetLabCalendar.yesterday()")
tab = replace_once(tab, "private var mode: CalendarMode = .day",
                   "private var mode: CalendarMode = .week")
guidance = "    var setupGuidanceStep: CalendarSetupGuidanceStep? {"
refresh = "    private func refreshLocalDisplayMirrors() {"
for anchor, body in [(guidance, "nil"),
                     (refresh, "localDisplayMirrors = WidgetLabCalendar.events(owner: settings.currentMemberID)")]:
    original_body = tab.split(anchor, 1)[1].split("\n    }", 1)[0]
    tab = replace_once(tab, anchor + original_body, anchor + "\n        " + body)
tab = replace_once(tab, "authorizationState = services.calendarAccess.authorizationState()",
                   "authorizationState = .unknown")
tab = replace_once(tab, "todayTarget = target", """todayTarget = target
            if Calendar.current.isDateInToday(selectedDate), mode == .day {
                WidgetLabCalendar.recordDayRequest()
            }""")
write("CalendarTabView.swift", tab)
host = plistlib.loads((ROOT / "OurDays/App/Info.plist").read_bytes())
host["CFBundleURLTypes"] = [{"CFBundleURLName": "org.ourdays.lab", "CFBundleURLSchemes": ["ourdays-lab"]}]
(output / "Host.plist").write_bytes(plistlib.dumps(host))
info = {key: host[key] for key in (
    "CFBundleName", "CFBundleIdentifier", "CFBundleExecutable", "CFBundleInfoDictionaryVersion",
    "CFBundlePackageType", "CFBundleShortVersionString", "CFBundleVersion")}
info.update(CFBundleName="$(PRODUCT_NAME)", CFBundleDisplayName="OurDays Lab",
            NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"})
(output / "Widget.plist").write_bytes(plistlib.dumps(info))

schemes = Path("xcshareddata/xcschemes")
(project / schemes).mkdir(parents=True, exist_ok=True)
scheme = read(original / schemes / "OurDays.xcscheme")
write(project / schemes / "OurDays.xcscheme", scheme.replace("container:OurDays.xcodeproj",
                                                           "container:OurDaysWidgetLab.xcodeproj"))

# The template uses an explicit PBX file list. Add just the dependencies
# of the fixture and keep all existing app/test target IDs and scheme references.
pbx = read(original / "project.pbxproj")
pbx = re.sub(r'^\s*(?:"?CODE_SIGN_ENTITLEMENTS.*?|DEVELOPMENT_TEAM) = .*?;', '', pbx, flags=re.M)
pbx = pbx.replace('com.leeberty.CoupleCalendar', 'org.ourdays.lab')
pbx = pbx.replace('INFOPLIST_FILE = OurDays/App/Info.plist;', f'INFOPLIST_FILE = {project.name}/Fixture/Host.plist;')
pbx = pbx.replace('SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";', 'SUPPORTED_PLATFORMS = iphonesimulator;')
pbx = pbx.replace('SUPPORTS_MACCATALYST = YES;', 'SUPPORTS_MACCATALYST = NO;')
pbx = replace_once(pbx, 'path = OurDaysApp.swift; sourceTree = "<group>";',
                   f'path = {project.name}/Fixture/OurDaysApp.swift; sourceTree = SOURCE_ROOT;')

pbx = replace_once(pbx, 'path = CalendarTabView.swift; sourceTree = "<group>";',
                   f'path = {project.name}/Fixture/CalendarTabView.swift; sourceTree = SOURCE_ROOT;')


def insert(anchor, fragment):
    global pbx
    pbx = replace_once(pbx, anchor, anchor + "\n" + fragment)


def section(kind, lines):
    insert(f"/* Begin {kind} section */", lines)


def uid(number):
    return f"FACE{number:020X}"


def add_source(path, index, targets):
    source_id = uid(index)
    section("PBXFileReference", f"{source_id} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {path}; sourceTree = SOURCE_ROOT; }};")
    for group in targets:
        build_id = uid(index * 10 + group)
        section("PBXBuildFile", f"{build_id} = {{isa = PBXBuildFile; fileRef = {source_id}; }};")
        sources[group].append(build_id)


sources = [[], [], []]  # host, unit tests, extension
add_source("WidgetLab/Host.swift", 20, [0])
add_source("WidgetLab/Fixture.swift", 21, [0, 1, 2])
add_source("WidgetLab/WidgetLabTests.swift", 22, [1])
add_source("WidgetLab/AgendaWidget.swift", 23, [2])
add_source("WidgetLab/CardRenderingTests.swift", 27, [1])
for index, file in enumerate(("Theme", "Language", "Card"), 24):
    add_source(f"{project.name}/Fixture/{file}.swift", index, [2] if file == "Language" else [1, 2])
section("PBXGroup", f"""{uid(11)} = {{
    isa = PBXGroup; children = ({', '.join(uid(n) for n in range(20, 28))},);
    name = WidgetLab; sourceTree = "<group>";
}};""")
insert("11A000250000000000000001 /* Products */,", uid(11) + ",")
for index, file in enumerate(("ZonedDayTimeline", "WidgetAgendaTimeline", "WidgetAgendaPolicy",
                              "CalendarDisplayPreferences", "WidgetAgendaFeed", "WidgetAgendaStore"), 30):
    ref, = re.findall(r"([A-F0-9]{24}) /\* "+file+r"\.swift \*/ = \{isa = PBXFileReference;", pbx)
    section("PBXBuildFile", f"{uid(index)} = {{isa = PBXBuildFile; fileRef = {ref}; }};")
    sources[2].append(uid(index))

for group, phase in enumerate(("11A000270000000000000001", "11A000310000000000000001")):
    anchor = f"{phase} /* Sources */ = {{\n\t\t\tisa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = ("
    insert(anchor, ", ".join(sources[group]) + ",")

section("PBXFileReference", f"{uid(1)} = {{isa = PBXFileReference; explicitFileType = \"wrapper.app-extension\"; includeInIndex = 0; path = {name}.appex; sourceTree = BUILT_PRODUCTS_DIR; }};")
insert("11A000130000000000000001 /* OurDays.app */,", uid(1) + ",")
section("PBXBuildFile", f"{uid(2)} = {{isa = PBXBuildFile; fileRef = {uid(1)}; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};")
section("PBXContainerItemProxy", f"{uid(3)} = {{isa = PBXContainerItemProxy; containerPortal = 11A000100000000000000001; proxyType = 1; remoteGlobalIDString = {uid(4)}; remoteInfo = {name}; }};")
section("PBXTargetDependency", f"{uid(5)} = {{isa = PBXTargetDependency; target = {uid(4)}; targetProxy = {uid(3)}; }};")
section("PBXSourcesBuildPhase", f"{uid(6)} = {{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({', '.join(sources[2])},); runOnlyForDeploymentPostprocessing = 0; }};")
insert("/* End PBXContainerItemProxy section */", f"""{uid(7)} = {{
    isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647;
    dstPath = ""; dstSubfolderSpec = 13; files = ({uid(2)},);
    name = "Embed App Extensions"; runOnlyForDeploymentPostprocessing = 0;
}};""")
insert("11A000280000000000000001 /* Resources */,", uid(7) + ",")
pbx = replace_once(pbx, "dependencies = (\n\t\t\t);\n\t\t\tname = OurDays;",
                   f"dependencies = ({uid(5)},);\n\t\t\tname = OurDays;")
insert("11A000110000000000000001 /* OurDays */,", uid(4) + ",")
section("PBXNativeTarget", f"""{uid(4)} = {{
    isa = PBXNativeTarget; buildConfigurationList = {uid(8)};
    buildPhases = ({uid(6)},); buildRules = (); dependencies = ();
    name = {name}; productName = {name}; productReference = {uid(1)};
    productType = "com.apple.product-type.app-extension";
}};""")
section("XCConfigurationList", f"""{uid(8)} = {{
    isa = XCConfigurationList; buildConfigurations = ({uid(9)}, {uid(10)},);
    defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug;
}};""")
for i, config in enumerate(("Debug", "Release"), 9):
    section("XCBuildConfiguration", f"""{uid(i)} = {{
        isa = XCBuildConfiguration; name = {config}; buildSettings = {{
            APPLICATION_EXTENSION_API_ONLY = YES; CODE_SIGNING_ALLOWED = NO;
            CURRENT_PROJECT_VERSION = 41; MARKETING_VERSION = 2.1;
            ENABLE_DEBUG_DYLIB = NO; GENERATE_INFOPLIST_FILE = NO;
            INFOPLIST_FILE = {project.name}/Fixture/Widget.plist;
            LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks",);
            PRODUCT_BUNDLE_IDENTIFIER = org.ourdays.lab.agenda;
            PRODUCT_NAME = "$(TARGET_NAME)"; SKIP_INSTALL = YES;
            SUPPORTED_PLATFORMS = iphonesimulator; TARGETED_DEVICE_FAMILY = "1,2";
        }};
    }};""")
(project / "project.pbxproj").write_text(pbx, encoding="utf8")
print(project)
