import Foundation
import ApplicationServices
import CoreGraphics
import Security

/// UNLOCK-24: where the agent may type the throwaway PIN. Only into an empty,
/// enabled secure text field owned by Apple's loginwindow, while the session
/// is locked and no modifier key is held. Anything else, including anything
/// that can't be read, is refused, so a system alert or another window that
/// has focus at the lock screen never receives our keystrokes.
enum TypingTarget {
    struct Observation: Equatable {
        var sessionLocked: Bool
        /// nil when no element has focus.
        var ownerIsLoginwindow: Bool?
        var role: String?
        var subrole: String?
        var enabled: Bool
        /// nil when the field doesn't report it.
        var characterCount: Int?
        var modifiersHeld: Bool
        /// The field's placeholder ("Password", "PIN", …). Only compared, never logged.
        var placeholder: String? = nil
    }

    enum Verdict: Equatable {
        case ok
        case refused(String)
    }

    static let loginwindowRequirement = "anchor apple and identifier \"com.apple.loginwindow\""
    static let interactiveModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
    private static let secure = "AXSecureTextField"

    /// Pure policy, checked in this order.
    static func verdict(_ o: Observation) -> Verdict {
        guard o.sessionLocked else { return .refused("not-locked") }
        guard let owner = o.ownerIsLoginwindow else { return .refused("no-focus") }
        guard owner else { return .refused("not-loginwindow") }
        guard o.subrole == secure || o.role == secure else { return .refused("not-secure-field") }
        guard o.enabled else { return .refused("field-disabled") }
        guard let count = o.characterCount else { return .refused("field-unknown") }
        guard count == 0 else { return .refused("field-not-empty") }
        guard !o.modifiersHeld else { return .refused("modifier-held") }
        return .ok
    }

    /// UNLOCK-27: after the card goes in, loginwindow swaps its password field
    /// for the card's PIN field, and the secure field's placeholder changes
    /// (Password → PIN). Typing waits for that: typing into an unchanged field
    /// would type into the account password field. Placeholders are only
    /// compared, never logged.
    static func fieldSwitched(beforePlaceholder: String?, now o: Observation) -> Bool {
        guard let placeholder = o.placeholder, placeholder != beforePlaceholder else { return false }
        return o.subrole == secure || o.role == secure
    }

    private static let textEntryRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    static func isSecureField(role: String?, subrole: String?) -> Bool {
        role == secure || subrole == secure
    }

    /// UNLOCK-25: with the card present, loginwindow may hide its PIN field and
    /// leave focus on another loginwindow element (a button, after a trackpad or
    /// Touch ID wake). One x may be typed there to reveal the field: a character
    /// key while the field is hidden reveals it and lands in it. Never into any
    /// text-entry element, never into another process.
    static func revealVerdict(_ o: Observation) -> Verdict {
        guard o.sessionLocked else { return .refused("not-locked") }
        guard let owner = o.ownerIsLoginwindow else { return .refused("no-focus") }
        guard owner else { return .refused("not-loginwindow") }
        if let role = o.role, textEntryRoles.contains(role) { return .refused("text-entry-focused") }
        if isSecureField(role: o.role, subrole: o.subrole) { return .refused("text-entry-focused") }
        guard !o.modifiersHeld else { return .refused("modifier-held") }
        return .ok
    }

    /// UNLOCK-25: after the reveal x, Delete and Return only when that x sits
    /// alone in loginwindow's enabled secure field. A focused button is refused
    /// (`not-secure-field`), so Return never lands on one.
    static func submitVerdict(_ o: Observation) -> Verdict {
        guard let count = o.characterCount else { return verdict(o) }
        guard count <= 1 else { return .refused("field-not-empty") }
        var empty = o
        empty.characterCount = 0
        if case .refused(let r) = verdict(empty) { return .refused(r) }
        return count == 1 ? .ok : .refused("reveal-missed")
    }

    enum Plan: Equatable {
        /// Focus is on loginwindow's empty secure field: x, Delete, Return (UNLOCK-27).
        case direct
        /// Focus is elsewhere in loginwindow: x only, then re-observe (UNLOCK-25).
        case reveal
        case refuse(String)
    }

