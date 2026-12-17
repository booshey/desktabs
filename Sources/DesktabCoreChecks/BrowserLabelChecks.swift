import DesktabCore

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
                                     windowTitle: "Dashboard — GitHub", activeTabTitle: "Dashboard — GitHub"),
               "Safari", "Safari normal em-dash page title falls back to Safari")
    checkEqual(BrowserLabel.tabLabel(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Private Browsing — Apple", activeTabTitle: "Apple"),
               "Private Browsing", "Safari Private Browsing shows Private Browsing")

    // Firefox profile & Private Browsing
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "MDN — Work — Mozilla Firefox", activeTabTitle: "MDN"),
               "Work", "Firefox profile between tab title and Mozilla Firefox is extracted")
    checkEqual(BrowserLabel.tabLabel(bundleID: "org.mozilla.firefox", appName: "Firefox",
                                     windowTitle: "MDN — Mozilla Firefox (Private Browsing)", activeTabTitle: "MDN"),
               "Private", "Firefox Private Browsing shows Private")
}
