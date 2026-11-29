#if DEBUG
import Foundation

/// A Simulator driver for the low-battery warning: a Debug build launched there with `-demo YES -batteryScript
/// "<steps>"` plays the steps, 1.5 s apart, through AppModel's own strap-event handler, once the notification prompt
/// has been answered (`scripts/battery-check.sh` does it all, with a UI test answering the prompt). Steps:
///
/// - `14`: a `2A19` reading of 14% from the demo strap; `unknown` is one outside 0...100 (255)
/// - `other:5`: a reading of 5% from a strap that isn't the chosen one
/// - `reconnect`: the link drops and comes back
/// - `download`: a history download completes (it reschedules the stale-sync notice)
/// - `stale`: the stale-sync notice, due in 10 s instead of 3 hours
/// - `report`: adds a line to the on-screen result (`batteryCheckResult`) and the log: the battery shown, low-battery
///   notifications presented in this install, whether the demo strap is marked warned, notification permission, when
///   the stale-sync notice was last scheduled and whether one is delivered. Once the script has run, coming back to
///   the foreground reports again.
///
/// A relaunch is the driver launching the app again with another script: the warned flags and the presented count
/// are kept in UserDefaults, as on a phone. Like Demo, it does nothing outside the Simulator.
enum BatteryCheck {
    enum Step: Equatable, CustomStringConvertible {
        case level(Int), otherStrap(Int), reconnect, download, stale, report

        var description: String {
            switch self {
            case .level(let n): return "reading \(n)"
            case .otherStrap(let n): return "reading \(n) from another strap"
            case .reconnect: return "reconnect"
            case .download: return "download completes"
            case .stale: return "stale-sync notice in 10 s"
            case .report: return "report"
            }
        }
    }

    static let otherStrap = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    static let unknownLevel = 255

    static var script: [Step]? {
        guard Demo.enabled, let text = UserDefaults.standard.string(forKey: "batteryScript") else { return nil }
        return parse(text)
    }

    static func parse(_ text: String) -> [Step]? {
        var steps: [Step] = []
        for word in text.split(whereSeparator: { $0 == " " || $0 == "," }) {
            switch word {
            case "unknown": steps.append(.level(unknownLevel))
            case "reconnect": steps.append(.reconnect)
            case "download": steps.append(.download)
            case "stale": steps.append(.stale)
            case "report": steps.append(.report)
            case _ where word.hasPrefix("other:"):
                guard let n = Int(word.dropFirst(6)) else { return nil }
                steps.append(.otherStrap(n))
            default:
                guard let n = Int(word) else { return nil }
                steps.append(.level(n))
            }
        }
        return steps
    }

    private static let presentedKey = "batteryCheckPresented"

    /// Low-battery notifications iOS presented while the app was open (AppDelegate counts them).
    static var presented: Int { UserDefaults.standard.integer(forKey: presentedKey) }

    static func countPresented() {
        guard Demo.enabled else { return }
        UserDefaults.standard.set(presented + 1, forKey: presentedKey)
    }
}
#endif
