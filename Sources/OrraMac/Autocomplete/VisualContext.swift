import AppKit
import ScreenCaptureKit
import Vision

/// One short-lived OCR result per editor. No polling while the user is idle.
@MainActor
final class VisualContext {
    private var pending: Task<String?, Never>?
    private var expiry: Task<Void, Never>?
    private var editor: AXElementBox?
    private var title: String?
    private var bounds: CGRect?
    private var owner: pid_t?
    private var result: String?
    private var finished = false

    func clear() {
        pending?.cancel()
        pending = nil
        expiry?.cancel()
        expiry = nil
        editor = nil
        title = nil
        bounds = nil
        owner = nil
        result = nil
        finished = false
    }

    /// Never hold a suggestion for OCR. A late result serves the next keystroke.
    private func settled() async -> String? {
        let deadline = ContinuousClock.now + .milliseconds(150)
        while !finished, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(15))
        }
        return finished ? result : nil
    }

    func excerpt(for cursor: TextFieldCursorContext, pid: pid_t) async -> String? {
        guard let field = cursor.fieldRectAX, field.width >= 120,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              CGPreflightScreenCaptureAccess() else {
            clear()
            return nil
        }
        if pending != nil, owner == pid, title == cursor.windowTitle, bounds == field,
           editor?.matches(cursor.elementBox.element) == true {
            return await settled()
        }
        clear()
        owner = pid
        title = cursor.windowTitle
        bounds = field
        let element = cursor.elementBox
        editor = element
        let task = Task.detached(priority: .userInitiated) {
            await Self.capture(pid: pid, editor: element, field: field)
        }
        pending = task
        expiry = Task { [weak self] in
            let value = await task.value
            guard !Task.isCancelled else { return }
            self?.result = value
            self?.finished = true
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.clear() }
        }
        return await settled()
    }

    private nonisolated static func capture(pid: pid_t, editor: AXElementBox, field: CGRect) async -> String? {
        guard !Task.isCancelled,
              let frame = AccessibilityBridge.captureWindow(pid: pid, editor: editor, field: field),
              let region = region(window: frame, field: field),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        else { return nil }
        // Never guess between two documents with identical geometry.
        let candidates = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.integral == frame.integral
        }
        guard candidates.count == 1, let window = candidates.first, !Task.isCancelled,
              AccessibilityBridge.captureWindow(pid: pid, editor: editor, field: field) == frame else { return nil }

        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let crop = await captureRegion(region, in: window), !Task.isCancelled,
              AccessibilityBridge.captureWindow(pid: pid, editor: editor, field: field) == frame else { return nil }
        return recognize(crop)
    }

    nonisolated static func captureRegion(_ region: CGRect, in window: SCWindow) async -> CGImage? {
        let frame = window.frame
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        let scale = min(CGFloat(filter.pointPixelScale), 2, 4096 / max(frame.width, frame.height))
        config.width = Int(frame.width * scale)
        config.height = Int(frame.height * scale)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return nil }
        return image.cropping(to: region.applying(CGAffineTransform(
            scaleX: CGFloat(image.width) / frame.width, y: CGFloat(image.height) / frame.height
        )))
    }

    /// AX and the cropped image both use a top-left origin. Omit the title bar,
    /// sidebars, the user's draft and everything beneath it.
    nonisolated static func region(window: CGRect, field: CGRect) -> CGRect? {
        guard window.contains(field) else { return nil }
        let bottom = field.minY - window.minY - 6
        let top = max(36, bottom - 800)
        guard bottom - top >= 32 else { return nil }
        return CGRect(x: field.minX - window.minX, y: top, width: field.width, height: bottom - top)
    }

    nonisolated static func recognize(_ image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        // .accurate can fail to compile its model and stall for 13 s; .fast reads UI text in ~10 ms.
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch { return nil }
        guard !Task.isCancelled else { return nil }
        var seen = Set<String>()
        var lines: [String] = []
        // Vision coordinates start at the bottom. Keep the most recent duplicate.
        for observation in (request.results ?? []).sorted(by: { $0.boundingBox.midY < $1.boundingBox.midY }) {
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.5 else { continue }
            let line = candidate.string.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard line.count >= 3, line.contains(where: \.isLetter), seen.insert(line).inserted else { continue }
            lines.append(line)
        }
        return lines.isEmpty ? nil : String(lines.reversed().joined(separator: "\n").suffix(4_000))
    }
}
