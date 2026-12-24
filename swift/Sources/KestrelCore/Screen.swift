import Foundation

/// A rectangle in global screen points (origin top-left of the main display, y grows down),
/// the space CGEvent and the Accessibility API use.
public struct ScreenRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func contains(x px: Double, y py: Double) -> Bool {
        px >= x && px <= x + width && py >= y && py <= y + height
    }
}

/// Maps the model's 0-1000 grid over the screenshot to screen points and back.
public struct GridMapper: Sendable {
    public var display: ScreenRect

    public init(display: ScreenRect) {
        self.display = display
    }

    public func toScreen(_ gx: Int, _ gy: Int) -> (x: Double, y: Double) {
        let cx = min(max(gx, 0), 1000)
        let cy = min(max(gy, 0), 1000)
        return (display.x + Double(cx) / 1000.0 * display.width,
                display.y + Double(cy) / 1000.0 * display.height)
    }

    public func toGrid(x: Double, y: Double) -> (x: Int, y: Int) {
        guard display.width > 0, display.height > 0 else { return (0, 0) }
        let gx = Int(((x - display.x) / display.width * 1000).rounded())
        let gy = Int(((y - display.y) / display.height * 1000).rounded())
        return (min(max(gx, 0), 1000), min(max(gy, 0), 1000))
    }
}

/// One accessibility element of the frontmost app, as listed to the model (`#id`).
public struct ElementInfo: Equatable, Sendable {
    public var id: Int
    public var role: String          // AXButton, AXTextField, ...
    public var subrole: String?
    public var name: String          // title, description, placeholder or value
    public var centerX: Double       // global points
    public var centerY: Double
    public var isSecure: Bool        // password field
    public var inDialog: Bool        // inside a sheet or dialog
    public var isEnabled: Bool
    /// Current value of a text field, checkbox or slider when it differs from the name (never for password fields).
    public var value: String?

    public init(id: Int, role: String, subrole: String? = nil, name: String, centerX: Double, centerY: Double,
                isSecure: Bool = false, inDialog: Bool = false, isEnabled: Bool = true, value: String? = nil) {
        self.id = id
        self.value = isSecure ? nil : value
        self.role = role
        self.subrole = subrole
        self.name = name
        self.centerX = centerX
        self.centerY = centerY
        self.isSecure = isSecure
        self.inDialog = inDialog
        self.isEnabled = isEnabled
    }

    /// Short role name for the prompt: AXButton -> button.
    public var shortRole: String {
        if isSecure { return "password field" }
        var r = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        if subrole == "AXSearchField" { r = "SearchField" }
        var out = ""
        for (i, ch) in r.enumerated() {
            if ch.isUppercase, i > 0 { out.append(" ") }
            out.append(contentsOf: ch.lowercased())
        }
        return out
    }
}

/// One look at the Mac: what the accessibility API says about the frontmost app, plus a screenshot
/// when the step needed one. `jpeg` is empty on text-only steps (no screen capture happened).
public struct Snapshot: Sendable {
    public var id: Int
    public var jpeg: Data
    public var imageWidth: Int
    public var imageHeight: Int
    public var display: ScreenRect
    public var appName: String
    public var bundleID: String?
    public var focused: ElementInfo?
    public var elements: [ElementInfo]
    public var elementsTruncated: Bool
    public var cursor: (x: Double, y: Double)?
    /// Title of the frontmost window, when accessibility reports one.
    public var windowTitle: String?
    /// Other windows visible on screen, as "App — Title" (names only, read without any screen capture).
    public var visibleWindows: [String]
    /// The page URL of a browser window, or the document of the focused window, when accessibility reports it.
    public var url: String?
    /// Text selected in the focused element (never read from password fields).
    public var selectedText: String?

    public init(id: Int, jpeg: Data, imageWidth: Int, imageHeight: Int, display: ScreenRect, appName: String,
                bundleID: String? = nil, focused: ElementInfo? = nil, elements: [ElementInfo] = [],
                elementsTruncated: Bool = false, cursor: (x: Double, y: Double)? = nil, windowTitle: String? = nil,
                visibleWindows: [String] = [], url: String? = nil, selectedText: String? = nil) {
        self.visibleWindows = visibleWindows
        self.url = url
        self.selectedText = selectedText
        self.id = id
        self.jpeg = jpeg
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.display = display
        self.appName = appName
        self.bundleID = bundleID
        self.focused = focused
        self.elements = elements
        self.elementsTruncated = elementsTruncated
        self.cursor = cursor
        self.windowTitle = windowTitle
    }

    /// True when this snapshot carries a screenshot (false on accessibility-only steps).
    public var hasImage: Bool { !jpeg.isEmpty }

    public var mapper: GridMapper { GridMapper(display: display) }

    public func element(_ id: Int) -> ElementInfo? {
        elements.first { $0.id == id }
    }
}
