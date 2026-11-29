import SwiftUI
import AVKit
import UIKit

// MARK: - Active Audio & Bluetooth Route Tracker
@Observable
@MainActor
public final class AudioRouteTracker {
    public static let shared = AudioRouteTracker()

    public var currentDeviceName: String = "Динамик iPhone"
    public var currentDeviceIcon: String = "iphone"
    public var isBluetoothOrAirPlay: Bool = false

    private init() {
        updateRoute()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
    }

    @objc private func handleRouteChange(notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.updateRoute()
        }
    }

    public func updateRoute() {
        let route = AVAudioSession.sharedInstance().currentRoute
        guard let output = route.outputs.first else {
            currentDeviceName = "Динамик iPhone"
            currentDeviceIcon = "iphone"
            isBluetoothOrAirPlay = false
            return
        }

        let portType = output.portType
        let portName = output.portName

        switch portType {
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            isBluetoothOrAirPlay = true
            currentDeviceName = portName
            let lower = portName.lowercased()
            if lower.contains("max") {
                currentDeviceIcon = "airpodsmax"
            } else if lower.contains("pro") {
                currentDeviceIcon = "airpodspro"
            } else if lower.contains("airpod") {
                currentDeviceIcon = "airpods"
            } else if lower.contains("beats") {
                currentDeviceIcon = "beats.headphones"
            } else {
                currentDeviceIcon = "headphones"
            }

        case .airPlay:
            isBluetoothOrAirPlay = true
            currentDeviceName = portName
            currentDeviceIcon = "airplayaudio"

        case .headphones:
            isBluetoothOrAirPlay = true
            currentDeviceName = portName.isEmpty ? "Наушники" : portName
            currentDeviceIcon = "headphones"

        case .builtInSpeaker, .builtInReceiver:
            isBluetoothOrAirPlay = false
            currentDeviceName = "Динамик iPhone"
            currentDeviceIcon = "iphone"

        default:
            isBluetoothOrAirPlay = false
            currentDeviceName = portName.isEmpty ? "Динамик iPhone" : portName
            currentDeviceIcon = "speaker.wave.2.fill"
        }
    }
}

// MARK: - Full Player Overlay, Synced Lyrics Engine, Lyrics Context Menu, Queue Sheet & 10-Band Equalizer
// Port of src/components/FullPlayerOverlay.jsx, src/components/LyricsContextMenu.jsx & src/components/EqualizerModal.jsx

public enum FullPlayerCenterStageMode: String, CaseIterable, Identifiable {
    case song = "Песня"
    case lyrics = "Текст"

    public var id: String { rawValue }
}

public struct FullPlayerOverlayView: View {
    @Bindable var player: AudioPlayerManager
    @Binding var isPresented: Bool
    var onOpenArtist: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var stageMode: FullPlayerCenterStageMode = .song
    @State private var isLyricsConfigOpen: Bool = false
    @State private var isQueueOpen: Bool = false
    @State private var isQuoteCardPresented: Bool = false
    @State private var quoteCardLines: [String] = []
    @State private var quoteCardCoverImage: UIImage? = nil
    @State private var isScrubbing: Bool = false
    @State private var scrubTime: TimeInterval = 0
    @State private var dragDismissOffset: CGFloat = 0
    @State private var routeTracker = AudioRouteTracker.shared

    private func openQuoteCard(with text: String) {
        let rawLines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !rawLines.isEmpty else { return }
        quoteCardLines = rawLines

        if let coverUrl = player.currentTrack?.effectiveCoverUrl {
            if let cached = ImageCacheManager.shared.get(for: coverUrl) {
                quoteCardCoverImage = cached
            } else {
                Task {
                    let img = await ImageCacheManager.shared.load(url: coverUrl)
                    await MainActor.run {
                        quoteCardCoverImage = img
                    }
                }
            }
        } else {
            quoteCardCoverImage = nil
        }
        isQuoteCardPresented = true
    }

    private var safeTopInset: CGFloat {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first
        let top = window?.safeAreaInsets.top ?? 0
        return top > 0 ? top : 54
    }

    private var safeBottomInset: CGFloat {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first
        let bottom = window?.safeAreaInsets.bottom ?? 0
        return bottom > 0 ? bottom : 34
    }

