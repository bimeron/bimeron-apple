import AppKit
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"], [ColorScheme.light, .dark])
@MainActor func vis101EditorFollowsWindowAppearance(language: String, scheme: ColorScheme) async throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings, preferredLanguages: [language])
    #expect(model.language == language)
    var document = try ConfigDocument.new(name: "Beacon", key: "ss://aes-256-gcm:fixture@192.0.2.1:443")
    document.setMode("proxy")
    document.set("Interface", "Listen", "127.0.0.1:1080")
    let frame = NSRect(x: 0, y: 0, width: 800, height: 582)
    let editor = EditorView(model: model, profile: StoredProfile(document: document))
    let host = NSHostingView(rootView: editor.frame(width: frame.width, height: frame.height))
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    let appearance: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
    window.appearance = NSAppearance(named: appearance)
    try #require(window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == appearance)
    window.contentView = host
    defer { window.contentView = nil }
    for _ in 0..<4 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        host.layoutSubtreeIfNeeded()
    }
    #expect(window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == appearance)
    #expect(!window.isVisible)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try saveVIS101EditorFrame(bitmap, name: "096-\(scheme)-proxy-general-\(language)")
    let titleInk = try contrastingTextPixels(in: bitmap, scheme: scheme, box: CGRect(x: 0.35, y: 0.01, width: 0.30, height: 0.04))
    let cancelInk = try contrastingTextPixels(in: bitmap, scheme: scheme, box: CGRect(x: 0.88, y: 0.945, width: 0.09, height: 0.035))
    #expect(titleInk >= 20, "The title must contrast with the header")
    #expect(cancelInk >= 20, "Cancel must contrast with its button")
}

@MainActor func contrastingTextPixels(in bitmap: NSBitmapImageRep, scheme: ColorScheme, box: CGRect) throws -> Int {
    let width = CGFloat(bitmap.pixelsWide)
    let height = CGFloat(bitmap.pixelsHigh)
    var dark = 0
    var light = 0
    var samples = 0
    for y in Int(box.minY * height)..<Int(box.maxY * height) {
        for x in Int(box.minX * width)..<Int(box.maxX * width) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            samples += 1
            let high = max(color.redComponent, color.greenComponent, color.blueComponent)
            let low = min(color.redComponent, color.greenComponent, color.blueComponent)
            if high < 0.35 { dark += 1 }
            if low > 0.88 { light += 1 }
        }
    }
    let background = scheme == .dark ? dark : light
    try #require(samples > 0 && background * 2 > samples, "The background must follow the window appearance")
    return scheme == .dark ? light : dark
}

@MainActor func saveVIS101EditorFrame(_ view: NSView, name: String) throws {
    guard ProcessInfo.processInfo.environment["BIMERON_VIS101_EDITOR_DIR"] != nil else { return }
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try saveVIS101EditorFrame(bitmap, name: name)
}

@MainActor private func saveVIS101EditorFrame(_ bitmap: NSBitmapImageRep, name: String) throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_VIS101_EDITOR_DIR"] else { return }
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appending(path: name + ".png"), options: .atomic)
}
