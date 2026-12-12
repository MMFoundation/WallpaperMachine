import XCTest

@testable import WallpaperMachine

/// The menu bar's energy meter: it measures only while the panel is open or the icon carries the
/// figure and someone can see it, at the panel's pace while it is open, and carries its reading
/// across a change of pace. The figure's words are `EnergyReadoutTests`.
@MainActor
final class MenuBarEnergyMeterTests: XCTestCase {
  private let second: UInt64 = 1_000_000_000

  private func sample(at seconds: UInt64, cpuNanojoules: UInt64) -> EnergyUsageSample {
    EnergyUsageSample(
      uptimeNanoseconds: seconds * second,
      own: [1: CoalitionEnergyCounters(cpuEnergyNanojoules: cpuNanojoules, gpuEnergyNanojoules: 0, gpuTimeNanoseconds: 0)],
      otherGPUTime: [:])
  }

  private func meter(showsInMenuBar: Bool = false) -> (MenuBarEnergyMeter, EnergyUsageMonitor) {
    let monitor = EnergyUsageMonitor(source: NoSample())
    let meter = MenuBarEnergyMeter(monitor: monitor, showsInMenuBar: showsInMenuBar)
    addTeardownBlock { @MainActor in meter.stop() }
    return (meter, monitor)
  }

  func testNothingMeasuresUntilThePanelOpensOrTheIconCarriesTheFigure() {
    let (meter, _) = meter()
    XCTAssertFalse(meter.isMeasuring, "off by default, with the panel closed, no timer exists")
    XCTAssertFalse(meter.showsTitle)

    meter.setPanelOpen(true)
    XCTAssertTrue(meter.isMeasuring)
    XCTAssertEqual(meter.interval, MenuBarEnergyMeter.panelInterval, "the panel samples as Settings does")
    meter.setPanelOpen(false)
    XCTAssertFalse(meter.isMeasuring, "closing the panel stops it")

    meter.setShowsInMenuBar(true)
    XCTAssertTrue(meter.showsTitle)
    XCTAssertTrue(meter.isMeasuring)
    XCTAssertEqual(meter.interval, MenuBarEnergyMeter.menuBarInterval, "the icon alone samples less often")
    XCTAssertGreaterThan(MenuBarEnergyMeter.menuBarInterval, MenuBarEnergyMeter.panelInterval)

    meter.setPanelOpen(true)
    XCTAssertEqual(meter.interval, MenuBarEnergyMeter.panelInterval, "an open panel sets the pace")
    meter.setPanelOpen(false)
    XCTAssertEqual(meter.interval, MenuBarEnergyMeter.menuBarInterval)
    XCTAssertTrue(meter.isMeasuring, "the icon keeps its figure after the panel closes")

    meter.setShowsInMenuBar(false)
    XCTAssertFalse(meter.isMeasuring)
  }

  func testTheFigureStopsWhileNobodyIsAtTheMacButAnOpenPanelStillMeasures() {
    let (meter, _) = meter(showsInMenuBar: true)
    var changes = 0
    meter.onChange = { changes += 1 }

    meter.setUnattended(true)
    XCTAssertFalse(meter.showsTitle, "the icon drops the figure it no longer keeps current")
    XCTAssertFalse(meter.isMeasuring, "displays asleep or a locked session wake nothing")
    XCTAssertGreaterThan(changes, 0, "the icon is told")

    meter.setPanelOpen(true)
    XCTAssertTrue(meter.isMeasuring)
    meter.setPanelOpen(false)
    meter.setUnattended(false)
    XCTAssertTrue(meter.showsTitle)
    XCTAssertTrue(meter.isMeasuring)

    meter.stop()
    XCTAssertFalse(meter.isMeasuring, "nothing measures after the app began to quit")
    meter.setPanelOpen(true)
    XCTAssertFalse(meter.isMeasuring)
  }

  func testOpeningThePanelKeepsTheFigureTheIconAlreadyHas() {
    let (meter, monitor) = meter(showsInMenuBar: true)
    var changes = 0
    meter.onChange = { changes += 1 }
    monitor.record(sample(at: 100, cpuNanojoules: 0))
    monitor.record(sample(at: 105, cpuNanojoules: 6_000_000_000))
    XCTAssertEqual(meter.reading.status, .ready)
    XCTAssertEqual(meter.reading.totalMilliwatts, 1_200, accuracy: 0.001)
    XCTAssertGreaterThan(changes, 0, "each reading reaches the icon")

    meter.setPanelOpen(true)
    XCTAssertEqual(meter.reading.status, .ready, "a change of pace does not measure afresh")
    XCTAssertEqual(meter.reading.totalMilliwatts, 1_200, accuracy: 0.001)

    // At the panel's pace the window still runs from the oldest sample it holds.
    monitor.record(sample(at: 107, cpuNanojoules: 6_000_000_000))
    XCTAssertEqual(meter.reading.totalMilliwatts, 6_000.0 / 7, accuracy: 0.001)
  }

