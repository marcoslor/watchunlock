import Foundation
import CoreGraphics

// K2 proof for UNLOCK-24, UNLOCK-25 and UNLOCK-27: the agent types the throwaway PIN only into an empty,
// enabled secure text field owned by Apple's loginwindow, while the session is
// locked and no modifier key is held. Pure policy; no AX, no devices.

var passed = 0

func check(_ condition: Bool, _ label: String) {
    if condition {
        passed += 1
        print("ok - " + label)
    } else {
        FileHandle.standardError.write("FAIL: \(label)\n".data(using: .utf8)!)
        exit(1)
    }
}

typealias O = TypingTarget.Observation
let good = O(sessionLocked: true, ownerIsLoginwindow: true, role: "AXTextField",
             subrole: "AXSecureTextField", enabled: true, characterCount: 0, modifiersHeld: false)

check(TypingTarget.verdict(good) == .ok, "UNLOCK-24: empty loginwindow secure field while locked is ok")

var o = good; o.sessionLocked = false
check(TypingTarget.verdict(o) == .refused("not-locked"), "UNLOCK-24: unlocked session is refused")
o = good; o.ownerIsLoginwindow = false
check(TypingTarget.verdict(o) == .refused("not-loginwindow"), "UNLOCK-24: a field owned by another process is refused")
o = good; o.ownerIsLoginwindow = nil
check(TypingTarget.verdict(o) == .refused("no-focus"), "UNLOCK-24: no focused element is refused")
o = good; o.subrole = nil; o.role = "AXTextField"
check(TypingTarget.verdict(o) == .refused("not-secure-field"), "UNLOCK-24: a plain text field is refused")
o = good; o.subrole = nil; o.role = "AXSecureTextField"
check(TypingTarget.verdict(o) == .ok, "UNLOCK-24: a secure field reported as role is ok")
o = good; o.enabled = false
check(TypingTarget.verdict(o) == .refused("field-disabled"), "UNLOCK-24: a disabled field is refused")
o = good; o.characterCount = 2
check(TypingTarget.verdict(o) == .refused("field-not-empty"), "UNLOCK-24: a field with text is refused")
o = good; o.characterCount = nil
check(TypingTarget.verdict(o) == .refused("field-unknown"), "UNLOCK-24: an unreadable character count is refused")
o = good; o.modifiersHeld = true
check(TypingTarget.verdict(o) == .refused("modifier-held"), "UNLOCK-24: a held modifier key is refused")
o = good; o.sessionLocked = false; o.ownerIsLoginwindow = false
check(TypingTarget.verdict(o) == .refused("not-locked"), "UNLOCK-24: the lock state is checked first")

// UNLOCK-27: after the card goes in, type only once loginwindow has swapped
// its password field for the card's PIN field (the placeholder changed).
var pin = good; pin.placeholder = "PIN"
check(TypingTarget.fieldSwitched(beforePlaceholder: "Password", now: pin), "UNLOCK-27: a secure field whose placeholder changed has switched")
check(!TypingTarget.fieldSwitched(beforePlaceholder: "PIN", now: pin), "UNLOCK-27: an unchanged placeholder has not switched")
o = pin; o.placeholder = nil
check(!TypingTarget.fieldSwitched(beforePlaceholder: "Password", now: o), "UNLOCK-27: no placeholder has not switched")
o = pin; o.subrole = nil; o.role = "AXButton"
check(!TypingTarget.fieldSwitched(beforePlaceholder: "Password", now: o), "UNLOCK-27: a changed placeholder on a non-secure element has not switched")
o = pin; o.subrole = nil; o.role = "AXSecureTextField"
check(TypingTarget.fieldSwitched(beforePlaceholder: nil, now: o), "UNLOCK-27: a secure field reported as role, newly showing a placeholder, has switched")

