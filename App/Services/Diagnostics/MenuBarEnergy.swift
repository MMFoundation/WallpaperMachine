import Foundation
import Observation

/// Settings › General › Show energy use in the menu bar: whether the menu bar icon carries what this
/// app draws now. Off until turned on, since keeping the figure current means sampling all the
/// time; the menu bar panel shows it either way while it is open. `didChangeNotification` tells the
/// status item to follow at once.
enum MenuBarEnergyPreference {
  static let defaultsKey = "WallpaperMachine.menuBarEnergy"
  static let didChangeNotification = Notification.Name("WallpaperMachine.menuBarEnergyDidChange")

  static func isOn(in defaults: UserDefaults = ClientPreferences.defaults) -> Bool {
    defaults.object(forKey: defaultsKey) as? Bool ?? false
  }

  /// Whether the menu bar icon should carry the live energy reading now: only while both the icon
  /// itself and the energy-use setting are on, so hiding the icon leaves no background timer.
  static func showsOnIcon(in defaults: UserDefaults = ClientPreferences.defaults) -> Bool {
    MenuBarIconVisibility.isShown(in: defaults) && isOn(in: defaults)
  }

  /// Saves the choice, the default as no value at all, and tells the status item.
  static func save(_ on: Bool, in defaults: UserDefaults, center: NotificationCenter = .default) {
    if on {
      defaults.set(true, forKey: defaultsKey)
    } else {
      defaults.removeObject(forKey: defaultsKey)
    }
    center.post(name: didChangeNotification, object: nil)
  }
}

struct WallpaperFrameCount {
  let generation: UInt64
  let frames: UInt64

  static func video(generation: UInt64, total: Int, dropped: Int) -> Self? {
    guard total > 0, dropped >= 0, dropped <= total else { return nil }
    return Self(generation: generation, frames: UInt64(total - dropped))
  }
}

/// What this app draws now, for the menu bar: the figure beside the icon when Settings asks for
/// it, and the Energy use row of the menu bar panel while that is open. One `EnergyUsageMonitor`
/// serves both, so opening the panel with the figure on shows a reading at once.
///
/// It samples only while someone can see the result: every two seconds while the panel is open,
/// as Settings' readout does, and every `menuBarInterval` for the icon alone, which stops while
/// nobody is at the Mac (displays asleep, session locked). Otherwise no timer exists. A sample is
/// about 3 ms of kernel calls, so the icon alone costs about 0.06 % of a core.
@MainActor
@Observable
final class MenuBarEnergyMeter {
  struct Wallpaper: Equatable {
    let displayID: UInt32
    let wallpaperID: String
    let kind: LibraryRow.Kind
  }

  enum FrameRate: Equatable {
    case unavailable, measuring, measured(Int)
  }

  static let panelInterval = EnergyUsageMonitor.defaultInterval
  static let menuBarInterval: Duration = .seconds(5)

  /// The monitor's latest reading. Stale while not measuring; `isMeasuring` says which.
  private(set) var reading = EnergyUsageReading.measuring
  private(set) var frameRate = FrameRate.unavailable
  /// The battery's full charge in watt-hours, nil on a Mac without one.
  private(set) var batteryCapacity: Double?
  /// The Settings choice: the icon carries the figure.
  private(set) var showsInMenuBar: Bool
  /// Nobody is at the Mac, so the icon's figure is not kept current.
  private(set) var isUnattended = false
  private(set) var isPanelOpen = false
  /// Set by `stop()`, after which nothing measures again.
  private(set) var isStopped = false

  /// Called whenever what the icon shows may have changed: a reading, the choice, attendance.
  @ObservationIgnored var onChange: (@MainActor () -> Void)?
  @ObservationIgnored private let monitor: EnergyUsageMonitor
  @ObservationIgnored private let uptime: () -> TimeInterval
  @ObservationIgnored private let readFrames: @MainActor (Wallpaper) async -> WallpaperFrameCount?
  @ObservationIgnored private var panelWallpaper: Wallpaper?
  @ObservationIgnored private var previousFrames: (count: WallpaperFrameCount, time: TimeInterval)?
  @ObservationIgnored private(set) var frameRead: Task<Void, Never>?

  init(
    monitor: EnergyUsageMonitor, showsInMenuBar: Bool,
    uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    readFrames: @escaping @MainActor (Wallpaper) async -> WallpaperFrameCount? = { _ in nil }
  ) {
    self.monitor = monitor
    self.showsInMenuBar = showsInMenuBar
    self.uptime = uptime
    self.readFrames = readFrames
    monitor.onChange = { [weak self] in self?.monitorChanged() }
    update()
  }

  /// Whether the icon carries the figure now.
  var showsTitle: Bool { showsInMenuBar && !isUnattended }
  var isMeasuring: Bool { monitor.isActive }
  var interval: Duration { monitor.interval }

  func setShowsInMenuBar(_ shows: Bool) {
    guard shows != showsInMenuBar else { return }
    showsInMenuBar = shows
    update()
  }

  func setUnattended(_ unattended: Bool) {
    guard unattended != isUnattended else { return }
    isUnattended = unattended
    update()
  }

  /// The menu bar panel opened, changed its playing wallpaper or closed.
  func setPanelOpen(_ open: Bool, wallpaper: Wallpaper? = nil) {
    guard open != isPanelOpen || wallpaper != panelWallpaper else { return }
    isPanelOpen = open
    panelWallpaper = open ? wallpaper : nil
    update()
  }

  /// The app is quitting: no more samples, whatever asks.
  func stop() {
    isStopped = true
    update()
  }

  /// The interval goes first, so a loop that starts now starts at the right pace.
  private func update() {
    let wanted = !isStopped && (isPanelOpen || showsTitle)
    frameRead?.cancel()
    frameRead = nil
    previousFrames = nil
    if let panelWallpaper, !isStopped, !isUnattended {
      frameRate = .measuring
      monitor.onSample = { [weak self] in self?.sampleFrames(of: panelWallpaper) }
      sampleFrames(of: panelWallpaper)
    } else {
      monitor.onSample = nil
      frameRate = .unavailable
    }
    monitor.setInterval(isPanelOpen ? Self.panelInterval : Self.menuBarInterval)
    monitor.setActive(wanted)
    monitorChanged()
  }

  private func sampleFrames(of wallpaper: Wallpaper) {
    guard frameRead == nil else { return }
    if let previousFrames, uptime() - previousFrames.time < 1 { return }
    frameRead = Task { [weak self, readFrames] in
      guard !Task.isCancelled else { return }
      let count = await readFrames(wallpaper)
      guard let self, !Task.isCancelled else { return }
      self.frameRead = nil
      self.recordFrames(count)
    }
  }

  private func recordFrames(_ count: WallpaperFrameCount?) {
    guard let count else {
      previousFrames = nil
      frameRate = .unavailable
      return
    }
    let now = uptime()
    let previous = previousFrames
    previousFrames = (count, now)
    guard let previous, previous.count.generation == count.generation, count.frames >= previous.count.frames,
      now > previous.time
    else {
      frameRate = .measuring
      return
    }
    let fps = Double(count.frames - previous.count.frames) / (now - previous.time)
    frameRate = Int(exactly: fps.rounded()).map(FrameRate.measured) ?? .unavailable
  }

  private func monitorChanged() {
    if reading != monitor.reading { reading = monitor.reading }
    if batteryCapacity != monitor.batteryCapacity { batteryCapacity = monitor.batteryCapacity }
    onChange?()
  }
}