  func testFrameRateUsesElapsedTimeAndOnlyConsecutiveCountsFromTheSameLiveScene() async {
    let monitor = EnergyUsageMonitor(source: nil)
    let first = MenuBarEnergyMeter.Wallpaper(displayID: 7, wallpaperID: "a", kind: .scene)
    let second = MenuBarEnergyMeter.Wallpaper(displayID: 9, wallpaperID: "a", kind: .scene)
    var time = 10.0
    var count: WallpaperFrameCount?
    var reads: [MenuBarEnergyMeter.Wallpaper] = []
    let meter = MenuBarEnergyMeter(monitor: monitor, showsInMenuBar: true, uptime: { time }) { scene in
      reads.append(scene)
      return count
    }
    defer { meter.stop() }
    func tick(_ frames: UInt64?, load: UInt64 = 1, after seconds: Double = 2) async {
      time += seconds
      count = frames.map { .init(generation: load, frames: $0) }
      monitor.record(nil)
      await meter.frameRead?.value
    }

    await tick(50)
    XCTAssertTrue(reads.isEmpty, "the icon never reads frames")
    meter.setPanelOpen(true, wallpaper: first)
    await meter.frameRead?.value
    XCTAssertEqual(meter.frameRate, .measuring)
    await tick(110, after: 2.5)
    XCTAssertEqual(meter.frameRate, .measured(24))
    await tick(110)
    XCTAssertEqual(meter.frameRate, .measured(0), "a real still interval, even when the energy reading did not change")
    await tick(200, load: 2)
    XCTAssertEqual(meter.frameRate, .measuring, "a renderer replacement can reuse its display and handle")
    await tick(1, load: 2)
    XCTAssertEqual(meter.frameRate, .measuring)
    await tick(nil)
    XCTAssertEqual(meter.frameRate, .unavailable)
    await tick(10)
    XCTAssertEqual(meter.frameRate, .measuring)
    await tick(130)
    XCTAssertEqual(meter.frameRate, .measured(60))
    XCTAssertTrue(reads.allSatisfy { $0 == first })
    meter.setPanelOpen(true, wallpaper: second)
    await meter.frameRead?.value
    XCTAssertEqual(reads.last, second)
    XCTAssertEqual(meter.frameRate, .measuring)
    await tick(190)
    XCTAssertEqual(meter.frameRate, .measured(30))

    meter.setPanelOpen(false)
    let closed = reads.count
    await tick(310)
    XCTAssertEqual(reads.count, closed)
    XCTAssertEqual(meter.frameRate, .unavailable)
    meter.setPanelOpen(true, wallpaper: second)
    await meter.frameRead?.value
    XCTAssertEqual(meter.frameRate, .measuring, "reopening cannot include the time the panel was closed")
    meter.setUnattended(true)
    await tick(370)
    XCTAssertEqual(reads.count, closed + 1)
    meter.setUnattended(false)
    await meter.frameRead?.value
    XCTAssertEqual(meter.frameRate, .measuring)
    meter.stop()
    await tick(430)
    XCTAssertEqual(reads.count, closed + 2)
    XCTAssertEqual(meter.frameRate, .unavailable)
  }

  func testAPlayingSceneCanUseThePanelPaceWithoutKernelEnergyCounters() {
    let monitor = EnergyUsageMonitor(source: nil)
    let meter = MenuBarEnergyMeter(monitor: monitor, showsInMenuBar: true)
    defer { meter.stop() }
    XCTAssertFalse(monitor.isActive)
    meter.setPanelOpen(true, wallpaper: .init(displayID: 7, wallpaperID: "a", kind: .scene))
    XCTAssertTrue(monitor.isActive)
    XCTAssertEqual(meter.reading.status, .unavailable)
    meter.setPanelOpen(false)
    XCTAssertFalse(monitor.isActive, "no idle frame timer is left for an unavailable icon reading")
  }

