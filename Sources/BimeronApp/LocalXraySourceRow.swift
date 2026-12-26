import SwiftUI

struct LocalXraySourceRow: View {
    let row: LocalXrayLibraryRow
    let translate: (String) -> String
    let selected: Bool
    let select: () -> Void
    let openGroup: () -> Void
    let edit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button {
                if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2 {
                    open()
                } else {
                    select()
                }
            } label: {
                SourceListLabel(title: row.name, subtitle: subtitle, warning: row.origin == nil)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .focused($focused)
            .onChange(of: selected, initial: true) { _, value in
                if value { focused = true }
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded { open() })
            .onKeyPress(keys: [.rightArrow, .return], phases: .down) { _ in
                guard row.origin != nil else { return .ignored }
                open()
                return .handled
            }

            if selected {
                HStack(spacing: 5) {
                    if row.isGroup {
                        Button(action: openGroup) { SourceListIcon(name: "chevron.right") }
                            .accessibilityLabel(translate("Open group"))
                            .help(translate("Open group"))
                    }
                    if row.origin != nil {
                        let title = translate(row.origin == .text ? "Edit" : "Xray source details")
                        Button(action: edit) { SourceListIcon(name: "pencil") }
                            .accessibilityLabel(title)
                            .help(title)
                    }
                }
                .buttonStyle(.plain)
                .padding(.trailing, 18)
            }
        }
        .frame(height: 64)
        .listRowInsets(EdgeInsets())
        .listRowBackground(SourceListBackground(selected: selected))
        .selectionDisabled()
        .contextMenu {
            if row.isGroup { Button(translate("Open group"), action: openGroup) }
            if row.origin != nil {
                Button(translate(row.origin == .text ? "Edit" : "Xray source details"), action: edit)
            }
        }
    }

    private func open() {
        guard row.origin != nil else { return }
        if row.isGroup { openGroup() } else { edit() }
    }

    private var subtitle: String {
        if row.origin == nil { return translate("Could not read the Xray source.") }
        if !row.hasUsableEntries { return translate("No usable profiles") }
        if row.isGroup { return row.selectedName ?? translate("Choose a profile") }
        return translate("Xray JSON")
    }
}
