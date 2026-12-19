import DeskTabsCore

func runBrowserLabelChecks() {
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Terminal", appName: "Terminal", windowTitle: "zsh — 80×24"),
               "Terminal", "non-browser app shows app name")
    checkEqual(BrowserLabel.tabLabel(bundleID: nil, appName: "Finder", windowTitle: "Documents"),
               "Finder", "nil bundleID shows app name")

    // Chrome custom window names vs profiles
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "Research - Google Chrome - Work",
                                     activeTabTitle: "Swift Documentation", axProfileLabel: "Work"),
               "Research", "named Chrome window shows custom window name")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "Docs", activeTabTitle: "GitHub", axProfileLabel: "Personal"),
               "Docs", "named macOS Chrome window without browser suffix shows window name")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "GitHub - Google Chrome - Work", activeTabTitle: "GitHub"),
               "Work", "unnamed multi-profile Chrome shows profile from title")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "GitHub - Google Chrome - Tanner (Work)", activeTabTitle: "GitHub"),
               "Work", "Chrome 'Name (Profile)' in title shows just the profile name")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "GitHub", activeTabTitle: "GitHub", axProfileLabel: "Tanner (Personal)"),
               "Personal", "Chrome 'Name (Profile)' in AX label shows just the profile name")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "GitHub", activeTabTitle: "GitHub", axProfileLabel: "Work (Profile)"),
               "Work", "Chrome generic '(Profile)' suffix keeps the leading profile name")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "GitHub", activeTabTitle: "GitHub", axProfileLabel: "You (Profile)"),
               "Google Chrome", "Chrome 'You (Profile)' falls back to app name")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "YouTube", activeTabTitle: "YouTube - Audio playing", axProfileLabel: "Personal"),
               "Personal", "unnamed Chrome matching tab prefix shows AX profile label")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "GitHub - Google Chrome (Incognito)", activeTabTitle: "GitHub"),
               "Incognito", "Incognito Chrome shows Incognito")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.google.Chrome", appName: "Google Chrome",
                                     windowTitle: "GitHub - Google Chrome", activeTabTitle: "GitHub", axProfileLabel: "You"),
               "Google Chrome", "generic 'You' profile placeholder falls back to app name")

    // Edge / Brave multi-profile vs hyphenated page titles
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.microsoft.edgemac", appName: "Microsoft Edge",
                                     windowTitle: "GitHub - Work - Microsoft Edge", activeTabTitle: "GitHub"),
               "Work", "Edge multi-profile extracts profile between tab title and browser")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.microsoft.edgemac", appName: "Microsoft Edge",
                                     windowTitle: "Pricing - GitHub - Microsoft Edge", activeTabTitle: "Pricing - GitHub"),
               "Microsoft Edge", "Edge hyphenated page title without profile does not misparse as profile")

    // Safari profile prefix vs em-dash page title
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Work — Dashboard — GitHub", activeTabTitle: "Dashboard — GitHub"),
               "Work", "Safari profile prefix before active tab title is extracted")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Work — Start Page"),
               "Work", "Safari profile prefix before Start Page is extracted without tab bar")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Work - Start Page"),
               "Work", "Safari profile prefix before a hyphen-separated Start Page is extracted")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Start Page"),
               "Safari", "Safari Start Page without profile falls back to Safari")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Momentum — Start Page", activeTabTitle: "Momentum — Start Page"),
               "Safari", "Safari page titled like a Start Page prefix is not a profile when the tab title is known")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Dashboard — GitHub", activeTabTitle: "Dashboard — GitHub"),
               "Safari", "Safari normal em-dash page title falls back to Safari")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Private Browsing — Apple", activeTabTitle: "Apple"),
               "Private Browsing", "Safari Private Browsing shows Private Browsing")

    // Firefox: a title segment is a profile only when the tab title or Firefox's own profile list confirms it
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "MDN — Work — Mozilla Firefox", activeTabTitle: "MDN"),
               "Work", "Firefox profile between tab title and Mozilla Firefox is extracted")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "MDN — Mozilla Firefox", activeTabTitle: "MDN"),
               "Firefox", "Firefox title without profile falls back to Firefox")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Foo — Bar — Mozilla Firefox"),
               "Firefox", "Firefox em-dash page title before Mozilla Firefox is not a profile")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "MDN — Work — Mozilla Firefox", knownProfileNames: ["Personal", "Work"]),
               "Work", "Firefox known profile before Mozilla Firefox is extracted without tab title")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Work — Mozilla Firefox", knownProfileNames: ["Personal", "Work"]),
               "Work", "Firefox window with no page title shows its known profile")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "New Tab — Personal", knownProfileNames: ["Personal", "Work"]),
               "Personal", "macOS Firefox known profile without Mozilla Firefox suffix is extracted")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Dashboard — GitHub — Work", knownProfileNames: ["Personal", "Work"]),
               "Work", "macOS Firefox known profile after em-dash page title is extracted")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Inbox — Client — Acme", knownProfileNames: ["Acme", "Client — Acme"]),
               "Client — Acme", "macOS Firefox profile name containing an em dash is extracted whole")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "New Tab — Personal"),
               "Firefox", "macOS Firefox trailing segment is not a profile when no profile list is known")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Swift — Wikipedia", knownProfileNames: ["Personal", "Work"]),
               "Firefox", "macOS Firefox em-dash page title is not mistaken for a profile")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Work", knownProfileNames: ["Personal", "Work"]),
               "Firefox", "Firefox page titled like a profile is not a profile on its own")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "MDN — Work", activeTabTitle: "MDN"),
               "Work", "macOS Firefox profile after matching activeTabTitle is extracted")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Notes — Draft", activeTabTitle: "Inbox"),
               "Firefox", "Firefox title that does not start with activeTabTitle has no profile")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Dashboard — GitHub", activeTabTitle: "Dashboard — GitHub"),
               "Firefox", "Firefox em-dash page title matching activeTabTitle does not misparse as profile")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Dashboard — Work", activeTabTitle: "Dashboard — Work",
                                     knownProfileNames: ["Personal", "Work"]),
               "Firefox", "Firefox page title ending in a profile name is not a profile when it is the whole tab title")
    checkEqual(BrowserLabel.tabLabel(bundleID: "app.zen-browser.zen", appName: "Zen",
                                     windowTitle: "MDN — Work — Zen Browser", activeTabTitle: "MDN"),
               "Work", "Zen profile between tab title and Zen Browser is extracted")
    checkEqual(BrowserLabel.tabLabel(bundleID: "app.zen-browser.zen", appName: "Zen",
                                     windowTitle: "Swift — Wikipedia"),
               "Zen", "Zen em-dash page title falls back to Zen")

    // Firefox Private Browsing
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "MDN — Mozilla Firefox (Private Browsing)", activeTabTitle: "MDN"),
               "Private", "Firefox Private Browsing shows Private")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "New Tab — Private Browsing"),
               "Private", "macOS Firefox Private Browsing without browser suffix shows Private")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "MDN — Work — Private Browsing", knownProfileNames: ["Personal", "Work"]),
               "Private", "macOS Firefox private window in a profile shows Private")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "Guide — Private Browsing", activeTabTitle: "Guide — Private Browsing"),
               "Firefox", "Firefox page titled like a private window is not private when it is the whole tab title")

    // Toolbar profile controls
    checkEqual(BrowserLabel.profileControlLabel(kind: .chromium, identifier: "avatar-button", title: "Work",
                                                description: "", help: ""),
               "Work", "Chromium avatar button names the profile")
    checkEqual(BrowserLabel.profileControlLabel(kind: .chromium, identifier: "", title: "Incognito",
                                                description: "", help: ""),
               "Incognito", "Chromium Incognito button is a profile control")
    checkEqual(BrowserLabel.profileControlLabel(kind: .chromium, identifier: "", title: "",
                                                description: "", help: "Current profile: Work"),
               "Current profile: Work", "Chromium tooltip names the profile when the button has no other text")
    checkEqual(BrowserLabel.profileControlLabel(kind: .safari, identifier: "", title: "Work",
                                                description: "", help: "Switch profile"),
               "Work", "Safari button whose tooltip mentions a profile names the profile")
    checkEqual(BrowserLabel.profileControlLabel(kind: .gecko, identifier: "", title: "Work",
                                                description: "", help: "Manage profiles"),
               "Work", "Gecko button whose tooltip mentions profiles names the profile")
    checkEqual(BrowserLabel.profileControlLabel(kind: .safari, identifier: "", title: "",
                                                description: "", help: "Switch profile"),
               nil, "Safari tooltip is never shown as the profile name")
    checkEqual(BrowserLabel.profileControlLabel(kind: .gecko, identifier: "", title: "Performance",
                                                description: "", help: "Open the profiler"),
               nil, "tooltip mentioning the profiler is not a profile control")
    checkEqual(BrowserLabel.profileControlLabel(kind: .other, identifier: "", title: "Work",
                                                description: "", help: "Switch profile"),
               nil, "other browsers do not match profile controls by tooltip")
    checkEqual(BrowserLabel.profileControlLabel(kind: .other, identifier: "profileButton", title: "Work",
                                                description: "", help: ""),
               "Work", "other browsers match profile controls by identifier")
    checkEqual(BrowserLabel.profileControlLabel(kind: .safari, identifier: "", title: "Downloads",
                                                description: "Show downloads", help: ""),
               nil, "unrelated toolbar button is not a profile control")
}
