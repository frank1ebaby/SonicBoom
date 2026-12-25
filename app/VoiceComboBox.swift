// The window's Voice field.

import AppKit
import SwiftUI

/// The Voice ID field: type any voice ID, or open the list to pick one of the voices in
/// Settings ▸ Voices (built-in ones first). A native combo box, so agents see one "Voice ID" combo
/// box they can type into.
struct VoiceComboBox: NSViewRepresentable {
    @Binding var text: String
    let choices: [String]
    /// Which engine the field belongs to. When it changes, the field shows the new engine's voice
    /// even while it's being edited (0.8.0: the old engine's text used to stay).
    let owner: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSComboBox {
        let box = NSComboBox()
        box.completes = false   // typing must not jump to a listed voice
        box.isEditable = true
        box.hasVerticalScroller = true
        box.numberOfVisibleItems = 10
        box.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize(for: .regular) - 1, weight: .regular)
        box.delegate = context.coordinator
        box.setAccessibilityLabel("Voice")
        box.toolTip = "Pick a voice, or paste a voice ID. Add and name voices in Settings ▸ Voices."
        box.placeholderString = "Pick a voice or paste an ID"
        update(box)
        return box
    }

    func updateNSView(_ box: NSComboBox, context: Context) {
        context.coordinator.parent = self
        update(box, coordinator: context.coordinator)
    }

    private func update(_ box: NSComboBox, coordinator: Coordinator? = nil) {
        if (box.objectValues as? [String]) != choices {
            box.removeAllItems()
            box.addItems(withObjectValues: choices)
        }
        if let coordinator, coordinator.owner != owner {
            // Another engine: drop any edit in progress (it belonged to the old engine, and was
            // already saved for it as it was typed), then show this engine's voice.
            coordinator.owner = owner
            if box.currentEditor() != nil { box.abortEditing() }
            box.stringValue = text
            return
        }
        // Don't fight the person typing.
        if box.currentEditor() == nil, box.stringValue != text { box.stringValue = text }
    }

    final class Coordinator: NSObject, NSComboBoxDelegate {
        var parent: VoiceComboBox
        var owner: String
        init(_ parent: VoiceComboBox) {
            self.parent = parent
            owner = parent.owner
        }

        /// Leaving the field shows what's in use, in case the two drifted apart while typing.
        func controlTextDidEndEditing(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox, box.stringValue != parent.text else { return }
            box.stringValue = parent.text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox else { return }
            parent.text = box.stringValue
            // Typing means a new ID: close the list so it doesn't cover the row. Only the cell
            // reports and closes the list; the control's own accessibility calls do nothing.
            if let cell = box.cell, cell.isAccessibilityExpanded() { cell.setAccessibilityExpanded(false) }
        }

        func comboBoxSelectionDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox, box.indexOfSelectedItem >= 0,
                  let picked = box.objectValueOfSelectedItem as? String else { return }
            // The box writes the item's text after this call; set ours once it has.
            DispatchQueue.main.async { [weak self] in
                if box.cell?.isAccessibilityExpanded() != true { Self.deselect(box) }
                box.stringValue = picked
                self?.parent.text = picked
            }
        }

        func comboBoxWillDismiss(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox else { return }
            DispatchQueue.main.async { Self.deselect(box) }
        }

        /// So picking the same item again still fills the field. Only with the list closed: the
        /// arrow keys move on from the selected item (0.10.1, R3-05: they never got past the second).
        private static func deselect(_ box: NSComboBox) {
            guard box.indexOfSelectedItem >= 0 else { return }
            let shown = box.stringValue
            box.deselectItem(at: box.indexOfSelectedItem)   // also empties the field
            box.stringValue = shown
        }
    }
}
