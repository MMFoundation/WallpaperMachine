import WebKit
import XCTest
@testable import WallpaperMachine

/// Windowless. The page supplies a controlled movie response and records calls
/// to play. Tests don't play media, need a screen or use a network connection.
@MainActor
final class WebAlphaMovieScriptTests: XCTestCase {
    private func load(_ url: URL) async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        let web = WKWebView(frame: .zero, configuration: config)
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        for _ in 0..<120 {
            if !web.isLoading && web.url != nil { return web }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw URLError(.timedOut)
    }

    private static let player = """
        const log = [];
        let answer;
        const webkit = {messageHandlers: {wmAlphaMovie: {postMessage([kind]) {
          if (kind === "release") return Promise.resolve(true);
          log.push(kind);
          return new Promise(accept => { answer = accept; });
        }}}};
        const raw = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
        const chosen = v => (raw.get.call(v) || v.querySelector("source")?.src || "").split('/').pop();
        HTMLMediaElement.prototype.play = function() {
          if (this.dataset.interrupt) return Promise.reject(new DOMException("Interrupted", "AbortError"));
          log.push('play ' + chosen(this));
          return Promise.resolve();
        };
        // Simulate a WebKit build that drops alpha, independent of the test Mac.
        const create = document.createElement.bind(document);
        document.createElement = function(tag, ...options) {
          const element = create(tag, ...options);
          if (tag === 'video') queueMicrotask(() => element.onerror?.());
          return element;
        };
        const v = create('video');
        v.muted = true;
        const ready = async () => {
          for (let n=0; !answer && n<20; n++) await new Promise(r => setTimeout(r,10));
          if(!answer) throw new Error("missing preparation request");
        };
        """

