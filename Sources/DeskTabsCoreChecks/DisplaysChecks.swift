import CoreGraphics
import DeskTabsCore

func runDisplaysChecks() {
    let left = Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                       visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))
    let right = Display(id: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                        visibleFrame: CGRect(x: 1440, y: 25, width: 1920, height: 1055))
    let all = [left, right]

    checkEqual(Displays.axRect(fromCocoa: CGRect(x: 10, y: 100, width: 200, height: 300), primaryHeight: 900),
               CGRect(x: 10, y: 500, width: 200, height: 300), "Cocoa to AX flips Y against primary height")
    checkEqual(Displays.display(containing: CGPoint(x: 1500, y: 500), in: all)?.id, 2, "point inside right display")
    checkEqual(Displays.display(for: CGRect(x: 1300, y: 100, width: 500, height: 400), in: all)?.id, 2,
               "window overlapping mostly right display picks right")
    checkEqual(Displays.adjacent(to: left, toward: .right, in: all)?.id, 2, "adjacent right finds display 2")
    checkEqual(Displays.adjacent(to: left, toward: .left, in: all), nil, "no display to the left of display 1")
    checkEqual(Displays.adjacent(to: right, toward: .left, in: all)?.id, 1, "adjacent left finds display 1")
}
