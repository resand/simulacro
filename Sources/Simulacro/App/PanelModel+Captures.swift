import AppKit

/// Screenshots, recordings and GIFs.
extension PanelModel {
    func screenshot() {
        let url = Simctl.outputURL("png")
        Simctl.run(["io", "booted", "screenshot", url.path]) { status, _, stderr in
            // Frame, background and proportion from Settings ▸ Captures; the plain file stays if drawing fails.
            let framed = status != 0 || Frame.apply(.saved, to: url)
            self.finished(url, status, stderr)
            if !framed { self.error = L("panel.couldnt_frame_the_screenshot") }  // after it: a capture done clears the error
        }
    }

    func toggleRecording(gif: Bool = false) {
        if let process = recording {
            process.interrupt()  // simctl closes the file when it receives SIGINT
            recording = nil
        } else {
            let url = Simctl.outputURL("mp4")
            recordingFile = url
            let process = Simctl.run(["io", "booted", "recordVideo", "--codec", "h264", url.path]) {
                // If another recording is already running, do not clobber it.
                if self.recordingFile == url { self.recording = nil }
                let status = $0
                let stderr = $2
                guard FileManager.default.fileExists(atPath: url.path) else { return self.finished(url, status, stderr) }
                let options = Frame.Options.saved
                if !options.plain { self.busy = L("panel.framing_video") }
                Task {
                    // Same frame, background and proportion as the screenshots; the plain recording stays if it fails.
                    let framed = await Frame.apply(options, toVideo: url)
                    await MainActor.run {
                        self.busy = ""
                        if gif { self.convertToGIF(url) } else { self.finished(url, status, stderr) }
                        if !framed { self.error = L("panel.couldnt_frame_the_video") }
                    }
                }
            }
            recording = process
        }
    }

    func convertToGIF(_ video: URL) {
        busy = L("panel.creating_gif")
        Task {
            let gif = await GIF.make(from: video)
            await MainActor.run {
                self.busy = ""
                if let gif {
                    try? FileManager.default.removeItem(at: video)
                    self.finished(gif, 0, "")
                } else {
                    self.finished(video, 0, "")
                    self.error = L("panel.couldnt_create_the_gif_the")
                }
            }
        }
    }

    // Finder is not opened: it would come to the front, and the panel only shows with Device Hub in front.
    func finished(_ url: URL, _ status: Int32, _ stderr: String) {
        if FileManager.default.fileExists(atPath: url.path) {
            error = ""
            saved = url
            if url.pathExtension == "png", Prefs.copyShots, let image = NSImage(contentsOf: url) {  // ready to paste
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if self.saved == url { self.saved = nil } }
        } else {
            error = stderr.isEmpty ? String(format: L("panel.simctl_exited_with_code_d"), status) : stderr
        }
    }
}