// UNLOCK-27: the field is found in loginwindow's window tree, not through focus
// (2026-12-02: woken by the trackpad, focus sat on an AXButton and the switch
// was never seen). A bounded breadth-first search over a fake tree.
struct Node { let role: String; let kids: [Node] }
func leaf(_ r: String) -> Node { Node(role: r, kids: []) }
func isSecure(_ n: Node) -> Bool { TypingTarget.isSecureField(role: n.role, subrole: nil) }
let tree = [Node(role: "AXWindow", kids: [
    Node(role: "AXGroup", kids: [leaf("AXButton"), leaf("AXScrollBar")]),
    Node(role: "AXGroup", kids: [Node(role: "AXGroup", kids: [leaf("AXSecureTextField")])]),
])]
var found = TypingTarget.firstMatch(roots: tree, children: { $0.kids }, matches: isSecure)
check(found.node?.role == "AXSecureTextField", "UNLOCK-27: the secure field is found below loginwindow's windows, whatever has focus")
found = TypingTarget.firstMatch(roots: tree, children: { $0.kids }, matches: isSecure, maxDepth: 2)
check(found.node == nil, "UNLOCK-27: the search stops at its depth bound")
found = TypingTarget.firstMatch(roots: tree, children: { $0.kids }, matches: isSecure, maxNodes: 3)
check(found.node == nil && found.visited == 3, "UNLOCK-27: the search stops at its node bound")
found = TypingTarget.firstMatch(roots: [Node(role: "AXWindow", kids: [leaf("AXButton")])], children: { $0.kids }, matches: isSecure)
check(found.node == nil && found.visited == 2, "UNLOCK-27: no secure field in the tree is no field")
let shallowFirst = [Node(role: "AXWindow", kids: [Node(role: "AXGroup", kids: [Node(role: "AXSecureTextField", kids: [])]),
                                                  Node(role: "AXSecureTextField", kids: [leaf("AXStaticText")])])]
found = TypingTarget.firstMatch(roots: shallowFirst, children: { $0.kids }, matches: isSecure)
check(found.node?.kids.count == 1, "UNLOCK-27: the shallowest secure field wins")
check(TypingTarget.isSecureField(role: "AXTextField", subrole: "AXSecureTextField"), "UNLOCK-27: a secure subrole is a secure field")
check(!TypingTarget.isSecureField(role: "AXButton", subrole: nil), "UNLOCK-27: a button is not a secure field")

// UNLOCK-27: the switch, read from the field found in the tree. Placeholders are compared only.
typealias F = TypingTarget.FieldReading
check(TypingTarget.treeFieldSwitched(before: "Password", now: F(placeholder: "PIN")), "UNLOCK-27: tree field Password → PIN has switched")
check(TypingTarget.treeFieldSwitched(before: "Password", now: F(placeholder: "Other")), "UNLOCK-27: any placeholder change has switched")
check(TypingTarget.treeFieldSwitched(before: nil, now: F(placeholder: "PIN")), "UNLOCK-27: a field that now says PIN has switched, with no baseline")
check(TypingTarget.treeFieldSwitched(before: "PIN", now: F(placeholder: "pin")), "UNLOCK-27: a field that says PIN has switched, whatever the case")
check(!TypingTarget.treeFieldSwitched(before: nil, now: F(placeholder: "Password")), "UNLOCK-27: with no baseline, only PIN counts (never type into the password field)")
check(!TypingTarget.treeFieldSwitched(before: "Password", now: F(placeholder: "Password")), "UNLOCK-27: an unchanged tree field has not switched")
check(!TypingTarget.treeFieldSwitched(before: "Password", now: F(placeholder: nil)), "UNLOCK-27: a tree field with no placeholder has not switched")
check(!TypingTarget.treeFieldSwitched(before: "Password", now: nil), "UNLOCK-27: no field in the tree has not switched")
var button = good; button.role = "AXButton"; button.subrole = nil; button.placeholder = "Something"
check(TypingTarget.switchDetected(treeBefore: "Password", treeNow: F(placeholder: "PIN"), focusBefore: "Something", focusNow: button),
      "UNLOCK-27: the tree sees the switch while focus sits on a button (the 2026-12-02 bug)")
check(!TypingTarget.switchDetected(treeBefore: "Password", treeNow: F(placeholder: "Password"), focusBefore: "Something", focusNow: button),
      "UNLOCK-27: nothing switched while focus sits on a button")
check(TypingTarget.switchDetected(treeBefore: nil, treeNow: nil, focusBefore: "Password", focusNow: pin),
      "UNLOCK-27: the focused field is still the fallback when the tree has no field")