    /// UNLOCK-25: what to press once the switch was seen, from where focus is.
    static func plan(_ o: Observation) -> Plan {
        if isSecureField(role: o.role, subrole: o.subrole) {
            if case .refused(let r) = verdict(o) { return .refuse(r) }
            return .direct
        }
        if case .refused(let r) = revealVerdict(o) { return .refuse(r) }
        return .reveal
    }

    /// The secure field found in loginwindow's window tree. Its placeholder is
    /// only compared, never logged.
    struct FieldReading: Equatable {
        var placeholder: String?
    }

    /// UNLOCK-27: the switch as seen on the field found in the tree, whatever
    /// has focus. It switched when it now says "PIN", or when its placeholder
    /// differs from a known one before the card went in. With no baseline only
    /// "PIN" counts, so the account password field is never taken for it.
    static func treeFieldSwitched(before: String?, now: FieldReading?) -> Bool {
        guard let placeholder = now?.placeholder else { return false }
        if placeholder.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("PIN") == .orderedSame { return true }
        guard let before else { return false }
        return placeholder != before
    }

    /// UNLOCK-27: the tree's field first, the focused element as the fallback.
    static func switchDetected(treeBefore: String?, treeNow: FieldReading?,
                               focusBefore: String?, focusNow: Observation) -> Bool {
        treeFieldSwitched(before: treeBefore, now: treeNow)
            || fieldSwitched(beforePlaceholder: focusBefore, now: focusNow)
    }

    /// A breadth-first search for the first node that matches, at most
    /// `maxDepth` levels below the roots (depth 0) and `maxNodes` nodes visited.
    static func firstMatch<Node>(roots: [Node], children: (Node) -> [Node], matches: (Node) -> Bool,
                                 maxDepth: Int = 12, maxNodes: Int = 400) -> (node: Node?, visited: Int) {
        var queue = roots.map { ($0, 0) }
        var head = 0
        var visited = 0
        while head < queue.count, visited < maxNodes {
            let (node, depth) = queue[head]
            head += 1
            visited += 1
            if matches(node) { return (node, visited) }
            if depth < maxDepth {
                queue.append(contentsOf: children(node).map { ($0, depth + 1) })
            }
        }
        return (nil, visited)
    }

    /// loginwindow's pid, after checking its code signature (UNLOCK-24).
    static func verifiedLoginwindowPID() -> pid_t? {
        guard let pid = loginwindowPID(), isLoginwindow(pid: pid) else { return nil }
        return pid
    }

    /// UNLOCK-27: finds loginwindow's secure field by walking its windows, not
    /// through focus. Never reads the field's value.
    static func treeField(pid: pid_t) -> FieldReading? {
        guard let e = findTreeField(pid: pid).element else { return nil }
        return FieldReading(placeholder: placeholder(of: e))
    }