    public var body: some View {
        let track = player.currentTrack
        let palette = track?.palette ?? .defaultPalette
        let totalDuration = max(1, player.duration > 0 ? player.duration : (track?.duration ?? 1))

        GeometryReader { geo in
            let screenHeight = geo.size.height
            let screenWidth = geo.size.width
            let safeTop = safeTopInset
            let safeBottom = safeBottomInset

            // Dynamic responsive dimensions for all iPhone resolutions (iPhone 11 to 17 Pro Max)
            let isCompact = screenHeight < 780      // iPhone SE
            let isMedium = screenHeight < 860       // iPhone 11 Pro, 12, 13, 14, 15 Pro, 17 Pro
            let coverPadding: CGFloat = isCompact ? 60 : (isMedium ? 54 : 48)
            let maxCoverWidth = screenWidth - coverPadding
            let availableHeight = screenHeight - (safeTop + safeBottom + 270)
            let coverSize: CGFloat = max(175, min(maxCoverWidth, min(availableHeight, isCompact ? 230 : (isMedium ? 275 : 310))))

            let dockSpacing: CGFloat = isCompact ? 10 : (isMedium ? 12 : 15)
            let playBtnSize: CGFloat = isCompact ? 58 : 64

            ZStack {
                // Pure transparent obsidian background (independent of cover art)
                Color.amyBackground.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Top Bar: Non-overlapping layout with Circular Down Arrow + Centered Liquid Glass Switcher + Right Action Controls
                    HStack(alignment: .center, spacing: 8) {
                        // 1. Left Dismiss: Circular Down Arrow (No text)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            isPresented = false
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .contentShape(Circle())
                        }
                        .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle()))
                        .zIndex(50)

                        Spacer(minLength: 4)

                        // 2. Active Audio / Bluetooth Route Indicator (Tapping opens AirPlay / Bluetooth picker)
                        ZStack {
                            HStack(spacing: 6) {
                                Image(systemName: routeTracker.currentDeviceIcon)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(routeTracker.isBluetoothOrAirPlay ? Color(hex: "#007AFF") : .white.opacity(0.85))

                                Text(routeTracker.currentDeviceName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .amyLiquidGlass(
                                in: Capsule(),
                                tint: routeTracker.isBluetoothOrAirPlay ? Color(hex: "#007AFF").opacity(0.22) : nil,
                                interactive: true
                            )

                            // Invisible AirPlay picker button overlay so tapping opens route selector
                            AirPlayRoutePickerButton()
                                .frame(height: 36)
                                .opacity(0.015)
                        }
                        .frame(maxWidth: 220)

                        Spacer(minLength: 4)

                        // 3. Right Action Controls (Quote Card Maker & Lyrics Settings when in lyrics mode)
                        Group {
                            if stageMode == .lyrics {
                                HStack(spacing: 8) {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        let textToQuote: String = {
                                            let lines = player.currentLyrics.lines
                                            let isGenius = player.settings.preferredLyricsSource == .genius || player.currentLyrics.source.localizedCaseInsensitiveContains("Genius")
                                            if !lines.isEmpty {
                                                if isGenius {
                                                    return lines.prefix(4).map { $0.text }.joined(separator: "\n")
                                                }
                                                let offsetMs = player.currentTrackLyricsOffsetMs()
                                                if let activeIdx = LyricsService.activeLyricIndex(in: lines, currentTime: player.currentTime, offsetMs: offsetMs), activeIdx < lines.count {
                                                    return lines[activeIdx].text
                                                }
                                                return lines.prefix(2).map { $0.text }.joined(separator: "\n")
                                            }
                                            return player.currentLyrics.plainText
                                        }()
                                        openQuoteCard(with: textToQuote)
                                    } label: {
                                        Image(systemName: "photo.badge.plus")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 42, height: 42)
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle()))

                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        isLyricsConfigOpen = true
                                    } label: {
                                        Image(systemName: "textformat.size")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 42, height: 42)
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle()))
                                }
                            } else {
                                Color.clear
                                    .frame(width: 42, height: 42)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity)

                    // Center Stage: Cover Art vs Synced Lyrics Engine
                    if stageMode == .song {
                        Spacer(minLength: 6)

                        AmyAsyncImage(url: track?.effectiveCoverUrl) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            LinearGradient(
                                colors: [Color(hex: palette.line), Color(hex: palette.base)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        }
                        .frame(width: coverSize, height: coverSize)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .scaleEffect(player.isPlaying ? (1.0 + player.audioEnergy.bass * 0.035) : 0.95)
                        .shadow(
                            color: Color(hex: palette.line).opacity(player.settings.fullPlayerGlowEnabled ? 0.55 : 0.25),
                            radius: 32,
                            y: 14
                        )
                        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: player.isPlaying)
                        .onTapGesture {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                stageMode = .lyrics
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 35)
                                .onEnded { val in
                                    if val.translation.width < -50 {
                                        player.next()
                                    } else if val.translation.width > 50 {
                                        player.previous()
                                    }
                                }
                        )

                        Spacer(minLength: 8)
                    } else {
                        SyncedLyricsStageView(
                            player: player,
                            palette: palette,
                            onOpenLyricsSettings: { isLyricsConfigOpen = true },
                            onGenerateQuoteCard: { selectedText in openQuoteCard(with: selectedText) }
                        )
                        .frame(maxHeight: .infinity)
                    }

                    // Bottom Controls Dock
                    VStack(spacing: dockSpacing) {
                        // Track Title, Artist Chips & Menu
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track?.title ?? "Нет трека")
                                    .font(.system(size: isCompact ? 20 : 22, weight: .black))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                let artistsList: [ArtistRef] = {
                                    if let arr = track?.artists, !arr.isEmpty {
                                        return arr
                                    }
                                    if let single = track?.artist, !single.isEmpty {
                                        return [ArtistRef(name: single)]
                                    }
                                    return []
                                }()

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(artistsList) { artistRef in
                                            Button {
                                                let targetArtistId = track?.uploaderId ?? artistRef.id
                                                onOpenArtist(targetArtistId)
                                            } label: {
                                                HStack(spacing: 6) {
                                                    ArtistChipAvatarView(
                                                        artistName: artistRef.name,
                                                        fallbackAvatarUrl: artistRef.avatarUrl
                                                    )
                                                    Text(artistRef.name)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundStyle(.white.opacity(0.85))
                                                }
                                                .padding(.vertical, 3)
                                                .padding(.horizontal, 7)
                                                .background(Color.white.opacity(0.08), in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if let track {
                                Menu {
                                    TrackNativeContextMenuItems(track: track, player: player, onOpenArtist: onOpenArtist)
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 18, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                            }
                        }

                        // Native Apple Media Scrubber (Safari Video & Control Center Style)
                        AppleMediaScrubberView(
                            currentTime: player.currentTime,
                            duration: totalDuration,
                            isScrubbing: $isScrubbing,
                            scrubTime: $scrubTime,
                            onCommit: { target in
                                player.seek(to: target)
                            }
                        )

                        // Main Transport Row: Dislike, Prev, Play/Pause, Next, Like
                        HStack(alignment: .center) {
                            Button {
                                if let track { player.dislikeTrack(track) }
                            } label: {
                                Image(systemName: "hand.thumbsdown.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle()))

                            Spacer()

                            Button {
                                player.previous()
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                            }
                            .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle()))

                            Spacer()

                            Button {
                                player.togglePlay()
                            } label: {
                                ZStack {
                                    if player.isLoading {
                                        ProgressView().tint(.black)
                                    } else {
                                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: isCompact ? 22 : 24, weight: .black))
                                            .foregroundStyle(.black)
                                            .offset(x: player.isPlaying ? 0 : 2)
                                    }
                                }
                                .frame(width: playBtnSize, height: playBtnSize)
                            }
                            .buttonStyle(
                                AppleLiquidGlassButtonStyle(
                                    shape: Circle(),
                                    tintColor: Color(hex: player.settings.themePreset.primaryHex),
                                    isFilledAccent: true,
                                    scaleOnPress: 0.92
                                )
                            )

                            Spacer()

                            Button {
                                player.next()
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                            }
                            .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle()))

                            Spacer()

                            Button {
                                if let track { player.toggleLike(track) }
                            } label: {
                                let liked = player.isLiked(track)
                                Image(systemName: liked ? "heart.fill" : "heart")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(liked ? Color(hex: "#FF3B30") : .white.opacity(0.70))
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle(), tintColor: player.isLiked(track) ? Color(hex: "#FF3B30").opacity(0.30) : nil))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 2)

                        // Bottom Utility Row: Repeat, AirPlay, Lyrics Toggle (Center), Queue, Shuffle
                        HStack(alignment: .center) {
                            Button {
                                player.cycleRepeatMode()
                            } label: {
                                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(player.repeatMode != .off ? .white : .white.opacity(0.55))
                                    .frame(width: 42, height: 42)
                            }
                            .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle(), tintColor: player.repeatMode != .off ? Color(hex: player.settings.themePreset.primaryHex).opacity(0.35) : nil))

                            Spacer()

                            AirPlayRoutePickerButton()
                                .frame(width: 22, height: 22)
                                .frame(width: 42, height: 42)
                                .amyLiquidGlass(in: Circle(), interactive: true)

                            Spacer()

                            // Center Lyrics Toggle Button (shows lyrics on tap, shows cover on second tap)
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                    stageMode = (stageMode == .lyrics) ? .song : .lyrics
                                }
                            } label: {
                                Image(systemName: stageMode == .lyrics ? "quote.bubble.fill" : "quote.bubble")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(stageMode == .lyrics ? .white : .white.opacity(0.70))
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(AppleLiquidGlassButtonStyle(
                                shape: Circle(),
                                tintColor: stageMode == .lyrics ? Color(hex: player.settings.themePreset.primaryHex).opacity(0.40) : nil,
                                isFilledAccent: stageMode == .lyrics
                            ))

                            Spacer()

                            Button {
                                isQueueOpen = true
                            } label: {
                                Image(systemName: "music.note.list")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.70))
                                    .frame(width: 42, height: 42)
                            }
                            .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle()))

                            Spacer()

                            Button {
                                player.toggleShuffle()
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(player.isShuffleEnabled ? .white : .white.opacity(0.55))
                                    .frame(width: 42, height: 42)
                            }
                            .buttonStyle(AppleLiquidGlassButtonStyle(shape: Circle(), tintColor: player.isShuffleEnabled ? Color(hex: player.settings.themePreset.primaryHex).opacity(0.35) : nil))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 22)
                    .padding(.bottom, max(safeBottom, 16) + 4)
                }
                .frame(width: screenWidth)
            }
        }
        .ignoresSafeArea()
        .sheet(isPresented: $isLyricsConfigOpen) {
            LyricsSettingsMenuSheet(player: player)
                .presentationDetents([.fraction(0.82), .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isQueueOpen) {
            QueueBottomSheetView(player: player)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isQuoteCardPresented) {
            LyricCardModalView(
                track: player.currentTrack,
                initialLines: quoteCardLines,
                coverImage: quoteCardCoverImage
            )
            .presentationDetents([.fraction(0.88), .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func formatTime(_ secs: TimeInterval) -> String {
        guard secs.isFinite && secs >= 0 else { return "0:00" }
        let s = Int(secs.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Native Apple Media Scrubber (Safari Video & Control Center Style)
// MARK: - Native Apple Media Scrubber (Safari Video & Control Center Style)
public struct AppleMediaScrubberView: View {
    public let currentTime: TimeInterval
    public let duration: TimeInterval
    @Binding public var isScrubbing: Bool
    @Binding public var scrubTime: TimeInterval
    public let onCommit: (TimeInterval) -> Void

    @State private var showRemainingTime: Bool = true
    @State private var localDragProgress: CGFloat? = nil

    public var body: some View {
        let safeDuration = max(1.0, duration)
        // Instant 120Hz drag tracking: localDragProgress eliminates timer updates and prevents jitter
        let progress: CGFloat = {
            if let drag = localDragProgress {
                return min(max(0.0, drag), 1.0)
            } else if isScrubbing {
                return min(max(0.0, CGFloat(scrubTime / safeDuration)), 1.0)
            } else {
                return min(max(0.0, CGFloat(currentTime / safeDuration)), 1.0)
            }
        }()

        let activeTime = safeDuration * Double(progress)

        VStack(spacing: 8) {
            // Interactive Scrubber Bar
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let height = proxy.size.height
                let currentTrackHeight: CGFloat = isScrubbing ? 9.0 : 4.5
                let thumbDiameter: CGFloat = isScrubbing ? 16.0 : 7.0
                let currentProgressX = min(max(0.0, width * progress), width)

                ZStack(alignment: .leading) {
                    // 1. Inactive Background Track (Translucent pill)
                    Capsule()
                        .fill(Color.white.opacity(0.20))
                        .frame(height: currentTrackHeight)
                        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: currentTrackHeight)

                    // 2. Active Elapsed Track (Solid white pill - follows finger with 0ms delay)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: currentProgressX, height: currentTrackHeight)
                        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: currentTrackHeight)

                    // 3. Apple Scrubber Thumb Knob (Centered on progress point so diameter expansion never shifts its center)
                    Circle()
                        .fill(Color.white)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .shadow(color: Color.black.opacity(isScrubbing ? 0.35 : 0.15), radius: isScrubbing ? 4 : 2, x: 0, y: 1)
                        .position(x: min(max(thumbDiameter / 2, currentProgressX), width - thumbDiameter / 2), y: height / 2)
                        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: thumbDiameter)
                }
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            let clamped = min(max(0.0, val.location.x / width), 1.0)
                            localDragProgress = clamped
                            scrubTime = safeDuration * Double(clamped)

                            if !isScrubbing {
                                isScrubbing = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                        }
                        .onEnded { val in
                            let clamped = min(max(0.0, val.location.x / width), 1.0)
                            let finalTarget = safeDuration * Double(clamped)

                            localDragProgress = nil
                            onCommit(finalTarget)
                            isScrubbing = false
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                )
            }
            .frame(height: 32)

            // Timestamps: Left Elapsed, Right Remaining (tap to toggle duration)
            HStack {
                Text(formatTime(activeTime))

                Spacer()

                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    showRemainingTime.toggle()
                } label: {
                    if showRemainingTime {
                        let remaining = max(0.0, safeDuration - activeTime)
                        Text("-\(formatTime(remaining))")
                    } else {
                        Text(formatTime(safeDuration))
                    }
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.60))
        }
    }

    private func formatTime(_ secs: TimeInterval) -> String {
        guard secs.isFinite && secs >= 0 else { return "0:00" }
        let s = Int(secs.rounded())
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Synced Lyrics Stage (4 Styles: Blur, Scale, Normal, Braccato Word Sweep + 3-Dot Intro)

public struct SyncedLyricsStageView: View {
    @Bindable var player: AudioPlayerManager
    var palette: TrackPalette
    var onOpenLyricsSettings: () -> Void
    var onGenerateQuoteCard: (String) -> Void

    @State private var expandedAnnotationId: String? = nil
    @State private var expandedGeniusLineId: String? = nil

    public var body: some View {
        let lines = player.currentLyrics.lines
        let isGenius = player.settings.preferredLyricsSource == .genius || player.currentLyrics.source.localizedCaseInsensitiveContains("Genius")
        let effectiveLines: [LyricLine] = {
            if !lines.isEmpty { return lines }
            let plain = player.currentLyrics.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plain.isEmpty else { return [] }
            return LyricsService.parsePlainLyrics(plain, duration: player.currentTrack?.duration ?? 0)
        }()

        ZStack {
            if player.isLyricsLoading {
                loadingView
            } else if effectiveLines.isEmpty {
                emptyLyricsView
            } else {
                lyricsScrollView(lines: effectiveLines, isGenius: isGenius)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: player.settings.lyricsFontSize)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: player.settings.lyricsTextStyle)
        .onChange(of: player.currentTrack?.id) { _, _ in
            expandedAnnotationId = nil
            expandedGeniusLineId = nil
        }
    }

    @ViewBuilder
    private var loadingView: some View {
        ProgressView("Поиск текста (LRCLib / Genius)...")
            .tint(.white)
            .foregroundStyle(.white.opacity(0.65))
    }

    @ViewBuilder
    private var emptyLyricsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 38))
                .foregroundStyle(.white.opacity(0.35))
            Text("Текст для этого трека не найден")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
            Button("Попробовать другой источник") {
                onOpenLyricsSettings()
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
        }
    }

    @ViewBuilder
    private var introDotsView: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { _ in
                Circle()
                    .fill(.white)
                    .frame(width: 10, height: 10)
                    .opacity(0.85)
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func lyricsScrollView(lines: [LyricLine], isGenius: Bool) -> some View {
        let offsetMs = player.currentTrackLyricsOffsetMs()
        let activeIdx = isGenius ? nil : LyricsService.activeLyricIndex(
            in: lines,
            currentTime: player.currentTime,
            offsetMs: offsetMs
        )
        let firstLineTime = lines.first?.time ?? 0
        let showIntroDots = !isGenius && player.currentLyrics.status == .synced && firstLineTime > 2.0 && player.currentTime < firstLineTime

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: isGenius) {
                VStack(alignment: .leading, spacing: 14) {
                    if showIntroDots {
                        introDotsView
                    }

                    if isGenius {
                        geniusLyricsContent(lines: lines)
                    } else {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            lyricRow(line: line, index: index, activeIdx: activeIdx, lines: lines)
                        }
                    }

                    Spacer(minLength: 120)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .onChange(of: activeIdx) { _, newIdx in
                guard !isGenius else { return }
                if let newIdx, newIdx < lines.count {
                    var transaction = Transaction(animation: .easeInOut(duration: 0.28))
                    transaction.disablesAnimations = false
                    withTransaction(transaction) {
                        proxy.scrollTo(lines[newIdx].id, anchor: UnitPoint(x: 0.5, y: 0.36))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func geniusLyricsContent(lines: [LyricLine]) -> some View {
        GeniusLyricsTextView(
            lines: lines,
            annotations: player.currentLyrics.annotations,
            fontSize: player.settings.lyricsFontSize.pointSize,
            accentColor: UIColor(Color(hex: palette.bright)),
            expandedLineId: expandedGeniusLineId,
            onTapLine: { tappedLine in
                expandedGeniusLineId = (expandedGeniusLineId == tappedLine.id) ? nil : tappedLine.id
            },
            onGenerateCard: { selectedText in
                onGenerateQuoteCard(selectedText)
            }
        )
        .padding(.top, 4)
    }

    @ViewBuilder
    private func lyricRow(line: LyricLine, index: Int, activeIdx: Int?, lines: [LyricLine]) -> some View {
        let isActive = (activeIdx == index)
        let distance = abs((activeIdx ?? 0) - index)
        let annId = line.annotationId
        let hasAnnotation = (annId != nil && player.currentLyrics.annotations[annId!] != nil)
        let isExpanded = (expandedAnnotationId == annId && hasAnnotation)

        VStack(alignment: .leading, spacing: 6) {
            if line.hasVerseGap {
                Spacer().frame(height: 18)
            }

            syncedLineView(line: line, isActive: isActive, distance: distance, hasAnnotation: hasAnnotation, annId: annId, lines: lines)

            if hasAnnotation, let annId, let rawAnn = player.currentLyrics.annotations[annId] {
                annotationView(rawAnn: rawAnn, isExpanded: isExpanded)
            }
        }
        .id(line.id)
    }

    @ViewBuilder
    private func syncedLineView(line: LyricLine, isActive: Bool, distance: Int, hasAnnotation: Bool, annId: String?, lines: [LyricLine]) -> some View {
        lyricLineContent(
            line: line,
            isActive: isActive,
            distance: distance,
            hasAnnotation: hasAnnotation
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if hasAnnotation {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    expandedAnnotationId = (expandedAnnotationId == annId) ? nil : annId
                }
            }
            player.seek(to: line.time)
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = line.text
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } label: {
                Label("Скопировать строчку", systemImage: "doc.on.doc")
            }

            Button {
                onGenerateQuoteCard(line.text)
            } label: {
                Label("Создать карточку", systemImage: "photo.badge.plus")
            }

            let artistName = player.currentTrack?.artist ?? ""
            let trackTitle = player.currentTrack?.title ?? ""
            let attribution = [trackTitle, artistName].filter { !$0.isEmpty }.joined(separator: " • ")
            let shareText = attribution.isEmpty ? line.text : "\(line.text)\n\n— \(attribution)"
            ShareLink(item: shareText) {
                Label("Поделиться строчкой", systemImage: "square.and.arrow.up")
            }

            Button {
                let allText = lines.map { $0.text }.joined(separator: "\n")
                UIPasteboard.general.string = allText
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } label: {
                Label("Скопировать весь текст", systemImage: "doc.on.doc.fill")
            }

            Divider()

            Button {
                player.seek(to: line.time)
            } label: {
                Label("Перейти к строчке", systemImage: "play.circle")
            }

            Divider()

            Button {
                onOpenLyricsSettings()
            } label: {
                Label("Настройки текста", systemImage: "gearshape")
            }

            Button {
                Task { await player.loadLyricsForCurrentTrack(forceRefresh: true) }
            } label: {
                Label("Обновить текст", systemImage: "arrow.clockwise")
            }
        }
    }

    @ViewBuilder
    private func annotationView(rawAnn: String, isExpanded: Bool) -> some View {
        let cleanAnn = LyricsService.cleanAnnotationText(rawAnn)
        if !cleanAnn.isEmpty {
            VerticalRevealLayout(progress: isExpanded ? 1.0 : 0.0) {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 3)

                    Text(cleanAnn)
                        .font(.system(size: max(13, player.settings.lyricsFontSize.pointSize * 0.72), weight: .regular, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 6)
                .padding(.leading, 4)
                .padding(.trailing, 8)
                .opacity(isExpanded ? 1.0 : 0.0)
            }
            .clipped()
            .allowsHitTesting(isExpanded)
        }
    }

    @ViewBuilder
    private func lyricLineContent(line: LyricLine, isActive: Bool, distance: Int, hasAnnotation: Bool) -> some View {
        let baseFontSize = player.settings.lyricsFontSize.pointSize
        let style = player.settings.lyricsTextStyle
        let syncMode = player.settings.lyricsSyncMode

        if syncMode == .words && !line.words.isEmpty {
            KaraokeLineView(
                line: line,
                isActive: isActive,
                distance: distance,
                baseFontSize: baseFontSize,
                style: style,
                accentColor: Color(hex: palette.bright),
                hasAnnotation: hasAnnotation,
                player: player
            )
        } else {
            let blurRadius: CGFloat = {
                guard style == .blur && player.currentLyrics.status == .synced else { return 0 }
                if isActive { return 0 }
                switch distance {
                case 1: return 1.6
                case 2: return 3.2
                case 3: return 5.0
                default: return 7.5
                }
            }()

            let lineOpacity: Double = {
                if isActive { return 1.0 }
                switch distance {
                case 1: return 0.50
                case 2: return 0.36
                default: return 0.26
                }
            }()

            let scale: CGFloat = {
                switch style {
                case .scale: return isActive ? 1.08 : 0.97
                case .blur: return isActive ? 1.03 : 1.0
                case .normal: return 1.0
                }
            }()

            buildStyledLyricLine(
                text: line.text,
                baseFontSize: baseFontSize,
                isGenius: false,
                hasAnnotation: hasAnnotation
            )
            .opacity(lineOpacity)
            .blur(radius: blurRadius)
            .scaleEffect(scale, anchor: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.22), value: isActive)
        }
    }
}

private struct VerticalRevealLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let fullSize = child.sizeThatFits(proposal)
        let clamped = max(0, min(1, progress))
        return CGSize(width: fullSize.width, height: fullSize.height * clamped)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let fullSize = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let clamped = max(0, min(1, progress))
        let yOffset = -8.0 * (1.0 - clamped)
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + yOffset),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: fullSize.height)
        )
    }
}