// UNLOCK-25: what to press, from where focus is once the switch was seen.
check(TypingTarget.plan(good) == .direct, "UNLOCK-25: focus on the empty secure field keeps x, Delete, Return")
check(TypingTarget.plan(button) == .reveal, "UNLOCK-25: focus on a loginwindow button types x only, to reveal the field")
o = good; o.characterCount = 3
check(TypingTarget.plan(o) == .refuse("field-not-empty"), "UNLOCK-25: never reveal into a secure field that refused UNLOCK-24")
o = good; o.characterCount = nil
check(TypingTarget.plan(o) == .refuse("field-unknown"), "UNLOCK-25: a secure field with an unknown count is refused, not revealed")
o = button; o.ownerIsLoginwindow = false
check(TypingTarget.plan(o) == .refuse("not-loginwindow"), "UNLOCK-25: never reveal into another process")
o = button; o.ownerIsLoginwindow = nil
check(TypingTarget.plan(o) == .refuse("no-focus"), "UNLOCK-25: never reveal with nothing focused")
o = button; o.sessionLocked = false
check(TypingTarget.plan(o) == .refuse("not-locked"), "UNLOCK-25: never reveal while unlocked")
o = button; o.modifiersHeld = true
check(TypingTarget.plan(o) == .refuse("modifier-held"), "UNLOCK-25: never reveal with a modifier held")
for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"] {
    o = button; o.role = role
    check(TypingTarget.plan(o) == .refuse("text-entry-focused"), "UNLOCK-25: never reveal into a " + role)
    check(TypingTarget.revealVerdict(o) == .refused("text-entry-focused"), "UNLOCK-25: revealVerdict refuses a " + role)
}
check(TypingTarget.revealVerdict(button) == .ok, "UNLOCK-25: a loginwindow button may receive the reveal x")

// UNLOCK-25: after the reveal x, Delete and Return only when that x sits alone
// in loginwindow's enabled secure field. Never Return onto a button.
var typed = good; typed.characterCount = 1
check(TypingTarget.submitVerdict(typed) == .ok, "UNLOCK-25: submit when the x sits alone in loginwindow's secure field")
o = typed; o.characterCount = 0
check(TypingTarget.submitVerdict(o) == .refused("reveal-missed"), "UNLOCK-25: no Return when the x didn't land")
o = typed; o.characterCount = 2
check(TypingTarget.submitVerdict(o) == .refused("field-not-empty"), "UNLOCK-25: no Return when the field held text before")
o = typed; o.characterCount = nil
check(TypingTarget.submitVerdict(o) == .refused("field-unknown"), "UNLOCK-25: no Return when the count can't be read")
o = typed; o.subrole = nil; o.role = "AXButton"
check(TypingTarget.submitVerdict(o) == .refused("not-secure-field"), "UNLOCK-25: never Return onto a button")
o = typed; o.enabled = false
check(TypingTarget.submitVerdict(o) == .refused("field-disabled"), "UNLOCK-25: no Return into a disabled field")
o = typed; o.ownerIsLoginwindow = false
check(TypingTarget.submitVerdict(o) == .refused("not-loginwindow"), "UNLOCK-25: no Return into another process")
o = typed; o.modifiersHeld = true
check(TypingTarget.submitVerdict(o) == .refused("modifier-held"), "UNLOCK-25: no Return with a modifier held")
o = typed; o.sessionLocked = false
check(TypingTarget.submitVerdict(o) == .refused("not-locked"), "UNLOCK-25: no Return once unlocked")
// Right before Return, on either path, the field must be loginwindow's empty secure field (UNLOCK-24).
o = good; o.subrole = nil; o.role = "AXButton"
check(TypingTarget.verdict(o) == .refused("not-secure-field"), "UNLOCK-25: the check before Return refuses a button")

check(TypingTarget.loginwindowRequirement == "anchor apple and identifier \"com.apple.loginwindow\"",
      "UNLOCK-24: loginwindow is identified by Apple's anchor and its identifier")
check(TypingTarget.interactiveModifiers.contains(.maskCommand) && TypingTarget.interactiveModifiers.contains(.maskControl)
      && TypingTarget.interactiveModifiers.contains(.maskAlternate) && TypingTarget.interactiveModifiers.contains(.maskShift),
      "UNLOCK-24: command, control, option and shift count as held modifiers")

print("TypingTargetCheck: PASS (" + String(passed) + " checks)")
