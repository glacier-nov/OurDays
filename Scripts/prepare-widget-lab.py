"""Generate a separate simulator-only project without editing the shipping project."""
import argparse
from pathlib import Path
import plistlib
import re

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--control", action="store_true",
                    help="Restore the previous explicit SwiftUI ID in the generated card only.")
args = parser.parse_args()

ROOT = Path(__file__).resolve().parents[1]
original = ROOT / "OurDays.xcodeproj"
project = ROOT / "OurDaysWidgetLab.xcodeproj"
output = project / "Fixture"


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


# Both the extension and XCTest compile this copy. The only difference
# between runs is the previous view ID, never a policy or timeline change.
card = read("OurDays/Views/PartnerAgendaCard.swift")
anchor = "            .contentTransition(.identity)\n"
explicit_id = "            .id(identity)\n"
if ".id(identity)" in card:
    raise ValueError("Expected the candidate card without an explicit view ID")
if args.control:
    card = replace_once(card, anchor, anchor + explicit_id)

output.mkdir(parents=True, exist_ok=True)
# Use the real card and tokens, omitting unrelated app-only dependencies.
theme = read("OurDays/Views/DesignSystem.swift")
colors = theme[theme.index("extension Color {"):]
write("Theme.swift", prefix(theme, "#if !AGENDA_EXTENSION") + colors)
write("Language.swift", prefix(read("OurDays/Resources/ShareCalStrings.swift"), "#if !AGENDA_EXTENSION"))
write("Card.swift", card)
app = read("OurDays/App/OurDaysApp.swift")
app = replace_once(app, "RootView(todayRequest: agendaRequest)", "WidgetLabHost()")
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
refresh = "    private func refreshLocalDisplayMirrors() {"
original_body = tab.split(refresh, 1)[1].split("\n    }", 1)[0]
tab = replace_once(tab, refresh + original_body,
                   refresh + "\n        localDisplayMirrors = WidgetLabCalendar.events(owner: settings.currentMemberID)")
# Keep the app's actual setup policy and view hierarchy. The optional test
# input represents an accessible local source; it grants no EventKit access.
tab = replace_once(tab, "authorizationState: authorizationState,\n            selectedCalendarIDs: settings.selectedCalendarIDs,",
                   """authorizationState: WidgetLabCalendar.hasSource ? .fullAccess : authorizationState,
            selectedCalendarIDs: WidgetLabCalendar.hasSource ? ["widget-lab"] : settings.selectedCalendarIDs,""")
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
section("PBXGroup", f"""{uid(60)} = {{
    isa = PBXGroup; children = ({', '.join(uid(n) for n in range(20, 28))},);
    name = WidgetLab; sourceTree = "<group>";
}};""")
insert("11A000250000000000000001 /* Products */,", uid(60) + ",")
for group, phase in enumerate(("11A000270000000000000001", "11A000310000000000000001")):
    anchor = f"{phase} /* Sources */ = {{\n\t\t\tisa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = ("
    insert(anchor, ", ".join(sources[group]) + ",")

# Replace the live provider and design sources with the fixture in this copy only.
for index in (522, 36, 37, 38):
    pbx = replace_once(pbx, uid(index) + ",", "")
    pbx = re.sub("^" + uid(index) + r" = .*?\n", "", pbx, flags=re.M)
insert(f"{uid(6)} = {{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (",
       ", ".join(sources[2]) + ",")
pbx = pbx.replace("OurDaysAgenda/Info.plist", f"{project.name}/Fixture/Widget.plist")
(project / "project.pbxproj").write_text(pbx, encoding="utf8")
print(project)
