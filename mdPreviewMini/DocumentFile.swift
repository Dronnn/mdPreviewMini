import Foundation

/// The file of a document: keeps the last good text, writes safely and reports changes made by other apps.
final class DocumentFile {
    /// Tells whether the file is still the one that was read or written last.
    struct Version: Equatable {
        let date: Date?, size: Int?
    }

    let url: URL
    /// Text that was read or written last.
    private(set) var text = ""
    private(set) var version: Version?
    /// A failed write has cut the file, the full text is only in memory.
    private(set) var isDamaged = false

    private var encoding = String.Encoding.utf8
    private var watcher: DispatchSourceFileSystemObject?
    private var pendingReport: Timer?

    init(url: URL) throws {
        self.url = url
        try reload()
    }

    /// Nil if there is no file.
    var diskVersion: Version? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return Version(date: attributes[.modificationDate] as? Date, size: attributes[.size] as? Int)
    }

    // MARK: - Reading and writing

    func reload() throws {
        let current = diskVersion
        (text, encoding) = try decode(Data(contentsOf: url))
        version = current
    }

    private func decode(_ data: Data) throws -> (String, String.Encoding) {
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        var text: NSString?
        let encoding = NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false],
                                               convertedString: &text, usedLossyConversion: nil)
        guard let text else { throw CocoaError(.fileReadUnknownStringEncoding, userInfo: [NSURLErrorKey: url]) }
        return (text as String, String.Encoding(rawValue: encoding))
    }

    /// Writes in place, so the file keeps its tags, permissions and links.
    func write(_ newText: String) throws {
        let newEncoding = newText.canBeConverted(to: encoding) ? encoding : .utf8
        let old = diskVersion
        do {
            try newText.write(to: url, atomically: false, encoding: newEncoding)
        } catch {
            // The failed write may have cut the file, put the last good text back.
            if isDamaged || diskVersion != old {
                isDamaged = true
                do { try text.write(to: url, atomically: false, encoding: encoding) } catch { throw DamagedFile() }
                isDamaged = false
                version = diskVersion
            }
            throw error
        }
        isDamaged = false
        version = diskVersion
        text = newText
        encoding = newEncoding
    }

    /// Takes what is on the disk, even if it is damaged. Keeps the last good text if the file cannot be read.
    func revert() {
        isDamaged = false
        try? reload()
    }

    private struct DamagedFile: LocalizedError {
        let errorDescription: String? = "The file could not be saved and is damaged on disk"
        let recoverySuggestion: String? = "This window has the only full copy of the text. Copy it to another place before closing."
    }

    // MARK: - Watching

    /// Does nothing if the file is being watched already.
    func watch(_ onChange: @escaping () -> Void) {
        guard watcher == nil else { return }
        let descriptor = Darwin.open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let event = watcher?.data else { return }
            if !event.isDisjoint(with: [.delete, .rename]) {
                // Many apps replace the file with a new one, watch that one instead.
                watcher?.cancel()
                watcher = nil
            }
            report(to: onChange)
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    /// Several changes in a row are reported together.
    private func report(to onChange: @escaping () -> Void) {
        guard pendingReport == nil else { return }
        pendingReport = .scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pendingReport = nil
                self?.watch(onChange)
                onChange()
            }
        }
    }

    func stopWatching() {
        watcher?.cancel()
        watcher = nil
        pendingReport?.invalidate()
        pendingReport = nil
    }
}
