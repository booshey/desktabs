import CoreGraphics
import DesktabCore
import Foundation

func runFightGuardChecks() {
    var g = FightGuard()
    checkEqual([0.0, 1, 2].map { g.corrected(id: 1, at: $0) }, [false, false, false], "three corrections within 5 s allowed")
    check(g.corrected(id: 1, at: 3), "fourth within 5 s gives up")
    check(g.hasGivenUp(id: 1) && !g.hasGivenUp(id: 2), "given up per window")
    g.userTouched(id: 1)
    check(!g.hasGivenUp(id: 1) && !g.corrected(id: 1, at: 31), "user touch resets fight guard")

    g = FightGuard()
    let failed = (0..<FightGuard.failedLimit).map { g.correctedAfterFailedSet(id: 1, at: Double($0) * 0.4) }
    checkEqual(failed, Array(repeating: false, count: FightGuard.failedLimit), "failed-set retries counted apart")
    check(g.correctedAfterFailedSet(id: 1, at: 4.5), "one more failed-set retry gives up")
}

func runRetryBudgetChecks() {
    var b = RetryBudget(limit: 3, period: 10)
    check(b.spend(at: 0) && b.spend(at: 1) && b.spend(at: 2), "spends up to limit")
    check(!b.spend(at: 3), "blocks once limit reached")
    check(b.spend(at: 11), "recovers after period elapses")
}

func runWindowRehomeChecks() {
    let d1 = Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 25, width: 1512, height: 920))
    let d2 = Display(id: 2, frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 1512, y: 25, width: 1920, height: 1055))
    let all = [d1, d2]
    func decide(_ frame: CGRect, space: UInt64? = 10, arriving: Bool = false) -> WindowRehome.Decision {
        WindowRehome.decide(frame: frame, space: space, groupSpace: 10, groupDisplay: 1, arriving: arriving, displays: all)
    }
    checkEqual(decide(CGRect(x: 100, y: 25, width: 752, height: 920)), .stay, "same display & space stays")
    checkEqual(decide(CGRect(x: 1700, y: 100, width: 752, height: 920)), .join(display: 2), "other display joins")
    checkEqual(decide(CGRect(x: 100, y: 25, width: 752, height: 920), space: 20), .resync, "other space resyncs")
    checkEqual(decide(CGRect(x: 1700, y: 100, width: 752, height: 920), arriving: true), .stay, "arriving stays")
}

func runSpaceEntriesChecks() {
    checkEqual(SpaceEntries.index(forDisplay: "abc", in: ["DEF", "ABC"]), 1, "case-insensitive UUID match")
    checkEqual(SpaceEntries.index(forDisplay: "abc", in: ["Main"]), 0, "falls back to Main when separate Spaces is off")
    checkEqual(SpaceEntries.index(forDisplay: "abc", in: ["DEF", "GHI"]), nil, "nil when display UUID missing")
}

func runEnhancedUISuspensionChecks() {
    var s = EnhancedUISuspension<Int>()
    check(s.isIdle, "starts idle")
    check(s.needsLook(1) && !s.needsLook(1), "needsLook once per cycle")
    s.turnedOff(1)
    checkEqual(s.end(), [1], "end returns turned-off pids")
    check(s.isIdle, "idle after end")

    let firefox = EnhancedUIRecord(bundle: "org.mozilla.firefox", pid: 501, launched: 1000)
    checkEqual(EnhancedUIRecord.toRestore([firefox], running: [EnhancedUIRecord(bundle: "org.mozilla.firefox", pid: 501, launched: 1000.4)]),
               [501], "matches same process within 1 s")
    checkEqual(EnhancedUIRecord.toRestore([firefox], running: [EnhancedUIRecord(bundle: "org.mozilla.firefox", pid: 501, launched: 5000)]),
               [], "ignores relaunched process")
    checkEqual(EnhancedUIRecord.decode(EnhancedUIRecord.encode([firefox])), [firefox], "round-trips JSON")
}

