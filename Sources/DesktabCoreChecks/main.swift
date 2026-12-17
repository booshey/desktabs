import Foundation

runDesktabLayoutChecks()
runPinnedSplitChecks()
runSplitFitChecks()
runCommandShortcutChecks()
runBrowserLabelChecks()
runDisplaysChecks()
runSwipeTrackerChecks()
runDockSwipeGateChecks()
runFightGuardChecks()
runRetryBudgetChecks()
runWindowRehomeChecks()
runSpaceEntriesChecks()
runEnhancedUISuspensionChecks()
runBadgeLabelChecks()

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
