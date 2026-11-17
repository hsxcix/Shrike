import CoreGraphics
import Foundation
// Prints the window ID of the first on-screen window owned by the given app name.
let name = CommandLine.arguments[1]
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerName as String] as? String) == name && (w[kCGWindowLayer as String] as? Int) == 0 {
    if let b = w[kCGWindowBounds as String] as? [String: Any], (b["Height"] as? Double ?? 0) > 200,
       !((w[kCGWindowName as String] as? String) ?? "").isEmpty {
        print(w[kCGWindowNumber as String]!); break
    }
}
