import AppKit
import Observation

@MainActor
@Observable
final class WidgetCoordinator {
    unowned let core: AppCore
    private(set) var history = WidgetHistory()
    private(set) var forecast: WidgetForecast?
    private(set) var weatherFailed = false
    private(set) var playback = PlayerService.Snapshot()
    private(set) var playerRefresh = 0
    private(set) var weatherRetry = 0
    private(set) var notesRetry = 0
    private var listedSource: NotesSource?
    private var listing: [NoteSummary]?
    private var pages: [LauncherWidget: Int] = [:]
    @ObservationIgnored private var playbackCommand: Task<Void, Never>?
    @ObservationIgnored private var pendingPlayerChange: PlayerService.Track?
    @ObservationIgnored private var retryWeatherAfter: Date?
    @ObservationIgnored private var weatherSource: WeatherPlace?

    init(core: AppCore) {
        self.core = core
    }

    isolated deinit { playbackCommand?.cancel() }

    var settings: AppSettings { core.settings }
    var layout: WidgetLayout { settings.widgetLayout }
    var player: PlayerService.State { playback.state }

    struct NotesSource: Equatable, Sendable {
        let folder: URL
        let summaries: [NoteSummary]?

        @MainActor init(store: NotesStore) {
            folder = store.notesDirectory
            summaries = store.isLoaded ? store.summaries : nil
        }

        @concurrent func list() async -> [NoteSummary]? {
            guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
            return try? NotesRepository(notesDirectory: folder).list(createIfMissing: false)
        }
    }

    var notesSource: NotesSource? {
        settings.notesEnabled ? NotesSource(store: core.notesStore) : nil
    }

    var notesLoading: Bool {
        guard let source = notesSource else { return false }
        return source.summaries == nil && source != listedSource
    }

    var notesFailed: Bool { listing == nil && listedSource != nil && listedSource == notesSource }

    func layoutChanged() {
        let retained = Set(layout.slots.map(\.kind))
        pages = pages.filter { retained.contains($0.key) }
        if !retained.contains(.notes) { clearNotes() }
        if layout.hidden || !retained.contains(.nowPlaying) { stopPlayer(keepingArtwork: false) }
        history.retain(retained)
    }

    func clearNotes() {
        listedSource = nil
        listing = nil
    }

    var notes: [NoteSummary] {
        guard let source = notesSource else { return [] }
        return source == listedSource ? listing ?? [] : source.summaries ?? []
    }

    func setup(for widget: LauncherWidget) -> SettingsTab? {
        switch widget {
        case .notes where !settings.notesEnabled: .notes
        case .weather where settings.weatherPlace == nil: .widgets
        default: nil
        }
    }

    func collect(_ kinds: Set<LauncherWidget>) async {
        guard !kinds.isEmpty else { return }
        var last: WidgetCounters?
        while !Task.isCancelled {
            let counters = await SystemMetricReader.read(kinds)
            guard !Task.isCancelled else { return }
            history.append(WidgetMetrics(counters, since: last))
            let delay: Duration = last == nil ? .milliseconds(350) : .seconds(1)
            last = counters
            try? await Task.sleep(for: delay, tolerance: .milliseconds(75))
        }
    }

    func loadNotes(_ source: NotesSource) async {
        while !Task.isCancelled, source == notesSource {
            let summaries = await source.list()
            guard !Task.isCancelled, source == notesSource else { return }
            listedSource = source
            if summaries != listing { listing = summaries }
            try? await Task.sleep(for: .seconds(30), tolerance: .seconds(1))
        }
    }