    private func run(_ scenario: String, setup: String = "") async throws -> [String] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appendingPathComponent("index.html")
        try "<!doctype html><body></body>".write(to: index, atomically: true, encoding: .utf8)
        let web = try await load(index)
        let candidate = directory.appendingPathComponent("a b.webm").absoluteString
        let overlay = "wm-alpha-video://clip/test.mov"
        let script = try XCTUnwrap(WebAlphaMovieScript.make(pairs: [[candidate, overlay]]))
        let result = try await web.callAsyncJavaScript("""
        \(Self.player)
        \(setup)
        \(script.source)
        \(scenario)
        return log;
        """, arguments: [:], in: nil, contentWorld: .page)
        return try XCTUnwrap(result as? [String])
    }

    func testOnlyKnownVideosWaitForPreparationAndKeepTheirSeekFragment() async throws {
        let events = try await run("""
            v.src="ordinary.webm";
            await v.play();
            v.src=new URL("a%20b.webm?rev=2#t=1",document.baseURI);
            const playing=v.play();
            await ready();
            log.push('waiting');
            answer(true);
            await playing;
            """)
        XCTAssertEqual(events, ["play ordinary.webm", "prepare", "waiting", "play test.mov#t=1"])
    }

    // Feed the capture listener native readiness notifications in a fixed
    // order, with a first frame whose availability the test controls.
    private static let firstPicture = """
        const listeners = new Map();
        const register = window.addEventListener.bind(window);
        window.addEventListener = function(name, callback, capture) {
          listeners.set(name, callback);
          register(name, callback, capture);
        };
        let available = false, present;
        window.VideoFrame = class {
          constructor() { if (!available) throw new DOMException("Not yet", "InvalidStateError"); }
          close() { log.push("closed"); }
        };
        HTMLVideoElement.prototype.requestVideoFrameCallback = fn => { present = fn; return 1; };
        HTMLVideoElement.prototype.cancelVideoFrameCallback = () => {};
        Object.defineProperty(v, "currentSrc", {get:()=>raw.get.call(v)});
        Object.defineProperty(v, "readyState", {get:()=>4});
        v.dispatchEvent = event => { log.push("delivered " + event.type); };
        function fire(type) {
          listeners.get(type)({type, target:v, currentTarget:window, isTrusted:true,
            stopImmediatePropagation(){ log.push("held " + type); }});
        }
        """

    func testMissingPausedPictureDelaysReadinessInOrderUntilTheFrameArrives() async throws {
        let events = try await run("""
            v.src="a b.webm";
            await ready(); answer(true); await v.play(); v.pause();
            fire("loadeddata"); fire("canplay"); fire("canplaythrough");
            available=true; present(); present();
            """, setup: Self.firstPicture)
        XCTAssertEqual(events, ["prepare", "play test.mov", "held loadeddata", "held canplay", "held canplaythrough",
                                "delivered loadeddata", "delivered canplay", "delivered canplaythrough"])
    }

    func testAReadyPictureAndAnOrdinaryMovieKeepTheirNativeEvents() async throws {
        let events = try await run("""
            v.src="a b.webm";
            await ready(); answer(true); await v.play(); v.pause();
            available=true; fire("loadeddata");
            v.src="normal.mov"; available=false; fire("loadeddata");
            """, setup: Self.firstPicture)
        XCTAssertEqual(events, ["prepare", "play test.mov", "closed"])
    }

    func testReplacingASourceDropsItsOutstandingFirstPictureEvents() async throws {
        let events = try await run("""
            v.src="a b.webm";
            await ready(); answer(true); await v.play(); v.pause();
            fire("loadeddata"); fire("canplay"); v.src="normal.mov"; present();
            """, setup: Self.firstPicture)
        XCTAssertEqual(events, ["prepare", "play test.mov", "held loadeddata", "held canplay"])
    }

    func testDetachingAfterLoadedDataKeepsCanPlayBehindTheFirstPicture() async throws {
        let events = try await run("""
            document.body.append(v);
            v.preload="none";
            // Exercise the detached element's real event path. As in
            // firstPicture, the fixture supplies the media notification.
            const add=v.addEventListener.bind(v);
            v.addEventListener=(name,handler,options)=>add(name,event=>handler({
              type:name,target:event.target,currentTarget:event.currentTarget,isTrusted:true,
              stopImmediatePropagation(){ event.stopImmediatePropagation(); log.push("held " + name); }
            }),options);
            add("canplay",()=>log.push("bypassed"));
            v.src="a b.webm";
            await ready(); answer(true); await v.play(); v.pause();
            fire("loadeddata");
            v.remove();
            EventTarget.prototype.dispatchEvent.call(v, new Event("canplay"));
            present();
            """, setup: Self.firstPicture)
        XCTAssertEqual(events, ["prepare", "play test.mov", "held loadeddata", "held canplay",
                                "delivered loadeddata", "delivered canplay"])
    }

    func testStartingPlaybackFlushesReadinessBeforeTheNativePlayingEvent() async throws {
        let events = try await run("""
            v.src="a b.webm";
            await ready(); answer(true); await v.play(); v.pause();
            fire("loadeddata"); fire("canplay"); fire("playing"); present();
            """, setup: Self.firstPicture)
        XCTAssertEqual(events, ["prepare", "play test.mov", "held loadeddata", "held canplay",
                                "delivered loadeddata", "delivered canplay"])
    }

    func testIfTheFrameCallbackIsUnavailableTheNativeEventContinues() async throws {
        let events = try await run("""
            v.src="a b.webm";
            await ready(); answer(true); await v.play(); v.pause();
            fire("loadeddata"); fire("canplay");
            """, setup: Self.firstPicture + """
            HTMLVideoElement.prototype.requestVideoFrameCallback = () => { throw new Error("unavailable"); };
            """)
        XCTAssertEqual(events, ["prepare", "play test.mov"])
    }

    func testAFailedPreparationPlaysTheOriginalOnce() async throws {
        let events = try await run("""
            v.setAttribute("src", "a b.webm");
            const playing=v.play();
            await ready();
            answer(false);
            await playing;
            document.body.append(v);
            v.dispatchEvent(new Event("loadstart"));
            await Promise.resolve();
            """)
        XCTAssertEqual(events, ["prepare", "play a%20b.webm"])
    }

    private func interruptWhilePreparing(_ action: String) async throws -> [String] {
        try await run("""
            v.src="a b.webm";
            const playing=v.play().catch(err=>log.push(err.name));
            await ready();
            \(action)
            answer(true);
            await playing;
            // The play promise rejects immediately. Inspect the selected
            // resource after the independent preparation promise settles.
            await new Promise(resolve => setTimeout(resolve, 0));
            log.push(chosen(v));
            """)
    }

    func testReplacingTheSourceCancelsLatePlayback() async throws {
        let events = try await interruptWhilePreparing(#"v.src="new.webm";"#)
        XCTAssertEqual(events, ["prepare", "AbortError", "new.webm"])
    }

    func testPauseWhilePreparingDoesNotStartPlayback() async throws {
        let events = try await interruptWhilePreparing("v.pause();")
        XCTAssertEqual(events, ["prepare", "AbortError", "test.mov"])
    }

    private static let recordPause = """
        HTMLMediaElement.prototype.pause = function() { log.push("pause " + chosen(this)); };
        v.autoplay = true;
        v.preload = "none";
        """

    func testPausingAutoplaySurvivesBothReplacementAndFallback() async throws {
        for markup in [false, true] {
            for prepared in [false, true] {
                let events = try await run("""
                    if (\(markup)) {
                      v.innerHTML = '<source src="a%20b.webm" type="video/webm">';
                      v.load();
                    } else { v.src="a b.webm"; }
                    await ready();
                    v.pause();
                    answer(\(prepared));
                    await new Promise(resolve => setTimeout(resolve, 0));
                    """, setup: Self.recordPause)
                XCTAssertEqual(events.last, prepared ? "pause test.mov" : "pause a%20b.webm")
                XCTAssertEqual(events.filter { $0.hasPrefix("pause ") }.count, 2)
            }
        }
    }

    func testLaterPlayOverridesAPauseDuringAutoplayPreparation() async throws {
        let events = try await run("""
            v.src="a b.webm";
            await ready();
            v.pause();
            const playing = v.play();
            answer(true);
            await playing;
            """, setup: Self.recordPause)
        XCTAssertEqual(events, ["prepare", "pause ", "play test.mov"])
    }

    func testPauseOnSourceSelectionStillCancelsTheDeferredPlay() async throws {
        for prepared in [true, false] {
            let events = try await run("""
                const observer = new MutationObserver(() => {
                  observer.disconnect();
                  v.pause();
                  log.push("paused");
                });
                observer.observe(v, {attributes:true, attributeFilter:["src"]});
                v.src="a b.webm";
                const started = v.play().then(()=>"played",err=>err.name);
                await ready(); answer(\(prepared));
                log.push(await started);
                """)
            XCTAssertEqual(events, ["prepare", "paused", "AbortError"])
        }
    }

    func testAStartupPlayWaitsForAMarkupSourceBeforeCallingNativePlay() async throws {
        let events = try await run("""
            v.innerHTML = '<source src="a%20b.webm" type="video/webm">';
            const playing = v.play();
            v.dispatchEvent(new Event("loadstart"));
            await ready();
            answer(true);
            await playing;
            log.push(v.hasAttribute("src") ? "shadowed" : "child");
            """)
        XCTAssertEqual(events, ["prepare", "play test.mov", "child"])
    }

    func testReplacingAChildAndLoadingSelectsTheNewVideo() async throws {
        let events = try await run("""
            v.preload = "none";
            v.innerHTML = '<source src="a%20b.webm">';
            document.body.append(v);
            v.dispatchEvent(new Event("loadstart"));
            await ready();
            answer(true);
            await v.play();
            v.firstElementChild.src = "second.webm";
            v.load();
            await v.play();
            """)
        XCTAssertEqual(events, ["prepare", "play test.mov", "play second.webm"])
    }

    func testEditsToTheRateDuringPreparationSurviveTheDeferredLoad() async throws {
        let events = try await run("""
            v.src="a b.webm";
            const playing=v.play();
            v.playbackRate=1.75;
            await ready();
            answer(true);
            await playing;
            log.push(String(v.playbackRate));
            """)
        XCTAssertEqual(events, ["prepare", "play test.mov", "1.75"])
    }

    func testAnUnsupportedSiblingCanFailWithoutDisablingTheChosenOverlay() async throws {
        let events = try await run("""
            v.innerHTML = '<source src="other.xyz" type="video/impossible"><source src="a%20b.webm" type="video/webm">';
            document.body.append(v);
            const playing=v.play();
            await ready(); answer(true); await playing;
            const unsupported=v.firstElementChild;
            unsupported.addEventListener("error",()=>log.push("sibling"));
            unsupported.dispatchEvent(new Event("error"));
            log.push(v.lastElementChild.src.split('/').pop());
            """)
        XCTAssertEqual(events.suffix(2), ["sibling","test.mov"])
    }

    func testExplicitReloadRestartsUnlessThePageSeeksWhileWaiting() async throws {
        let events = try await run("""
            v.innerHTML='<source src="a%20b.webm" type="video/webm">';
            v.currentTime=20; v.load();
            await ready(); answer(true); await v.play(); log.push(String(v.currentTime));
            answer=null; v.load(); v.currentTime=3;
            await ready(); answer(true); await v.play(); log.push(String(v.currentTime));
            """)
        XCTAssertEqual(events, ["prepare", "play test.mov", "0", "prepare", "play test.mov", "3"])
    }

    func testChangingTheSourceDoesNotWaitForTheOldEncoder() async throws {
        let events = try await run("""
            v.src="a b.webm";
            const playing=v.play().then(()=>"played",err=>err.name);
            await ready();
            v.src="next.webm";
            log.push(await Promise.race([playing, Promise.resolve().then(()=>Promise.resolve("pending"))]));
            answer(true);
            """)
        XCTAssertEqual(events, ["prepare", "AbortError"])
    }

    func testExplicitLoadCancelsAPendingPlayButCanPlayAgain() async throws {
        let events = try await run("""
            v.src="a b.webm";
            const old=v.play().then(()=>"played",err=>err.name);
            await ready();
            v.load();
            answer(true);
            log.push(await old);
            await v.play();
            """)
        XCTAssertEqual(events, ["prepare", "AbortError", "play test.mov"])
    }

    func testSourceAssignmentRetriesAfterATemporaryFailure() async throws {
        let events = try await run("""
            v.src="a b.webm";
            const first=v.play();
            await ready(); answer(false); await first;
            answer=null;
            v.src="a b.webm";
            const next=v.play();
            await ready(); answer(true);
            await next;
            """)
        XCTAssertEqual(events, ["prepare","play a%20b.webm","prepare","play test.mov"])
    }

    func testAnEarlierPlayableSourceCanFailBeforeAnOverlayIsSelected() async throws {
        let events = try await run("""
            v.preload="none";
            v.innerHTML='<source src="unavailable.webm" type="video/webm"><source src="a%20b.webm" type="video/webm">';
            document.body.append(v);
            v.dispatchEvent(new Event("loadstart"));
            log.push(String(!!answer));
            v.firstElementChild.dispatchEvent(new Event("error"));
            await ready(); answer(true);
            await v.play();
            log.push(v.lastElementChild.src.split("/").pop());
            """)
        XCTAssertEqual(events.first, "false")
        XCTAssertTrue(events.contains("prepare"))
        XCTAssertEqual(events.last, "test.mov")
    }

    func testAnEarlierFallbackCannotResolveALaterAbortedPlay() async throws {
        let events = try await run("""
            v.preload="none";
            v.innerHTML='<source src="missing.webm"><source src="a%20b.webm">';
            document.body.append(v);
            v.firstElementChild.dispatchEvent(new Event("error"));
            const first=v.play();
            await ready(); answer(true); await first;
            v.pause();
            v.dataset.interrupt="true";
            log.push(await v.play().then(()=>"played",err=>err.name));
            """)
        XCTAssertEqual(events.last, "AbortError")
    }
}
