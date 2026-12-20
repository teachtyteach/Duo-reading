import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// Reads the book aloud with the best voice on the phone. Each word lights up as it's spoken,
/// pages turn by themselves, and it keeps going with the phone folded or locked.
@MainActor
final class Narrator: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isActive = false
    @Published private(set) var isPlaying = false
    @Published var rate: Double = UserDefaults.standard.object(forKey: "narratorRate") as? Double ?? 1.0 {
        didSet { UserDefaults.standard.set(rate, forKey: "narratorRate") }
    }

    /// The paragraph being read and the word within it, for the listening stand.
    @Published private(set) var spokenText = ""
    @Published private(set) var spokenRange: NSRange?

    weak var session: ReaderSession?
    private let synth = AVSpeechSynthesizer()
    private var offsets: [ObjectIdentifier: Int] = [:]
    private var texts: [ObjectIdentifier: String] = [:]
    private var currentBase = 0
    private var lastID: ObjectIdentifier?
    private var chapter = 0
    private var remoteReady = false

    override init() {
        super.init()
        synth.delegate = self
    }

    // MARK: - Controls

    func toggle() {
        if !isActive {
            guard let session else { return }
            let visible = session.pages?.visibleRange()
            start(chapter: visible?.chapter ?? session.book.position.chapter,
                  offset: visible?.start ?? session.book.position.offset)
        } else if isPlaying {
            synth.pauseSpeaking(at: .word)
            isPlaying = false
            updateNowPlaying()
        } else {
            synth.continueSpeaking()
            isPlaying = true
            updateNowPlaying()
        }
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        offsets.removeAll()
        lastID = nil
        isActive = false
        isPlaying = false
        session?.pages?.showSpoken(chapter: chapter, range: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Jumps a paragraph forward or back.
    func skip(forward: Bool) {
        guard let session, isActive else { return }
        let text = session.chapterText(chapter) as NSString
        if forward {
            let next = text.range(of: "\n", options: [], range: NSRange(location: min(currentBase, text.length), length: text.length - min(currentBase, text.length)))
            if next.location == NSNotFound { finishedChapter() } else { start(chapter: chapter, offset: next.location + 1) }
        } else {
            let before = max(0, currentBase - 2)
            let prev = text.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: before))
            start(chapter: chapter, offset: prev.location == NSNotFound ? 0 : prev.location + 1)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func setRate(_ value: Double) {
        rate = value
        guard isActive, let session else { return }
        // Restart from where the voice is, at the new speed.
        let here = session.book.position
        start(chapter: chapter, offset: max(here.offset, 0))
    }

    func start(chapter: Int, offset: Int) {
        guard let session, !session.isPDF, session.chapters.indices.contains(chapter) else { return }
        synth.stopSpeaking(at: .immediate)
        offsets.removeAll()
        texts.removeAll()
        lastID = nil
        self.chapter = chapter
        activateAudio()
        setUpRemote()

        let text = session.chapterText(chapter) as NSString
        let voice = Speaker.bestVoice()
        let speed = Speaker.speechRate(rate)
        var location = min(max(0, offset), text.length)
        var count = 0
        while location < text.length {
            let newline = text.range(of: "\n", options: [], range: NSRange(location: location, length: text.length - location))
            let end = newline.location == NSNotFound ? text.length : newline.location
            let piece = text.substring(with: NSRange(location: location, length: end - location))
            if Self.isSpeakable(piece) {
                let u = AVSpeechUtterance(string: piece)
                u.voice = voice
                u.rate = speed
                u.prefersAssistiveTechnologySettings = false
                u.postUtteranceDelay = piece.count < 80 ? 0.55 : 0.28
                offsets[ObjectIdentifier(u)] = location
                texts[ObjectIdentifier(u)] = piece
                lastID = ObjectIdentifier(u)
                synth.speak(u)
                count += 1
            }
            location = end + 1
        }
        isActive = true
        isPlaying = true
        updateNowPlaying()
        if count == 0 { finishedChapter() }
    }

    private static func isSpeakable(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "\u{200B}\u{FFFC}⁂ ").union(.whitespacesAndNewlines))
        return !t.isEmpty && !Roman.isNumeralLike(t)
    }

    private func finishedChapter() {
        guard let session else { stop(); return }
        if chapter + 1 < session.chapterCount {
            start(chapter: chapter + 1, offset: 0)
        } else {
            stop()
        }
    }

    // MARK: - Following along

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.spoke(id, range: characterRange) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.began(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }

    private func spoke(_ id: ObjectIdentifier, range: NSRange) {
        guard let base = offsets[id] else { return }
        spokenRange = range
        session?.pages?.showSpoken(chapter: chapter, range: NSRange(location: base + range.location, length: range.length))
    }

    private func began(_ id: ObjectIdentifier) {
        guard let base = offsets[id] else { return }
        currentBase = base
        spokenText = texts[id] ?? ""
        spokenRange = nil
        session?.narratorReached(chapter: chapter, offset: base)
    }

    private func finished(_ id: ObjectIdentifier) {
        offsets[id] = nil
        texts[id] = nil
        if id == lastID {
            lastID = nil
            session?.pages?.showSpoken(chapter: chapter, range: nil)
            finishedChapter()
        }
    }

    // MARK: - Audio and lock screen

    private func activateAudio() {
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .spokenAudio, options: [])
        try? audio.setActive(true)
    }

    private func setUpRemote() {
        guard !remoteReady else { return }
        remoteReady = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == false { self?.toggle() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == true { self?.toggle() } }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let session else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: session.book.title,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if !session.book.author.isEmpty { info[MPMediaItemPropertyArtist] = session.book.author }
        if let cover = session.store.coverImage(for: session.book) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