fileprivate struct LyricToken {
    let text: String
    let isParenthesized: Bool
}

fileprivate func tokenizeLyricLine(_ text: String) -> [LyricToken] {
    let pattern = #"\([^\)]*\)"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
        return [LyricToken(text: text, isParenthesized: false)]
    }

    var tokens: [LyricToken] = []
    var lastIdx = text.startIndex
    let nsRange = NSRange(text.startIndex..., in: text)
    let matches = regex.matches(in: text, range: nsRange)

    for match in matches {
        if let matchRange = Range(match.range, in: text) {
            if lastIdx < matchRange.lowerBound {
                let prefix = String(text[lastIdx..<matchRange.lowerBound])
                tokens.append(LyricToken(text: prefix, isParenthesized: false))
            }
            let paren = String(text[matchRange])
            tokens.append(LyricToken(text: paren, isParenthesized: true))
            lastIdx = matchRange.upperBound
        }
    }

    if lastIdx < text.endIndex {
        let suffix = String(text[lastIdx...])
        tokens.append(LyricToken(text: suffix, isParenthesized: false))
    }

    return tokens.isEmpty ? [LyricToken(text: text, isParenthesized: false)] : tokens
}

fileprivate func buildStyledLyricLine(
    text: String,
    baseFontSize: CGFloat,
    isGenius: Bool,
    hasAnnotation: Bool
) -> Text {
    let tokens = tokenizeLyricLine(text)
    var result = Text("")

    for token in tokens {
        if token.isParenthesized {
            result = result + Text(token.text)
                .font(.system(size: max(11, baseFontSize - 3.5), weight: .medium, design: .rounded))
                .italic()
                .foregroundColor(Color.white.opacity(0.60))
        } else {
            result = result + Text(token.text)
                .font(.system(size: baseFontSize, weight: .bold, design: .rounded))
                .foregroundColor(Color.white)
        }
    }

    if hasAnnotation {
        result = result + Text(" ””")
            .font(.system(size: max(12, baseFontSize - 1.5), weight: .bold, design: .rounded))
            .foregroundColor(Color.white.opacity(0.85))
    }

    return result
}

