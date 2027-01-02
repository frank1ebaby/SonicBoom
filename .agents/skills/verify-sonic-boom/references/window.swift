#!/usr/bin/env swift
import Cocoa

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg+"\n").utf8))
    exit(1)
}
let args = CommandLine.arguments
guard (2...3).contains(args.count), let pid = Int32(args[1]) else { fail("window.swift PID [button label]") }
guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else { fail("Need Accessibility and Screen Recording access") }
guard let running = NSRunningApplication(processIdentifier: pid),
      running.bundleIdentifier == "io.github.frank1ebaby.sonic-boom" else { fail("Wrong app") }
let app = AXUIElementCreateApplication(pid)
func get(_ node: AXUIElement, _ key: String) -> AnyObject? {
    var result: CFTypeRef?
    AXUIElementCopyAttributeValue(node, key as CFString, &result)
    return result
}
func walk(_ node: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
    if depth > 35 { return [] }
    let children = get(node,kAXChildrenAttribute) as? [AXUIElement] ?? []
    return [node] + children.flatMap { walk($0,depth+1) }
}
let windows = get(app,kAXWindowsAttribute) as? [AXUIElement] ?? []
guard let main = windows.first(where: { get($0,kAXTitleAttribute) as? String == "Sonic Boom" }) else { fail("Missing Sonic Boom window") }
let nodes = walk(main)
func labels(_ node: AXUIElement) -> [String] {
    [kAXTitleAttribute,kAXDescriptionAttribute,kAXValueAttribute].compactMap { get(node,$0) as? String }.filter { !$0.isEmpty }
}
if args.count == 3 {
    let buttons = nodes.filter { get($0,kAXRoleAttribute) as? String == "AXButton" && labels($0).contains(args[2]) }
    guard buttons.count == 1, AXUIElementPerformAction(buttons[0],kAXPressAction as CFString) == .success else { fail("Cannot press unique button: "+args[2]) }
    print("Pressed "+args[2])
} else {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements], kCGNullWindowID) as? [[String:Any]] ?? []
    guard let w = all.first(where: { $0["kCGWindowOwnerPID"] as? Int32 == pid && $0["kCGWindowName"] as? String == "Sonic Boom" }) else { fail("No visible window for verification PID") }
    let info: [String:Any] = ["id": w["kCGWindowNumber"]!, "bounds": w["kCGWindowBounds"]!, "layer": w["kCGWindowLayer"]!, "labels": nodes.flatMap(labels)]
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: info,options: [.sortedKeys]))
}