    func observeWeather(_ place: WeatherPlace) async {
        let file = await WeatherService.cacheFile()
        guard !Task.isCancelled, settings.weatherPlace == place else { return }
        if weatherSource != place {
            let snapshot = await WeatherService.cached(for: place, file: file)
            guard !Task.isCancelled, settings.weatherPlace == place else { return }
            weatherSource = place
            forecast = snapshot
            retryWeatherAfter = nil
            weatherFailed = false
        }
        while !Task.isCancelled, settings.weatherPlace == place {
            if let next = retryWeatherAfter ?? forecast?.nextRequest, next > Date() {
                try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow))
                continue
            }
            do {
                let result = try await WeatherService.refresh(place, previous: forecast, file: file)
                guard !Task.isCancelled, settings.weatherPlace == place else { return }
                forecast = result
                weatherFailed = false
                retryWeatherAfter = nil
            } catch {
                guard !Task.isCancelled, settings.weatherPlace == place else { return }
                weatherFailed = true
                retryWeatherAfter = Date().addingTimeInterval(300)
            }
        }
    }

    func observePlayer() async {
        let previous = pendingPlayerChange
        pendingPlayerChange = nil
        var value = await PlayerService.refresh(after: previous)
        while !Task.isCancelled {
            if player != value {
                let snapshot = await playback.updating(to: value)
                guard !Task.isCancelled, layout.visible.contains(where: { $0.kind == .nowPlaying })
                else { return }
                playback = snapshot
            }
            try? await Task.sleep(for: .seconds(3), tolerance: .milliseconds(200))
            guard !Task.isCancelled else { return }
            value = await PlayerService.read()
        }
    }

    func stopPlayer(keepingArtwork: Bool = true) {
        playback.suspend(keepingArtwork: keepingArtwork)
        pendingPlayerChange = nil
        playbackCommand?.cancel()
        playbackCommand = nil
    }

    func retryLoad(_ kind: LauncherWidget) {
        if kind == .weather {
            retryWeatherAfter = nil
            weatherRetry += 1
        } else if kind == .notes {
            notesRetry += 1
        }
    }

    func pageIndex(_ widget: LauncherWidget, count: Int) -> Int {
        min(pages[widget] ?? 0, max(0, count - 1))
    }

    func capacity(_ widget: LauncherWidget, count: Int = 0) -> Int {
        let span = layout.slots.first { $0.kind == widget }?.span ?? 3
        let columns = max(1, span / 3)
        switch widget {
        case .weather: return span <= 4 ? 1 : min(9, span - 2)
        case .notes: return columns * 2
        case .worldClocks: return columns * 3
        default: return 1
        }
    }

    func pageCount(_ widget: LauncherWidget) -> Int {
        guard setup(for: widget) == nil else { return 1 }
        let count: Int
        switch widget {
        case .weather: count = forecast?.remaining(at: Date()).count ?? 0
        case .worldClocks: count = layout.zones.count
        case .notes: count = layout.hideTitles ? 0 : notes.count
        default: return 1
        }
        let perPage = capacity(widget, count: count)
        return min(4, max(1, (count + perPage - 1) / perPage))
    }

    func page(_ widget: LauncherWidget, by delta: Int) {
        let count = pageCount(widget)
        guard count > 1 else { return }
        pages[widget] = (pageIndex(widget, count: count) + delta + count) % count
    }

    func visible<T>(_ items: [T], for widget: LauncherWidget) -> ArraySlice<T> {
        let size = capacity(widget, count: items.count)
        let start = pageIndex(widget, count: min(4, (items.count + size - 1) / size)) * size
        return items.dropFirst(start).prefix(size)
    }

    func performPlayerAction(_ state: PlayerService.State, _ command: PlayerService.Command) {
        guard playbackCommand == nil else { return }
        switch state {
        case .loading: return
        case .idle:
            openApp(PlayerService.Player.music.bundleID)
        case .denied:
            openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        case .unavailable:
            playerRefresh += 1
        case .track(let track) where !track.commands.contains(command):
            if command == .toggle { openApp(track.target.player.bundleID) }
        case .connect, .track:
            playbackCommand = Task { [weak self] in
                do {
                    if case .track(let track) = state {
                        try await PlayerService.send(command, for: track)
                    } else if case .connect(let target) = state {
                        await PlayerService.connect(target)
                    }
                } catch {
                    if !Task.isCancelled { self?.core.showMessage(error.localizedDescription, tone: .danger) }
                }
                guard !Task.isCancelled, let self else { return }
                playbackCommand = nil
                pendingPlayerChange = state.track
                playerRefresh += 1
            }
        }
    }
}