// MARK: - WordFlowLayout for Native Apple Music Karaoke Flow
private struct WordFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8.5
    var verticalSpacing: CGFloat = 7.0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxAvailableWidth = (proposal.width != nil && proposal.width! > 0) ? proposal.width! : (UIScreen.main.bounds.width - 48)
        var height: CGFloat = 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxAvailableWidth && x > 0 {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        height = y + rowHeight
        return CGSize(width: maxAvailableWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        let maxRight = bounds.width > 0 ? bounds.maxX : (bounds.minX + UIScreen.main.bounds.width - 48)

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxRight && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}

// MARK: - Native Apple Music Karaoke Word (No background box, silky glyph fill, permanent volume elevation)
private struct KaraokeWordView: View {
    let word: LyricWord
    let currentTime: TimeInterval
    let fontSize: CGFloat
    let accentColor: Color
    let isParenthesized: Bool
    let isLineActive: Bool

    var body: some View {
        let duration = max(0.08, word.endTime - word.startTime)
        let rawProgress = (currentTime - word.startTime) / duration
        let progress = min(max(0.0, rawProgress), 1.0)
        let isReached = currentTime >= word.startTime
        let isActivelySinging = isLineActive && rawProgress >= 0.0 && rawProgress < 1.0

        let font: Font = isParenthesized
            ? .system(size: max(12, fontSize - 2.5), weight: .bold, design: .rounded).italic()
            : .system(size: fontSize, weight: .bold, design: .rounded)

        // Gradient stops for smooth left-to-right fill applied directly to the font glyphs:
        let stops: [Gradient.Stop] = {
            if !isLineActive {
                let dim = isParenthesized ? 0.22 : 0.38
                let alpha = isReached ? 0.95 : dim
                return [
                    .init(color: .white.opacity(alpha), location: 0.0),
                    .init(color: .white.opacity(alpha), location: 1.0)
                ]
            } else if progress <= 0.0 {
                let dim = isParenthesized ? 0.22 : 0.38
                return [
                    .init(color: .white.opacity(dim), location: 0.0),
                    .init(color: .white.opacity(dim), location: 1.0)
                ]
            } else if progress >= 1.0 {
                return [
                    .init(color: .white, location: 0.0),
                    .init(color: .white, location: 1.0)
                ]
            } else {
                let feather: CGFloat = 0.16
                let start = max(0.0, CGFloat(progress) - feather / 2)
                let end = min(1.0, CGFloat(progress) + feather / 2)
                let dim = isParenthesized ? 0.22 : 0.38

                return [
                    .init(color: .white, location: 0.0),
                    .init(color: .white, location: start),
                    .init(color: .white.opacity(dim), location: end),
                    .init(color: .white.opacity(dim), location: 1.0)
                ]
            }
        }()

        Text(word.text)
            .font(font)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(
                LinearGradient(
                    stops: stops,
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .shadow(color: Color.black.opacity(isReached ? 0.40 : 0.15), radius: 2.5, x: 0, y: 1.5)
            .shadow(
                color: isActivelySinging ? accentColor.opacity(0.60) : (isReached ? accentColor.opacity(0.18) : .clear),
                radius: isActivelySinging ? 8 : 4,
                x: 0,
                y: 0
            )
            .scaleEffect(isReached ? 1.04 : 1.0, anchor: .bottomLeading)
            .animation(.spring(response: 0.40, dampingFraction: 0.82), value: isReached)
            .animation(.easeInOut(duration: 0.3), value: isActivelySinging)
    }
}

// MARK: - Unified Karaoke Line View (Zero-jitter line transitions and fluid row wraps)
private struct KaraokeLineView: View {
    let line: LyricLine
    let isActive: Bool
    let distance: Int
    let baseFontSize: CGFloat
    let style: LyricsTextStyle
    let accentColor: Color
    let hasAnnotation: Bool
    var player: AudioPlayerManager

    var body: some View {
        let blurRadius: CGFloat = {
            guard style == .blur && player.currentLyrics.status == .synced else { return 0 }
            if isActive { return 0 }
            switch distance {
            case 1: return 1.6
            case 2: return 3.2
            case 3: return 5.0
            default: return 7.5
            }
        }()

        let lineOpacity: Double = {
            if isActive { return 1.0 }
            switch distance {
            case 1: return 0.50
            case 2: return 0.36
            default: return 0.26
            }
        }()

        let lineScale: CGFloat = {
            switch style {
            case .scale: return isActive ? 1.06 : 0.98
            case .blur: return isActive ? 1.03 : 1.0
            case .normal: return 1.0
            }
        }()

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isActive || !player.isPlaying)) { _ in
            let offsetSeconds = player.currentTrackLyricsOffsetMs() / 1000.0
            let isPastLine = player.currentTime > line.time
            let adjustedTime: TimeInterval = isActive
                ? (player.preciseCurrentTime() + 0.08 - offsetSeconds)
                : (isPastLine ? (line.time + 999.0) : (line.time - 1.0))

            WordFlowLayout(horizontalSpacing: 9.5, verticalSpacing: 7.0) {
                ForEach(line.words) { word in
                    let isParen = word.text.contains("(") || word.text.contains(")")
                    KaraokeWordView(
                        word: word,
                        currentTime: adjustedTime,
                        fontSize: baseFontSize,
                        accentColor: accentColor,
                        isParenthesized: isParen,
                        isLineActive: isActive
                    )
                }

                if hasAnnotation {
                    Text(" ””")
                        .font(.system(size: max(13, baseFontSize - 2), weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(isActive ? 0.85 : 0.50))
                        .shadow(color: accentColor.opacity(isActive ? 0.50 : 0.0), radius: 6)
                }
            }
        }
        .blur(radius: blurRadius)
        .opacity(lineOpacity)
        .scaleEffect(lineScale, anchor: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.22), value: isActive)
    }
}

// MARK: - Lyrics Settings Sheet (Port of src/components/LyricsContextMenu.jsx)

public struct LyricsSettingsMenuSheet: View {
    @Bindable var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            ZStack {
                Color.amyBackground.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        // 1. Font Size Selector (sm, base, lg, xl "A")
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Размер шрифта")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(0.6))

                            HStack(spacing: 10) {
                                ForEach(LyricsFontSize.allCases) { size in
                                    let active = player.settings.lyricsFontSize == size
                                    Button {
                                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                            player.settings.lyricsFontSize = size
                                        }
                                    } label: {
                                        Text("A")
                                            .font(.system(size: size.pointSize * 0.65, weight: .black))
                                            .foregroundStyle(active ? .black : .white)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .background(active ? .white : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        // 2. Source Switcher (Авто / LRCLib / Genius)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Источник текста")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(0.6))

                            Picker("Источник текста", selection: $player.settings.preferredLyricsSource) {
                                ForEach(LyricsSourceKind.allCases) { src in
                                    Text(src.rawValue).tag(src)
                                }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: player.settings.preferredLyricsSource) { _, _ in
                                Task { await player.loadLyricsForCurrentTrack(forceRefresh: true) }
                            }
                        }

                        // 3. Sync Mode Switcher
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Режим синхронизации")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(0.6))

                            Picker("Режим синхронизации", selection: $player.settings.lyricsSyncMode) {
                                ForEach(LyricsSyncMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        // 4. Style Switcher
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Стиль отображения текста")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(0.6))

                            Picker("Стиль отображения текста", selection: $player.settings.lyricsTextStyle) {
                                ForEach(LyricsTextStyle.allCases) { style in
                                    Text(style.rawValue).tag(style)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        // 4. Per-Track Millisecond Offset Slider (-2000ms to +2000ms, step 25ms)
                        VStack(alignment: .leading, spacing: 8) {
                            let offset = player.currentTrackLyricsOffsetMs()
                            HStack {
                                Text("Смещение тайминга")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.6))
                                Spacer()
                                Text("\(Int(offset)) мс")
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white)
                            }

                            Slider(
                                value: Binding(
                                    get: { player.currentTrackLyricsOffsetMs() },
                                    set: { player.setCurrentTrackLyricsOffsetMs(($0 / 25.0).rounded() * 25.0) }
                                ),
                                in: -2000...2000,
                                step: 25
                            )
                            .tint(.white)
                        }

                        // 5. Reload Button
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task { await player.loadLyricsForCurrentTrack(forceRefresh: true) }
                            dismiss()
                        } label: {
                            Label("Обновить текст", systemImage: "arrow.clockwise")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(AppleLiquidGlassButtonStyle(shape: Capsule(), tintColor: .white, isFilledAccent: true))
                    }
                    .padding(20)
                    .padding(.bottom, 36)
                }
            }
            .navigationTitle("Настройки текста")
            .navigationBarTitleDisplayMode(.inline)
            .appleLiquidGlassNavigationBar()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
    }
}

// MARK: - Queue Bottom Sheet (Port of Mobile Queue Bottom Sheet in FullPlayerOverlay.jsx)

public struct QueueBottomSheetView: View {
    @Bindable var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            ZStack {
                Color.amyBackground.ignoresSafeArea()

                List {
                    // Autoplay Switch
                    Section {
                        Toggle(isOn: $player.isAutoplayEnabled) {
                            HStack(spacing: 10) {
                                Image(systemName: "waveform.badge.magnifyingglass")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.white)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Автовоспроизведение (Моя волна)")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(.white)
                                    Text("Бесконечное продолжение очереди")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                            }
                        }
                        .toggleStyle(.appleLiquidGlass)
                        .listRowBackground(Color.white.opacity(0.06))
                    }

                    // Currently Playing
                    if let current = player.currentTrack {
                        Section("Сейчас играет") {
                            HStack(spacing: 12) {
                                AmyAsyncImage(url: current.effectiveCoverUrl) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Color.white.opacity(0.12)
                                }
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(current.title)
                                        .font(.system(size: 14.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(current.artist)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.6))
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: "waveform")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(Color.white.opacity(0.12))
                        }
                    }

                    // Upcoming in Queue with Drag-and-Drop Reordering
                    let upcomingCount = max(0, player.queue.count - player.currentIndex - 1)
                    Section("Далее в очереди (\(upcomingCount))") {
                        ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, track in
                            if index > player.currentIndex {
                                Button {
                                    player.playTrack(track)
                                } label: {
                                    HStack(spacing: 12) {
                                        AmyAsyncImage(url: track.effectiveCoverUrl) { img in
                                            img.resizable().scaledToFill()
                                        } placeholder: {
                                            Color.white.opacity(0.10)
                                        }
                                        .frame(width: 44, height: 44)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text(track.artist)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.55))
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        Text(track.formattedDuration)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.45))
                                    }
                                    .padding(.vertical, 2)
                                }
                                .listRowBackground(Color.white.opacity(0.04))
                            }
                        }
                        .onMove { source, dest in
                            player.moveQueueItem(from: source, to: dest)
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                player.removeFromQueue(at: idx)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
            .appleLiquidGlassNavigationBar()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton().tint(.white)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
    }
}