  func testVideoRateExcludesDroppedFramesAndDiscardsAReadThatOutlivesThePanel() async {
    XCTAssertNil(WallpaperFrameCount.video(generation: 1, total: 0, dropped: 0))
    XCTAssertNil(WallpaperFrameCount.video(generation: 1, total: 8, dropped: 9))
    XCTAssertNil(WallpaperFrameCount.video(generation: 1, total: 8, dropped: -1))
    let gate = AsyncGate()
    let monitor = EnergyUsageMonitor(source: nil)
    var time = 10.0
    var frames = 60
    let meter = MenuBarEnergyMeter(monitor: monitor, showsInMenuBar: false, uptime: { time }) { _ in
      if frames == 180 { await gate.wait() }
      return .video(generation: 1, total: frames, dropped: frames / 10)
    }
    defer { meter.stop() }
    meter.setPanelOpen(true, wallpaper: .init(displayID: 7, wallpaperID: "clip", kind: .video))
    await meter.frameRead?.value
    frames = 120
    time += 2
    monitor.record(nil)
    await meter.frameRead?.value
    XCTAssertEqual(meter.frameRate, .measured(27))
    frames = 180
    time += 2
    monitor.record(nil)
    await gate.waitUntilWaiting()
    let pending = meter.frameRead
    meter.setPanelOpen(false)
    gate.open()
    await pending?.value
    XCTAssertEqual(meter.frameRate, .unavailable)
  }

  func testTheChoiceIsOffUntilTurnedOnAndTellsTheStatusItem() throws {
    let defaults = try TemporaryDefaults.make(for: self).defaults
    let center = NotificationCenter()
    var posts = 0
    let observer = center.addObserver(
      forName: MenuBarEnergyPreference.didChangeNotification, object: nil, queue: nil
    ) { _ in posts += 1 }
    defer { center.removeObserver(observer) }

    XCTAssertFalse(MenuBarEnergyPreference.isOn(in: defaults))
    MenuBarEnergyPreference.save(true, in: defaults, center: center)
    XCTAssertTrue(MenuBarEnergyPreference.isOn(in: defaults))
    MenuBarEnergyPreference.save(false, in: defaults, center: center)
    XCTAssertFalse(MenuBarEnergyPreference.isOn(in: defaults))
    XCTAssertNil(defaults.object(forKey: MenuBarEnergyPreference.defaultsKey), "the default is saved as no value")
    XCTAssertEqual(posts, 2)
  }

  func testHidingTheMenuBarIconSavesAsFalseNotifiesAndStopsIconEnergyReading() throws {
    let defaults = try TemporaryDefaults.make(for: self).defaults
    let center = NotificationCenter()
    var posts = 0
    let observer = center.addObserver(
      forName: MenuBarIconVisibility.didChangeNotification, object: nil, queue: nil
    ) { _ in posts += 1 }
    defer { center.removeObserver(observer) }

    XCTAssertTrue(MenuBarIconVisibility.isShown(in: defaults), "Shown until turned off")
    MenuBarEnergyPreference.save(true, in: defaults, center: center)
    XCTAssertTrue(MenuBarEnergyPreference.showsOnIcon(in: defaults))

    MenuBarIconVisibility.save(false, in: defaults, center: center)
    XCTAssertFalse(MenuBarIconVisibility.isShown(in: defaults))
    XCTAssertEqual(defaults.object(forKey: MenuBarIconVisibility.defaultsKey) as? Bool, false)
    XCTAssertFalse(
      MenuBarEnergyPreference.showsOnIcon(in: defaults),
      "Hiding the icon stops background energy metering for the menu bar")
    XCTAssertTrue(
      MenuBarEnergyPreference.isOn(in: defaults),
      "Hiding the icon keeps the user's energy-use choice for when it returns")

    let meter = MenuBarEnergyMeter(
      monitor: EnergyUsageMonitor(source: NoSample()),
      showsInMenuBar: MenuBarEnergyPreference.showsOnIcon(in: defaults))
    defer { meter.stop() }
    XCTAssertFalse(meter.isMeasuring, "No background timer starts while the menu bar icon is hidden")

    MenuBarIconVisibility.save(true, in: defaults, center: center)
    XCTAssertTrue(MenuBarIconVisibility.isShown(in: defaults))
    XCTAssertNil(defaults.object(forKey: MenuBarIconVisibility.defaultsKey), "the default is saved as no value")
    XCTAssertTrue(MenuBarEnergyPreference.showsOnIcon(in: defaults))
    XCTAssertEqual(posts, 2)
  }
}

/// A source the meter's own loop can call without adding readings to the ones a test records.
private struct NoSample: EnergyUsageSource {
  func sample() -> EnergyUsageSample? {
    EnergyUsageSample(uptimeNanoseconds: 0, own: [:], otherGPUTime: [:])
  }
}
