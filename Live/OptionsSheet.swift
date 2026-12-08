import AppKit

/// The "Screen Saver Options..." sheet: sound level, volume and how often "Silent Night" plays.
final class OptionsSheet: NSObject {
    private let bundle: Bundle
    private let window: NSWindow
    private let soundPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let volumeSlider = NSSlider(value: 40, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let volumeLabel = NSTextField(labelWithString: "40%")
    private let nightPopup = NSPopUpButton(frame: .zero, pullsDown: false)

    init(bundle: Bundle) {
        self.bundle = bundle
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 250), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.title = "Scottish Christmas Live"

        soundPopup.addItems(withTitles: ["Off", "Effects only", "Effects and ambience", "Everything (adds Silent Night)"])
        nightPopup.addItems(withTitles: ["Every journey", "Every other journey"])
        volumeSlider.target = self; volumeSlider.action = #selector(volumeChanged)
        volumeSlider.isContinuous = true
        volumeSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        volumeLabel.alignment = .right
        volumeLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true

        let o = SoundOptions.load(from: bundle)
        soundPopup.selectItem(at: o.level)
        volumeSlider.integerValue = o.volume; volumeChanged()
        nightPopup.selectItem(at: o.everyOtherJourney ? 1 : 0)

        func row(_ title: String, _ control: NSView) -> NSStackView {
            let label = NSTextField(labelWithString: title)
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 90).isActive = true
            let r = NSStackView(views: [label, control])
            r.orientation = .horizontal; r.spacing = 10; r.alignment = .centerY
            return r
        }
        let volumeRow = NSStackView(views: [volumeSlider, volumeLabel])
        volumeRow.orientation = .horizontal; volumeRow.spacing = 8

        let note = NSTextField(wrappingLabelWithString: "Sound is made entirely in code: sleigh bells that follow Santa, a chime as each present lands, robins, winter wind that changes with the scenery, and Silent Night on a music box. It plays on your main display only, and never in the small preview.")
        note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 380

        let ok = NSButton(title: "OK", target: self, action: #selector(accept))
        ok.keyEquivalent = "\r"
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, ok])
        buttons.orientation = .horizontal; buttons.spacing = 10; buttons.distribution = .fill

        let stack = NSStackView(views: [row("Sound", soundPopup), row("Volume", volumeRow), row("Silent Night", nightPopup), note, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.setCustomSpacing(18, after: stack.views[2])
        stack.setCustomSpacing(18, after: note)
        stack.translatesAutoresizingMaskIntoConstraints = false
        buttons.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    var sheet: NSWindow { window }

    @objc private func volumeChanged() { volumeLabel.stringValue = "\(volumeSlider.integerValue)%" }

    @objc private func accept() {
        SoundOptions(level: soundPopup.indexOfSelectedItem, volume: volumeSlider.integerValue, everyOtherJourney: nightPopup.indexOfSelectedItem == 1).save(to: bundle)
        close()
    }
    @objc private func cancel() { close() }

    private func close() {
        if let parent = window.sheetParent { parent.endSheet(window) } else { window.orderOut(nil) }
    }
}