    private static func findTreeField(pid: pid_t) -> (element: AXUIElement?, visited: Int) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let windows = elements(attribute(app, kAXWindowsAttribute))
        let found = firstMatch(roots: windows,
                               children: { elements(attribute($0, kAXChildrenAttribute)) },
                               matches: { isSecureField(role: attribute($0, kAXRoleAttribute) as? String,
                                                        subrole: attribute($0, kAXSubroleAttribute) as? String) })
        return (found.node, found.visited)
    }

    private static func elements(_ value: CFTypeRef?) -> [AXUIElement] {
        ((value as? [AnyObject]) ?? []).compactMap { element($0 as CFTypeRef) }
    }

    private static func placeholder(of e: AXUIElement) -> String? {
        (attribute(e, kAXPlaceholderValueAttribute) as? String) ?? (attribute(e, kAXTitleAttribute) as? String)
    }

    /// Reads the live state through Accessibility. Never reads the field's value.
    static func observe(sessionLocked: Bool) -> Observation {
        var o = Observation(sessionLocked: sessionLocked, ownerIsLoginwindow: nil, role: nil, subrole: nil,
                            enabled: false, characterCount: nil,
                            modifiersHeld: !CGEventSource.flagsState(.hidSystemState).intersection(interactiveModifiers).isEmpty)
        guard let element = focusedElement() else { return o }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return o }
        o.ownerIsLoginwindow = isLoginwindow(pid: pid)
        o.role = attribute(element, kAXRoleAttribute) as? String
        o.subrole = attribute(element, kAXSubroleAttribute) as? String
        o.enabled = (attribute(element, kAXEnabledAttribute) as? Bool) ?? false
        // loginwindow's field doesn't report AXNumberOfCharacters (2026-12-02). A secure
        // field's AXValue is masked, so only its length is used; it is never logged.
        o.characterCount = (attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
            ?? (attribute(element, kAXValueAttribute) as? String)?.count
        o.placeholder = placeholder(of: element)
        return o
    }

    /// Diagnostics for a refusal: the focused element's shape, as roles and
    /// string lengths only (never the text), plus the lengths of its window's
    /// static texts.
    static func signature() -> String {
        focusSignature() + " " + treeSignature()
    }

    /// Whether the window-tree search found loginwindow's secure field, and how
    /// many elements it visited. Roles and counts only.
    static func treeSignature() -> String {
        guard let pid = loginwindowPID() else { return "tree=no-lw" }
        let found = findTreeField(pid: pid)
        guard let e = found.element else { return "tree=none n=\(found.visited)" }
        let ph = (placeholder(of: e) ?? "").count
        let en = (attribute(e, kAXEnabledAttribute) as? Bool) == true ? 1 : 0
        let focused = (attribute(e, kAXFocusedAttribute) as? Bool) == true ? 1 : 0
        return "tree=found n=\(found.visited) tph=\(ph) ten=\(en) tfoc=\(focused)"
    }

    private static func focusSignature() -> String {
        guard let e = focusedElement() else { return "focus=none" }
        var pid: pid_t = 0
        _ = AXUIElementGetPid(e, &pid)
        func len(_ el: AXUIElement, _ a: String) -> Int { ((attribute(el, a) as? String) ?? "").count }
        var parts = [
            "lw=\(isLoginwindow(pid: pid) ? 1 : 0)",
            "role=\((attribute(e, kAXRoleAttribute) as? String) ?? "-")",
            "sub=\((attribute(e, kAXSubroleAttribute) as? String) ?? "-")",
            "ph=\(len(e, kAXPlaceholderValueAttribute))",
            "title=\(len(e, kAXTitleAttribute))",
            "desc=\(len(e, kAXDescriptionAttribute))",
            "help=\(len(e, kAXHelpAttribute))",
            "rdesc=\(len(e, kAXRoleDescriptionAttribute))",
            "id=\(len(e, kAXIdentifierAttribute))",
            "el=\(CFHash(e) % 100000)",
        ]
        // Static texts near the field: its parent's children.
        if let parent = element(attribute(e, kAXParentAttribute)),
           let kids = attribute(parent, kAXChildrenAttribute) as? [AnyObject] {
            let lens = kids.compactMap { k -> String? in
                guard let ke = element(k as CFTypeRef) else { return nil }
                let r = (attribute(ke, kAXRoleAttribute) as? String) ?? "-"
                let v = len(ke, kAXValueAttribute) + len(ke, kAXTitleAttribute) + len(ke, kAXDescriptionAttribute) + len(ke, kAXPlaceholderValueAttribute)
                return r == kAXSecureTextFieldSubrole ? nil : "\(r.replacingOccurrences(of: "AX", with: "")):\(v)"
            }
            parts.append("sib=[" + lens.joined(separator: ",") + "]")
        }
        return parts.joined(separator: " ")
    }

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        if let e = element(attribute(system, kAXFocusedUIElementAttribute)) { return e }
        if let app = element(attribute(system, kAXFocusedApplicationAttribute)),
           let e = element(attribute(app, kAXFocusedUIElementAttribute)) { return e }
        // At the lock screen the system-wide element may report nothing: ask loginwindow itself.
        guard let pid = loginwindowPID() else { return nil }
        return element(attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute))
    }

    private static func loginwindowPID() -> pid_t? {
        var count: Int32 = 0
        var pids = [pid_t](repeating: 0, count: 4096)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return nil }
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var path = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &path, UInt32(path.count)) > 0,
               String(cString: path) == "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow" {
                return pid
            }
        }
        return nil
    }

    /// A CF value as an AXUIElement, after checking its CF type.
    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func isLoginwindow(pid: pid_t) -> Bool {
        var code: SecCode?
        let attrs = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, SecCSFlags(), &code) == errSecSuccess, let code else { return false }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(loginwindowRequirement as CFString, SecCSFlags(), &req) == errSecSuccess,
              let req else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(), req) == errSecSuccess
    }
}