// MARK: - 10-Band Equalizer Modal Sheet (Port of src/components/EqualizerModal.jsx)

public struct EqualizerSheetView: View {
    @Bindable var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            ZStack {
                Color.amyBackground.ignoresSafeArea()

                VStack(spacing: 20) {
                    // Master Toggle + Reset Button
                    HStack {
                        Toggle("Эквалайзер (10 полос)", isOn: $player.settings.equalizerEnabled)
                            .font(.system(size: 16, weight: .black))
                            .foregroundStyle(.white)
                            .toggleStyle(.appleLiquidGlass)

                        Button("Сбросить") {
                            player.selectEqualizerPreset(.flat)
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(.leading, 8)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                    // Preset Pills Row
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(EqualizerPreset.allCases) { preset in
                                let active = player.settings.equalizerPreset == preset
                                Button {
                                    player.selectEqualizerPreset(preset)
                                } label: {
                                    Text(preset.rawValue)
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(active ? .black : .white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(active ? .white : .white.opacity(0.08), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    // 10 Vertical Band Sliders (60 Hz .. 16 kHz, -12dB .. +12dB)
                    HStack(alignment: .center, spacing: 6) {
                        ForEach(0..<10, id: \.self) { index in
                            let gain = index < player.settings.equalizerBands.count ? player.settings.equalizerBands[index] : 0
                            VStack(spacing: 8) {
                                Text(String(format: "%+.0f", gain))
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(gain == 0 ? .white.opacity(0.45) : .white)

                                GeometryReader { geo in
                                    ZStack(alignment: .bottom) {
                                        Capsule()
                                            .fill(.white.opacity(0.08))
                                            .frame(width: 8)

                                        let normalized = CGFloat((gain + 12.0) / 24.0)
                                        Capsule()
                                            .fill(
                                                LinearGradient(
                                                    colors: [.white, Color(hex: "#D4D4D8")],
                                                    startPoint: .top,
                                                    endPoint: .bottom
                                                )
                                            )
                                            .frame(width: 8, height: max(8, geo.size.height * normalized))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { val in
                                                let ratio = 1.0 - min(1.0, max(0.0, val.location.y / geo.size.height))
                                                let db = Float(ratio * 24.0 - 12.0)
                                                let stepped = (db * 2.0).rounded() / 2.0
                                                player.setEqualizerBand(index, gain: stepped)
                                            }
                                    )
                                }
                                .frame(height: 170)

                                Text(EqualizerPreset.labels[index])
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .amyLiquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(.horizontal, 16)

                    // Studio Volume Normalization Toggle
                    Toggle(isOn: $player.settings.volumeNormalization) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Нормализация громкости (Studio Limiter)")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                            Text("Выравнивает уровень громкости между тихими и громкими треками")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .toggleStyle(.appleLiquidGlass)
                    .padding(16)
                    .amyLiquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.horizontal, 16)

                    Spacer()
                }
            }
            .navigationTitle("Эквалайзер и Звук")
            .navigationBarTitleDisplayMode(.inline)
            .appleLiquidGlassNavigationBar()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
    }
}

// MARK: - Native AirPlay Route Picker Wrapper

public struct AirPlayRoutePickerButton: UIViewRepresentable {
    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor.white.withAlphaComponent(0.65)
        picker.activeTintColor = .white
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Artist Chip Avatar with Yandex Music Card Parsing

public struct ArtistChipAvatarView: View {
    public var artistName: String
    public var fallbackAvatarUrl: String?
    @State private var avatarUrl: String? = nil

    public init(artistName: String, fallbackAvatarUrl: String? = nil) {
        self.artistName = artistName
        self.fallbackAvatarUrl = fallbackAvatarUrl
    }

    public var body: some View {
        ZStack {
            if let targetUrl = avatarUrl ?? fallbackAvatarUrl, let url = URL(string: targetUrl) {
                AmyAsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .failure, .empty:
                        fallbackPlaceholder
                    @unknown default:
                        fallbackPlaceholder
                    }
                }
            } else {
                fallbackPlaceholder
            }
        }
        .frame(width: 18, height: 18)
        .clipShape(Circle())
        .task(id: artistName) {
            if let yandexAvatar = await YandexMusicService.shared.fetchArtistAvatar(artistName: artistName) {
                await MainActor.run {
                    self.avatarUrl = yandexAvatar
                }
            }
        }
    }

    private var fallbackPlaceholder: some View {
        Circle()
            .fill(Color.white.opacity(0.18))
            .overlay(
                Image(systemName: "person.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.7))
            )
    }
}

// MARK: - Native Multi-Line Selectable Genius Lyrics TextView with Inline Flowing Annotations

public struct GeniusLyricsTextView: UIViewRepresentable {
    let lines: [LyricLine]
    let annotations: [String: String]
    let fontSize: CGFloat
    let accentColor: UIColor
    let expandedLineId: String?
    let onTapLine: (LyricLine) -> Void
    let onGenerateCard: (String) -> Void

    private var signature: String {
        lines.map { "\($0.id):\($0.text):\($0.annotationId ?? ""):\($0.hasVerseGap ? 1 : 0)" }
            .joined(separator: "|") + "#\(fontSize)#\(annotations.count)"
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let targetWidth = proposal.width ?? (UIScreen.main.bounds.width - 48)
        let fitting = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        let minBottom = context.coordinator.currentAnnotationMaxY
        return CGSize(width: targetWidth, height: max(40, ceil(max(fitting.height, minBottom))))
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.tintColor = accentColor
        textView.delegate = context.coordinator
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.defaultHigh, for: .vertical)

        context.coordinator.setupAnnotationViews(inside: textView)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        textView.addGestureRecognizer(tap)

        updateTextViewText(textView, coordinator: context.coordinator)
        context.coordinator.lastSignature = signature
        context.coordinator.targetLineId = expandedLineId
        if let expandedLineId {
            DispatchQueue.main.async {
                context.coordinator.transitionAnnotation(to: expandedLineId, in: textView, fontSize: fontSize, annotations: annotations, animated: false)
            }
        }
        return textView
    }

    public func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        uiView.tintColor = accentColor
        context.coordinator.annTextView?.tintColor = accentColor

        let sig = signature
        if context.coordinator.lastSignature != sig {
            context.coordinator.resetAnnotationImmediately(in: uiView)
            updateTextViewText(uiView, coordinator: context.coordinator)
            context.coordinator.lastSignature = sig
            context.coordinator.targetLineId = expandedLineId
            if let expandedLineId {
                context.coordinator.transitionAnnotation(to: expandedLineId, in: uiView, fontSize: fontSize, annotations: annotations, animated: false)
            }
            uiView.invalidateIntrinsicContentSize()
            return
        }

        if context.coordinator.targetLineId != expandedLineId {
            context.coordinator.transitionAnnotation(to: expandedLineId, in: uiView, fontSize: fontSize, annotations: annotations, animated: true)
        }
    }

    fileprivate static func roundedFont(size: CGFloat, weight: UIFont.Weight, italic: Bool = false) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        var descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        if italic {
            descriptor = descriptor.withSymbolicTraits([descriptor.symbolicTraits, .traitItalic]) ?? descriptor
        }
        return UIFont(descriptor: descriptor, size: size)
    }

    private func updateTextViewText(_ textView: UITextView, coordinator: Coordinator) {
        let baseFont = Self.roundedFont(size: fontSize, weight: .bold)
        let parenFont = Self.roundedFont(size: max(11, fontSize - 3.5), weight: .medium, italic: true)
        let quoteFont = Self.roundedFont(size: max(12, fontSize - 1.5), weight: .bold)

        let attr = NSMutableAttributedString()
        var metas: [Coordinator.LineMeta] = []

        for (i, line) in lines.enumerated() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4.0
            paragraph.paragraphSpacing = 12.0
            if i > 0 && line.hasVerseGap {
                paragraph.paragraphSpacingBefore = 18.0
            }

            let lineStart = attr.length
            let hasAnnotation = (line.annotationId != nil && annotations[line.annotationId!] != nil)
            let tokens = tokenizeLyricLine(line.text)

            for token in tokens {
                let font = token.isParenthesized ? parenFont : baseFont
                let color = token.isParenthesized ? UIColor.white.withAlphaComponent(0.60) : UIColor.white
                let piece = NSAttributedString(string: token.text, attributes: [
                    .font: font,
                    .foregroundColor: color,
                    .paragraphStyle: paragraph
                ])
                attr.append(piece)
            }

            if hasAnnotation {
                let indicator = NSAttributedString(string: " ””", attributes: [
                    .font: quoteFont,
                    .foregroundColor: UIColor.white.withAlphaComponent(0.85),
                    .paragraphStyle: paragraph
                ])
                attr.append(indicator)
            }

            let lineEnd = attr.length
            metas.append(Coordinator.LineMeta(
                range: NSRange(location: lineStart, length: max(0, lineEnd - lineStart)),
                line: line,
                hasAnnotation: hasAnnotation
            ))

            if i < lines.count - 1 {
                attr.append(NSAttributedString(string: "\n", attributes: [
                    .font: baseFont,
                    .paragraphStyle: paragraph
                ]))
            }
        }

        coordinator.lineMetas = metas
        textView.attributedText = attr
    }

    public final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        struct LineMeta {
            let range: NSRange
            let line: LyricLine
            let hasAnnotation: Bool
        }

        var parent: GeniusLyricsTextView
        var lastSignature: String = ""
        var lineMetas: [LineMeta] = []

        weak var hostTextView: UITextView?
        var annContainer: UIView?
        var annContent: UIView?
        var barView: UIView?
        var annTextView: UITextView?

        var currentLineId: String? = nil
        var targetLineId: String? = nil
        var currentProgress: CGFloat = 0
        var startProgress: CGFloat = 0
        var targetProgress: CGFloat = 0
        var animStartTime: CFTimeInterval = 0
        var animDuration: CFTimeInterval = 0.42
        var exclusionY: CGFloat = 0
        var measuredAnnHeight: CGFloat = 0
        nonisolated(unsafe) var displayLink: CADisplayLink? = nil

        var currentAnnotationMaxY: CGFloat {
            guard currentLineId != nil, currentProgress > 0.001 else { return 0 }
            let fullGap = measuredAnnHeight + 12.0
            return exclusionY + 4.0 + fullGap * currentProgress
        }

        init(_ parent: GeniusLyricsTextView) {
            self.parent = parent
        }

        deinit {
            displayLink?.invalidate()
            displayLink = nil
        }

        func setupAnnotationViews(inside textView: UITextView) {
            self.hostTextView = textView

            let container = UIView()
            container.clipsToBounds = true
            container.backgroundColor = .clear
            container.isHidden = true

            let content = UIView()
            content.backgroundColor = .clear

            let bar = UIView()
            bar.backgroundColor = UIColor.white.withAlphaComponent(0.35)
            bar.layer.cornerRadius = 1.5
            bar.layer.cornerCurve = .continuous

            let tv = UITextView(usingTextLayoutManager: false)
            tv.isEditable = false
            tv.isSelectable = true
            tv.isScrollEnabled = false
            tv.backgroundColor = .clear
            tv.textContainerInset = .zero
            tv.textContainer.lineFragmentPadding = 0
            tv.tintColor = textView.tintColor

            content.addSubview(bar)
            content.addSubview(tv)
            container.addSubview(content)
            textView.addSubview(container)

            self.annContainer = container
            self.annContent = content
            self.barView = bar
            self.annTextView = tv
        }

        func resetAnnotationImmediately(in textView: UITextView) {
            displayLink?.invalidate()
            displayLink = nil
            currentLineId = nil
            targetLineId = nil
            currentProgress = 0
            startProgress = 0
            targetProgress = 0
            textView.textContainer.exclusionPaths = []
            annContainer?.isHidden = true
        }

        func transitionAnnotation(
            to newLineId: String?,
            in textView: UITextView,
            fontSize: CGFloat,
            annotations: [String: String],
            animated: Bool
        ) {
            self.hostTextView = textView
            self.targetLineId = newLineId

            guard let newLineId else {
                // Closing animation
                guard currentLineId != nil else { return }
                if !animated {
                    resetAnnotationImmediately(in: textView)
                    textView.invalidateIntrinsicContentSize()
                    return
                }
                startProgress = currentProgress
                targetProgress = 0
                animDuration = 0.32
                animStartTime = CACurrentMediaTime()
                startDisplayLink()
                return
            }

            guard let meta = lineMetas.first(where: { $0.line.id == newLineId }),
                  let annId = meta.line.annotationId,
                  let rawAnn = annotations[annId] else {
                resetAnnotationImmediately(in: textView)
                textView.invalidateIntrinsicContentSize()
                return
            }

            let cleanAnn = LyricsService.cleanAnnotationText(rawAnn)
            guard !cleanAnn.isEmpty else {
                resetAnnotationImmediately(in: textView)
                textView.invalidateIntrinsicContentSize()
                return
            }

            // Measure baseline line Y without active exclusions
            textView.textContainer.exclusionPaths = []
            textView.layoutManager.ensureLayout(for: textView.textContainer)

            let lastChar = max(meta.range.location, min(textView.textStorage.length - 1, meta.range.upperBound - 1))
            let lastGlyph = textView.layoutManager.glyphIndexForCharacter(at: max(0, lastChar))
            let usedRect = textView.layoutManager.lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            self.exclusionY = ceil(usedRect.maxY) + 4.0

            let totalWidth = textView.bounds.width > 10 ? textView.bounds.width : (UIScreen.main.bounds.width - 48)
            let annWidth = max(100, totalWidth - 25)

            if let annTextView {
                let pStyle = NSMutableParagraphStyle()
                pStyle.lineSpacing = 4.0
                let annFont = GeniusLyricsTextView.roundedFont(size: max(13, fontSize * 0.72), weight: .regular)
                annTextView.attributedText = NSAttributedString(
                    string: cleanAnn,
                    attributes: [
                        .font: annFont,
                        .foregroundColor: UIColor.white.withAlphaComponent(0.85),
                        .paragraphStyle: pStyle
                    ]
                )
                let measured = annTextView.sizeThatFits(CGSize(width: annWidth, height: .greatestFiniteMagnitude))
                let textH = ceil(measured.height)
                self.measuredAnnHeight = textH + 12.0
                barView?.frame = CGRect(x: 4, y: 6, width: 3, height: max(12, textH))
                annTextView.frame = CGRect(x: 17, y: 6, width: annWidth, height: textH)
            }

            self.currentLineId = newLineId
            annContainer?.isHidden = false

            if !animated {
                displayLink?.invalidate()
                displayLink = nil
                startProgress = 1
                targetProgress = 1
                currentProgress = 1
                applyAnimationFrame(in: textView)
                return
            }

            startProgress = 0
            currentProgress = 0
            targetProgress = 1
            animDuration = 0.42
            animStartTime = CACurrentMediaTime()
            applyAnimationFrame(in: textView)
            startDisplayLink()
        }

        private func startDisplayLink() {
            displayLink?.invalidate()
            let link = CADisplayLink(target: self, selector: #selector(stepDisplayLink(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func stepDisplayLink(_ link: CADisplayLink) {
            guard let textView = hostTextView else {
                link.invalidate()
                displayLink = nil
                return
            }

            let elapsed = CACurrentMediaTime() - animStartTime
            let rawT = min(1.0, max(0.0, elapsed / max(0.01, animDuration)))

            let eased: CGFloat
            if targetProgress > startProgress {
                // Smooth liquid deceleration out from under the lyric line
                eased = 1.0 - pow(1.0 - rawT, 3.2)
            } else {
                // Smooth ease-in-out tucking back into the line
                eased = rawT < 0.5 ? 4.0 * rawT * rawT * rawT : 1.0 - pow(-2.0 * rawT + 2.0, 3.0) / 2.0
            }

            currentProgress = startProgress + (targetProgress - startProgress) * eased
            applyAnimationFrame(in: textView)

            if rawT >= 1.0 {
                link.invalidate()
                displayLink = nil
                if targetProgress <= 0.001 {
                    currentLineId = nil
                    currentProgress = 0
                    textView.textContainer.exclusionPaths = []
                    annContainer?.isHidden = true
                    textView.layoutManager.ensureLayout(for: textView.textContainer)
                    textView.invalidateIntrinsicContentSize()
                    textView.superview?.setNeedsLayout()
                }
            }
        }

        private func applyAnimationFrame(in textView: UITextView) {
            let fullGap = measuredAnnHeight + 12.0
            let currentGap = fullGap * currentProgress
            let width = textView.bounds.width > 10 ? textView.bounds.width : (UIScreen.main.bounds.width - 48)

            if currentGap > 0.5 {
                let exclRect = CGRect(x: 0, y: exclusionY, width: 10000, height: currentGap)
                textView.textContainer.exclusionPaths = [UIBezierPath(rect: exclRect)]

                let visibleH = max(0, min(measuredAnnHeight, currentGap - 4.0))
                annContainer?.isHidden = false
                annContainer?.frame = CGRect(x: 0, y: exclusionY + 4.0, width: width, height: visibleH)
                annContent?.frame = CGRect(x: 0, y: -10.0 * (1.0 - currentProgress), width: width, height: measuredAnnHeight)
                annContent?.alpha = min(1.0, max(0.0, (currentProgress - 0.05) / 0.55))
            } else {
                textView.textContainer.exclusionPaths = []
                annContainer?.isHidden = true
            }

            textView.layoutManager.ensureLayout(for: textView.textContainer)
            textView.invalidateIntrinsicContentSize()
            textView.superview?.setNeedsLayout()
        }

        public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if let annContainer, !annContainer.isHidden {
                let pt = gestureRecognizer.location(in: annContainer)
                if annContainer.bounds.contains(pt) {
                    return false
                }
            }
            if let textView = gestureRecognizer.view as? UITextView, textView.selectedRange.length > 0 {
                return false
            }
            return true
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let textView = recognizer.view as? UITextView else { return }

            let location = recognizer.location(in: textView)
            guard let pos = textView.closestPosition(to: location) else { return }
            let charIndex = textView.offset(from: textView.beginningOfDocument, to: pos)
            let caretRect = textView.caretRect(for: pos)

            // Ensure tap actually hit the line row (not an empty gap area)
            guard abs(location.y - caretRect.midY) <= max(24, caretRect.height * 1.15) else { return }

            for meta in lineMetas where meta.hasAnnotation {
                if charIndex >= meta.range.location && charIndex <= meta.range.upperBound {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    parent.onTapLine(meta.line)
                    return
                }
            }
        }

        public func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let rawText = (textView.text as NSString?)?.substring(with: range) else {
                return UIMenu(children: suggestedActions)
            }
            let cleanedText = rawText
                .replacingOccurrences(of: " ””", with: "")
                .replacingOccurrences(of: "””", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !cleanedText.isEmpty else {
                return UIMenu(children: suggestedActions)
            }

            let cardAction = UIAction(
                title: "Создать карточку",
                image: UIImage(systemName: "photo.badge.plus")
            ) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.parent.onGenerateCard(cleanedText)
                }
            }

            var items = suggestedActions
            items.insert(cardAction, at: 0)
            return UIMenu(children: items)
        }
    }
}