func runBadgeLabelChecks() {
    check(!BadgeLabel.hasBadge(for: nil), "nil status has no badge")
    check(!BadgeLabel.hasBadge(for: "   "), "blank status has no badge")
    check(!BadgeLabel.hasBadge(for: "0"), "zero count has no badge")
    check(BadgeLabel.hasBadge(for: "3"), "positive integer has badge")
    check(BadgeLabel.hasBadge(for: "142"), "large integer has badge")
    check(BadgeLabel.hasBadge(for: "•"), "bullet has badge")
    check(BadgeLabel.hasBadge(for: "!"), "non-numeric label has badge")
}

func runScreenStateChecks() {
    check(ScreenState(isLocked: false, displaysAsleep: [false]).isUsable, "unlocked with the display on: usable")
    check(!ScreenState(isLocked: true, displaysAsleep: [false]).isUsable, "locked with the display on: not usable")
    check(!ScreenState(isLocked: false, displaysAsleep: [true]).isUsable, "display asleep before the lock lands: not usable")
    check(ScreenState(isLocked: false, displaysAsleep: [true, false]).isUsable, "one of two displays awake: usable")
    check(!ScreenState(isLocked: false, displaysAsleep: []).isUsable, "no display attached: not usable")
}

func runReleaseVersionChecks() {
    checkEqual(ReleaseVersion("0.1"), ReleaseVersion("v0.1.0"), "leading v and trailing zero normalize equal")
    check(ReleaseVersion("0.1")! < ReleaseVersion("v0.1.1")!, "patch bump is newer")
    check(ReleaseVersion("v0.1.9")! < ReleaseVersion("v0.2.0")!, "minor bump is newer")
    check(ReleaseVersion("1.0.0-beta.1")! < ReleaseVersion("1.0.0")!, "prerelease sorts before stable")
    check(ReleaseVersion("") == nil, "empty version is invalid")
    check(ReleaseVersion("v1.x") == nil, "non-numeric segment is invalid")

    let html = URL(string: "https://github.com/booshey/desktab/releases/tag/v0.2.0")!
    let zip = URL(string: "https://github.com/booshey/desktab/releases/download/v0.2.0/Desktab-v0.2.0.zip")!
    let dmg = URL(string: "https://github.com/booshey/desktab/releases/download/v0.2.0/Desktab-v0.2.0.dmg")!

    let releaseWithBoth = GitHubRelease(
        tagName: "v0.2.0",
        htmlURL: html,
        assets: [
            GitHubReleaseAsset(name: "Desktab-v0.2.0.zip", size: 1000, browserDownloadURL: zip),
            GitHubReleaseAsset(name: "Desktab-v0.2.0.dmg", size: 1200, browserDownloadURL: dmg),
        ]
    )
    checkEqual(releaseWithBoth.preferredDownloadURL, dmg, "prefers dmg over zip")

    let releaseZipOnly = GitHubRelease(
        tagName: "v0.2.0",
        htmlURL: html,
        assets: [GitHubReleaseAsset(name: "Desktab-v0.2.0.zip", size: 1000, browserDownloadURL: zip)]
    )
    checkEqual(releaseZipOnly.preferredDownloadURL, zip, "falls back to zip when no dmg")

    let releaseNoAssets = GitHubRelease(tagName: "v0.2.0", htmlURL: html)
    checkEqual(releaseNoAssets.preferredDownloadURL, html, "falls back to release html when no assets")

    checkEqual(
        UpdateCheckOutcome.evaluate(currentVersionString: "0.1", release: releaseWithBoth),
        .updateAvailable(releaseWithBoth, current: ReleaseVersion("0.1")!, latest: ReleaseVersion("0.2.0")!),
        "flags newer GitHub release as updateAvailable"
    )
    checkEqual(
        UpdateCheckOutcome.evaluate(currentVersionString: "0.2.0", release: releaseWithBoth),
        .upToDate(current: ReleaseVersion("0.2.0")!, latest: ReleaseVersion("0.2.0")!),
        "flags matching version as upToDate"
    )
}
