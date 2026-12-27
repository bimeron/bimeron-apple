import AppKit
import SwiftUI

struct EditorProtocolPicker<Value: Hashable>: NSViewRepresentable {
    struct Choice {
        let value: Value
        let title: String
        var enabled = true
    }

    let label: String
    @Binding var selection: Value
    let choices: [Choice]
    var inline = false

    func makeCoordinator() -> EditorProtocolPickerAction { EditorProtocolPickerAction() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.menu?.autoenablesItems = false
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.select = { [weak button] index in
            guard choices.indices.contains(index), choices[index].enabled else { return }
            selection = choices[index].value
            button?.selectItem(at: choices.firstIndex(where: { $0.value == selection }) ?? -1)
        }
        button.setAccessibilityLabel(label)
        if inline {
            button.alignment = .left
            button.isBordered = false
        }
        button.isEnabled = context.environment.isEnabled
        button.removeAllItems()
        for (index, choice) in choices.enumerated() {
            let item = NSMenuItem(title: choice.title, action: #selector(EditorProtocolPickerAction.choose(_:)), keyEquivalent: "")
            item.tag = index
            item.target = coordinator
            item.isEnabled = choice.enabled
            button.menu?.addItem(item)
        }
        button.selectItem(at: choices.firstIndex(where: { $0.value == selection }) ?? -1)
    }

}

@MainActor final class EditorProtocolPickerAction: NSObject {
    var select: ((Int) -> Void)?
    @objc func choose(_ item: NSMenuItem) { select?(item.tag) }
}