// MARK: - 1:1 Genius-Style Lyric Quote Card

public struct LyricCardView: View {
    var track: Track?
    var coverImage: UIImage?
    var lyricLines: [String]
    var cardSize: CGFloat = 1000 // 1:1 square aspect ratio

    public var body: some View {
        let artistName = (track?.artist ?? "ARTIST").uppercased()
        let trackTitle = (track?.title ?? "TITLE").uppercased()
        let leftFooterText = "\(artistName), “\(trackTitle)”"

        VStack(spacing: 0) {
            // Main Top Section: Cover Art + Dimmed Overlay + White Lyric Badges
            ZStack {
                // 1. Cover Art Background
                if let coverImage {
                    Image(uiImage: coverImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: cardSize, height: cardSize * 0.865)
                        .clipped()
                } else {
                    Color(hex: "#18181B")
                        .frame(width: cardSize, height: cardSize * 0.865)
                }

                // 2. Dimming overlay for maximum text badge legibility (1:1 with Genius card)
                Color.black.opacity(0.24)
                    .frame(width: cardSize, height: cardSize * 0.865)

                // 3. Lyric Badges (Exact Genius layout: individual crisp white boxes per line)
                VStack(alignment: .leading, spacing: 9) {
                    Spacer()

                    ForEach(Array(lyricLines.enumerated()), id: \.offset) { _, line in
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            Text(trimmed)
                                .font(.system(size: lyricFontSize(for: lyricLines), weight: .semibold, design: .default))
                                .foregroundStyle(Color.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                        .fill(Color.white)
                                )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, cardSize * 0.055)
                .padding(.bottom, cardSize * 0.045)
            }
            .frame(width: cardSize, height: cardSize * 0.865)

            // Bottom Footer Bar (Solid Black, Left: ARTIST, “TITLE” | Right: AmyMusic)
            HStack(alignment: .center) {
                // Left: ARTIST, “TITLE” (uppercase bold tracking)
                Text(leftFooterText)
                    .font(.system(size: 20, weight: .bold, design: .default))
                    .foregroundStyle(Color.white)
                    .tracking(1.4)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                Spacer(minLength: 16)

                // Right: AmyMusic (Styled like GENIUS in the screenshot)
                Text("AmyMusic")
                    .font(.system(size: 24, weight: .heavy, design: .default))
                    .foregroundStyle(Color.white)
                    .tracking(3.5)
            }
            .padding(.horizontal, cardSize * 0.055)
            .frame(width: cardSize, height: cardSize * 0.135)
            .background(Color.black)
        }
        .frame(width: cardSize, height: cardSize)
        .clipped()
    }

    private func lyricFontSize(for lines: [String]) -> CGFloat {
        let maxLen = lines.map { $0.count }.max() ?? 0
        let count = lines.count

        if count > 6 || maxLen > 48 {
            return 22
        } else if count > 4 || maxLen > 38 {
            return 26
        } else if count > 2 || maxLen > 28 {
            return 31
        } else {
            return 35
        }
    }
}

// MARK: - Lyric Card Modal Sheet (Preview, Save to Photos, Share & Copy)

public struct LyricCardModalView: View {
    var track: Track?
    var initialLines: [String]
    var coverImage: UIImage?

