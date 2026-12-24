import Foundation

/// The Inspector: what the app shows, and the code behind a point of it.
extension PanelModel {
    /// Every half second, with the mode on: was something new touched?
    func readTouch() {
        // The switch lives in the monitor window: if it closes, there is no way left to turn the mode off.
        if inspecting, networkWindow?.isVisible != true { inspecting = false }
        guard inspecting, let fresh = TouchInfo.read(), fresh.id != touch?.id else { return }
        show(fresh, whole: false)
    }

    /// The Refresh button: a new reading, and what was learned from the app's binary is forgotten first, so the
    /// files and lines are right after the app was rebuilt.
    func refreshInspector() {
        sources = [:]
        searched = []
        Source.forget()
        inspect()
    }

    /// Asks the app what is at a point of its screen, without a touch and without the mode that holds touches
    /// back. `whole`: on the Inspector's own account, to say which code the screen is made of; nothing is outlined
    /// on the app then.
    func inspectPoint(_ x: Double, _ y: Double, whole: Bool = false) {
        guard !inspecting, !recordingFlow, flowProcess == nil else { return }
        readings += 1
        DispatchQueue.global().async {
            let fresh = TouchInfo.ask("\(Int(x)) \(Int(y))" + (whole ? " quiet" : ""))
            DispatchQueue.main.async {
                self.readings -= 1
                guard let fresh else {
                    // The code on show is of the screen before: none is better than another's.
                    if whole, !self.inspecting { self.touch = nil }
                    return
                }
                self.show(fresh, whole: whole)
                self.touchClicked = !whole
            }
        }
    }

    func show(_ fresh: TouchInfo, whole: Bool) {
        touch = fresh
        touchWhole = whole
        touchClicked = false
        mentions = []
        // Finding the files takes a while (the app's symbols, one `atos` per reference): off the main thread,
        // several at once, and each one is shown as soon as it is known.
        let pending = Array(Set(fresh.references.map(\.ref)).subtracting(searched))
        DispatchQueue.global().async {
            DispatchQueue.concurrentPerform(iterations: pending.count) { index in
                let ref = pending[index]
                let location = Source.locate(ref, images: fresh.images)
                DispatchQueue.main.async {
                    self.sources[ref] = location
                    self.searched.insert(ref)
                }
            }
            // Queued after the results above. The files just found say where the project lives: search it.
            DispatchQueue.main.async {
                let known = self.sources
                DispatchQueue.global().async {
                    let found = whole ? [] : fresh.mentions { known[$0] }
                    DispatchQueue.main.async { if self.touch?.id == fresh.id { self.mentions = found } }
                }
            }
        }
    }

    /// Called every second and a half while the Inspector is on screen: asks the app what it shows and takes a new
    /// reading (with its screenshot) only when that changed. Quiet when nobody answers, and it stays out of the way
    /// of what also sends commands to the app: inspecting on tap, recording a flow and running one.
    func inspectIfChanged() {
        guard !watchingScreen, readings == 0, !inspecting, !recordingFlow, flowProcess == nil, screen != nil else { return }
        watchingScreen = true
        DispatchQueue.global().async {
            let answer = ScreenInfo.capture()
            DispatchQueue.main.async {
                self.watchingScreen = false
                guard let answer, let old = self.screen, answer.elements != old.elements else { return }
                self.inspect()
                self.readingAnother = answer.isAnother(than: old)
            }
        }
    }

    func inspect() {
        screenNote = ""
        readings += 1
        DispatchQueue.global().async {
            let answer = ScreenInfo.capture()
            // Right after the answer, so the screenshot shows the same screen the elements describe.
            let shot = answer == nil ? nil : Audit.screenshot()
            let contrast = shot.map { Audit.contrast(answer?.elements ?? [], in: $0) } ?? []
            DispatchQueue.main.async {
                if let answer { self.screen = answer } else { self.screenNote = L(ScreenInfo.noAnswer) }
                // Which code this screen is made of, without anyone touching it: asked at its middle. It replaces
                // what was picked on the screen before, which this reading may no longer show.
                if let answer, !self.inspecting {
                    let frames = answer.elements.compactMap { Audit.rect($0.frame) }
                    let (width, height) = (frames.map(\.maxX).max() ?? 400, frames.map(\.maxY).max() ?? 800)
                    self.inspectPoint(width / 2, height / 2, whole: true)
                }
                if answer != nil { self.screenShot = shot }
                self.contrastIssues = contrast
                self.readings -= 1  // last: the code asked for above counts as part of this reading
            }
        }
    }
}