    @Environment(\.dismiss) private var dismiss
    @State private var activeLines: [String] = []
    @State private var isSavedToPhotos: Bool = false
    @State private var isCopied: Bool = false

    public init(track: Track?, initialLines: [String], coverImage: UIImage?) {
        self.track = track
        self.initialLines = initialLines
        self.coverImage = coverImage
        self._activeLines = State(initialValue: initialLines)
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                Color.amyBackground.ignoresSafeArea()

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 20) {
                        // Card Preview: 1 in 1 Genius Style, square aspect ratio
                        let previewWidth: CGFloat = 340

                        LyricCardView(
                            track: track,
                            coverImage: coverImage,
                            lyricLines: activeLines,
                            cardSize: previewWidth
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: Color.black.opacity(0.45), radius: 24, y: 12)
                        .padding(.top, 10)

                        // Status pill feedback if saved or copied
                        if isSavedToPhotos {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.green)
                                Text("Сохранено в Фото")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                            .transition(.scale.combined(with: .opacity))
                        } else if isCopied {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.green)
                                Text("Картинка скопирована")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                            .transition(.scale.combined(with: .opacity))
                        }

                        // Selected lines list (allows user to remove lines from the quote)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("СТРОЧКИ НА КАРТОЧКЕ:")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.55))
                                .tracking(1.0)
                                .padding(.horizontal, 4)

                            ForEach(Array(activeLines.enumerated()), id: \.offset) { idx, line in
                                HStack {
                                    Text(line)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.90))
                                        .lineLimit(2)

                                    Spacer()

                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                            if activeLines.count > 1 {
                                                activeLines.remove(at: idx)
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.system(size: 16))
                                            .foregroundStyle(.white.opacity(0.40))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                        .padding(.horizontal, 4)

                        // Action Buttons: Save to Photos, Share, Copy
                        HStack(spacing: 12) {
                            // 1. Save to Photos
                            Button {
                                saveCardToPhotos()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "square.and.arrow.down.fill")
                                        .font(.system(size: 14, weight: .bold))
                                    Text("В Фото")
                                        .font(.system(size: 14, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            // 2. Share
                            Button {
                                shareCardImage()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.system(size: 14, weight: .bold))
                                    Text("Поделиться")
                                        .font(.system(size: 14, weight: .bold))
                                }
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            // 3. Copy Image
                            Button {
                                copyCardImage()
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 6)

                        Spacer(minLength: 40)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
            }
            .navigationTitle("Карточка цитаты")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
        }
    }

    @MainActor
    private func generateExportImage() -> UIImage? {
        let card = LyricCardView(
            track: track,
            coverImage: coverImage,
            lyricLines: activeLines,
            cardSize: 1080
        )
        let renderer = ImageRenderer(content: card)
        renderer.scale = 1.0
        return renderer.uiImage
    }

    private func saveCardToPhotos() {
        guard let img = generateExportImage() else { return }
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation {
            isSavedToPhotos = true
            isCopied = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation {
                isSavedToPhotos = false
            }
        }
    }

    private func copyCardImage() {
        guard let img = generateExportImage() else { return }
        UIPasteboard.general.image = img
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation {
            isCopied = true
            isSavedToPhotos = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation {
                isCopied = false
            }
        }
    }

    private func shareCardImage() {
        guard let img = generateExportImage() else { return }
        let activityVC = UIActivityViewController(activityItems: [img], applicationActivities: nil)
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let rootVC = scene.windows.first?.rootViewController {
            rootVC.present(activityVC, animated: true)
        }
    }
}
