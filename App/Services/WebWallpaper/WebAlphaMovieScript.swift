import WebKit

/// Installed only in a local main document with known VP9 alpha sources.
/// No polling or replacement player. Only a missing first frame needs a callback.
enum WebAlphaMovieScript {
    // A silent 96×64, three-frame libvpx-vp9 clip generated from solid colour
    // with three vertical alpha bands (0, 128, 255). Also used in decoder tests.
    static let probe = """
        GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwEAAAAAAAKsEU2bdLpNu4tTq4QVSalmU6yBoU27i1Or
        hBZUrmtTrIHWTbuMU6uEElTDZ1OsggE2TbuMU6uEHFO7a1OsggKW7AEAAAAAAABZAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmsCrX
        sYMPQkBNgIxMYXZmNjMuMS4xMDJXQYxMYXZmNjMuMS4xMDJEiYhAf0AAAAAAABZUrmvbrgEAAAAAAABS14EBc8WIk9d1v8Yf
        uOucgQAitZyDdW5kiIEAhoVWX1ZQOYOBASPjg4QJ7yGq4JSwgWC6gUCagQJTwIEBVbCEVbmBAVXugQHsAQAAAAAAAAIAABJU
        w2f+c3OfY8CAZ8iZRaOHRU5DT0RFUkSHjExhdmY2My4xLjEwMnNz2WPAi2PFiJPXdb/GH7jrZ8ikRaOHRU5DT0RFUkSHl0xh
        dmM2My4xLjEwMiBsaWJ2cHgtdnA5Z8ihRaOIRFVSQVRJT05Eh5MwMDowMDowMC41MDAwMDAwMDAAH0O2dUDX54EAoOqhroEA
        AACCSYNCAAXwA/YAOCQcGAAAACAAAHi5+7gAx///+iQ4f///89oBmaxDgAB1obemte6BAaWwgkmDQgAF8AP2ADgkHBgAAABg
        fY69oAAAeLZw+gKxirHvVhTB2BpNNE+xLA2WjNAAoLKhk4EApwCGAECSnABAAAACAABY9gB1oZamlO6BAaWPhgBAkpwAQAAA
        AgAAWPYA+4L/WaCyoZOBAU0AhgBAkpwAQAAAAgAAWPYAdaGWppTugQGlj4YAQJKcAEAAAAIAAFj2APuC/1ocU7trkbuPs4EA
        t4r3gQHxggG58IED
        """

    @MainActor
    static func make(pairs: [[String]]) -> WKUserScript? {
        guard let data = try? JSONEncoder().encode(pairs) else { return nil }
        let source = """
        (() => {
          if (location.protocol !== "file:") return;
          const routes = new Map(\(String(decoding: data, as: UTF8.self)));
          \(decoderCheck)
          \(frameReadiness)
          \(deferredSource)
          \(mediaControls)
          \(markupAndErrors)
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    // Probe the installed decoder on first use. All sections run in one closure.
    private static let decoderCheck = """
        const media = HTMLMediaElement.prototype;
        const video = HTMLVideoElement.prototype;
        const play = media.play, pause = media.pause, load = media.load;
        const remove = video.removeAttribute, set = video.setAttribute;
        const channel = webkit.messageHandlers.wmAlphaMovie;
        const send = channel.postMessage.bind(channel);
        const release = owner => send(["release", ...owner]).catch(() => {});
        const finalizer = new FinalizationRegistry(release);
        const page = Array.from(crypto.getRandomValues(new Uint32Array(2)), n => n.toString(36)).join("-");
        let nextPlayer = 0;
        const pending = new WeakMap();
        const original = new WeakMap();
        // A source mutation observer can pause the video after selection
        // but before the play promise runs, including on native fallback.
        const deferred = new WeakMap();
        // Suppress only the loadstart caused by this video's own fallback.
        // A fresh assignment must be allowed to retry a transient refusal.
        const fallback = new WeakMap();
        const src = Object.getOwnPropertyDescriptor(media, "src");
        if (!src?.set) return;
        let support;
        // canPlayType succeeds on decoders that silently discard the mask.
        // Inspect a synthetic clip once, never the wallpaper's own pixels.
        function testDecoder() {
          return new Promise(resolve => {
            const probe = document.createElement("video");
            const timeout = setTimeout(() => finish(false), 1000);
            function finish(native) {
              clearTimeout(timeout);
              probe.onloadeddata = probe.onerror = null;
              probe.removeAttribute("src");
              resolve(native);
            }
            probe.muted = true;
            probe.preload = "auto";
            probe.onerror = () => finish(false);
            probe.onloadeddata = () => {
              try {
                const c = document.createElement("canvas");
                c.width = 96; c.height = 64;
                const ctx = c.getContext("2d");
                ctx.drawImage(probe, 0, 0);
                const [a,b,d] = [16,48,80].map(x => ctx.getImageData(x,32,1,1).data[3]);
                finish(a < 8 && Math.abs(b - 128) < 8 && d > 247);
              } catch { finish(false); }
            };
            src.set.call(probe, "data:video/webm;base64,\(probe.filter { !$0.isWhitespace })");
            load.call(probe);
          });
        }
        """

    // WebKit can fire loadeddata for a range-backed movie before a paused
    // video's first frame can be drawn. Check availability without reading
    // pixels. Only defer notifications when the frame really is missing.
    private static let frameReadiness = """
        const Frame = window.VideoFrame;
        const firstFrame = video.requestVideoFrameCallback;
        const cancelFrame = video.cancelVideoFrameCallback;
        function watchReadiness(target) {
          if (!Frame || !firstFrame || !cancelFrame) return;
          for (const type of ["loadeddata", "canplay", "canplaythrough", "playing"]) {
            target.addEventListener(type, checkReadiness, true);
          }
        }
        function checkReadiness(event) {
          const v = event.target, request = original.get(v);
          if (!event.isTrusted || !request || v.currentSrc !== request.target) return;
          // Detached elements and shadow trees do not reach the window.
          if (event.currentTarget === v && v.getRootNode() === document) return;
          if (request.first) {
            if (event.type === "playing") return request.first.finish(true);
            event.stopImmediatePropagation();
            request.first.events.push(event);
            return;
          }
          if (event.type !== "loadeddata" || !v.paused) return;
          try { new Frame(v).close(); return; }
          catch (error) { if (error.name !== "InvalidStateError") return; }
          const events = [event];
          function finish(deliver) {
            if (request.first?.events !== events) return;
            request.first = null;
            clearTimeout(timer);
            cancelFrame.call(v, callback);
            if (!deliver) return;
            for (const item of events) {
              if (original.get(v) !== request || v.currentSrc !== request.target || v.readyState < 2) break;
              v.dispatchEvent(item);
            }
          }
          let callback;
          try { callback = firstFrame.call(v, () => finish(true)); }
          catch { return; }
          // A detached or hidden video may never be presented.
          const timer = setTimeout(() => finish(true), 150);
          request.first = {events, finish};
          event.stopImmediatePropagation();
        }
        watchReadiness(window);
        """

    private static let deferredSource = """
        // A WebM type hint would reject a QuickTime replacement. Restore
        // both authored attributes once WebKit has selected the stream.
        function restoreChild(request) {
          const source = request?.child;
          if (!source || source.src !== request.target) return;
          set.call(source, "src", request.attribute);
          if (request.type && !source.hasAttribute("type")) set.call(source, "type", request.type);
        }
        // Track seeks only during preparation. Once a source is selected,
        // the native clock handles every subsequent playback read.
        const clock = Object.getOwnPropertyDescriptor(media, "currentTime");
        function trackSeek(v, request) {
          if (!Object.isExtensible(v) || Object.hasOwn(v, "currentTime")) return;
          request.read = () => request.seek;
          Object.defineProperty(v, "currentTime", {
            configurable:true, get:request.read,
            set(value) {
              const t = Number(value);
              if (!Number.isFinite(t)) throw new TypeError("Invalid playback position");
              request.seek = Math.max(0, t);
            }
          });
        }
        function restoreClock(v, request) {
          if (request.read && Object.getOwnPropertyDescriptor(v, "currentTime")?.get === request.read) {
            delete v.currentTime;
          }
        }
        function interrupt(v) {
          const attempt = deferred.get(v);
          if (!attempt) return;
          deferred.delete(v);
          attempt.reject(new DOMException("Playback interrupted", "AbortError"));
        }

        function forget(v, abort = true) {
          if (abort) interrupt(v);
          const request = pending.get(v);
          if (request) {
            pending.delete(v);
            request.cancelled = true;
            restoreClock(v, request);
          }
          const old = original.get(v);
          old?.first?.finish(false);
          restoreChild(old);
          original.delete(v);
          const owner = (request || old)?.owner;
          if (owner) {
            finalizer.unregister(owner);
            release(owner);
          }
        }

        // Preserve native source selection. An injected video.src would hide
        // all source elements on the next load, even after an author edit.
        function prepareMarkup(v, reset = false, after = null) {
          if (pending.has(v) || original.has(v)) return false;
          if (v.hasAttribute("src")) return prepare(v, src.get.call(v), null, reset);
          for (const child of v.children) {
            if (after) {
              if (child === after) after = null;
              continue;
            }
            if (!(child instanceof HTMLSourceElement) || !child.src) continue;
            if (child.media && !matchMedia(child.media).matches) continue;
            if (child.type && !v.canPlayType(child.type)) continue;
            return prepare(v, child.src, child, reset);
          }
          return false;
        }

        // WebKit cancels a media range request after roughly ten seconds.
        // Prepare outside the media request, then let WebKit handle the video.
        function prepare(v, value, child = null, reset = true) {
          if (value instanceof URL) value = value.href;
          if (typeof value !== "string" || v.srcObject) return false;
          let url;
          try { url = new URL(value, document.baseURI); } catch { return false; }
          if (url.protocol !== "file:") return false;
          const href = url.href, fragment = url.hash;
          url.search = ""; url.hash = "";
          const route = routes.get(url.href);
          if (!route || fallback.get(v) === route) return false;
          forget(v);
          const request = {href, route, child, type:child?.type, target:route + fragment, attribute:child?.getAttribute("src"),
                           seek:reset ? 0 : v.currentTime};
          pending.set(v, request);
          trackSeek(v, request);
          if (v.hasAttribute("src") || v.currentSrc) {
            pause.call(v);
            if (!child) {
              remove.call(v, "src");
              if (!v.querySelector("source")) load.call(v);
            }
          }
          support ??= testDecoder();
          request.ready = support.then(async native => {
              if (native) { routes.clear(); return false; }
              if (request.cancelled) return false;
              request.owner = [route.split("/").pop(), page + "-" + (++nextPlayer).toString(36)];
              finalizer.register(v, request.owner, request.owner);
              return send(["prepare", ...request.owner]).catch(() => false);
            }).then(ok => {
              if (pending.get(v) !== request) return false;
              const stale = child && (child.parentElement !== v || child.src !== href || v.hasAttribute("src"));
              if (stale || v.srcObject) { forget(v); return false; }
              const seek = request.seek, rate = v.playbackRate;
              if (ok) {
                pending.delete(v);
                restoreClock(v, request);
                original.set(v, request);
                // It can leave the document between loadeddata and canplay.
                // Re-registering the same capture listener is idempotent.
                watchReadiness(v);
              } else {
                fallback.set(v, route);
                forget(v, false);
              }
              if (child) {
                if (ok) {
                  if (request.type) remove.call(child, "type");
                  set.call(child, "src", request.target);
                  v.addEventListener("loadedmetadata", () => restoreChild(request), {once:true});
                }
                load.call(v);
              } else {
                src.set.call(v, ok ? request.target : href);
              }
              // Native source selection resets the autoplay flag. Reapply
              // a pause the author issued while the movie was preparing.
              if (request.explicitPause) pause.call(v);
              if (v.playbackRate !== rate) v.playbackRate = rate;
              if (seek > 0 || (!fragment && clock.get.call(v) > 0)) v.currentTime = seek;
              return true;
            });
          return true;
        }
        """

    private static let mediaControls = """
        // Script-created overlays may play before they enter the DOM.
        Object.defineProperty(video, "src", {
          configurable:true, enumerable:src.enumerable,
          get() {
            const request = pending.get(this) || original.get(this);
            return request && !request.child ? request.href : src.get.call(this);
          },
          set(value) {
            fallback.delete(this);
            if (!prepare(this, value)) { forget(this); src.set.call(this, value); }
          }
        });
        video.setAttribute = function(name, value) {
          if (typeof name === "string" && name.toLowerCase() === "src") {
            fallback.delete(this);
            if (prepare(this, value)) return;
            forget(this);
          }
          return set.apply(this, arguments);
        };
        video.removeAttribute = function(name) {
          if (typeof name === "string" && name.toLowerCase() === "src") forget(this);
          return remove.apply(this, arguments);
        };
        video.load = function() {
          interrupt(this);
          fallback.delete(this);
          const request = pending.get(this) || original.get(this);
          request?.first?.finish(false);
          if (request) request.explicitPause = false;
          if (request?.child) forget(this);
          if (pending.has(this)) {
            request.seek = 0;
            return;
          }
          if (!prepareMarkup(this, true)) return load.call(this);
        };
        video.play = function() {
          const waiting = deferred.get(this);
          if (waiting) return waiting.promise;
          // A page can call play before the first loadstart event.
          prepareMarkup(this);
          const request = pending.get(this);
          const selected = request || original.get(this);
          if (selected) selected.explicitPause = false;
          if (!request) {
            const started = play.call(this);
            if (original.has(this) || this.hasAttribute("src") || !this.querySelector("source")) return started;
            return started.catch(error => {
              const next = pending.get(this) || original.get(this);
              if (error.name === "AbortError" && next?.afterFailure && next.playing) return next.playing;
              throw error;
            });
          }
          const attempt = {};
          deferred.set(this, attempt);
          attempt.promise = new Promise((resolve, reject) => {
            attempt.reject = reject;
            request.ready.then(active => {
              if (deferred.get(this) !== attempt) return;
              deferred.delete(this);
              if (!active) throw new DOMException("Playback interrupted", "AbortError");
              return play.call(this);
            }).then(resolve, error => {
              if (deferred.get(this) === attempt) deferred.delete(this);
              reject(error);
            });
          });
          if (request.afterFailure) request.playing = attempt.promise;
          return attempt.promise;
        };
        video.pause = function() {
          const request = pending.get(this) || original.get(this);
          if (request) request.explicitPause = true;
          interrupt(this);
          return pause.call(this);
        };
        """

    private static let markupAndErrors = """
        // Parser-created sources do not pass through the JavaScript setters.
        document.addEventListener("loadstart", event => {
          const v = event.target;
          if (!(v instanceof HTMLVideoElement) || pending.has(v) || original.has(v)) return;
          const resume = !v.paused;
          if (prepareMarkup(v) && resume) v.play().catch(() => {});
        }, true);
        document.addEventListener("error", event => {
          const node = event.target;
          const v = node instanceof HTMLSourceElement ? node.parentElement : node;
          const request = original.get(v);
          if (!(v instanceof HTMLVideoElement)) return;
          if (!request) {
            if (node === v || v.hasAttribute("src")) return;
            const resume = !v.paused;
            if (prepareMarkup(v, true, node)) {
              pending.get(v).afterFailure = true;
              if (resume) v.play().catch(() => {});
            }
            return;
          }
          if (node !== v && node !== request.child) return;
          const failed = request.child ? request.child.src : src.get.call(v);
          if (failed !== request.target && v.currentSrc !== request.target) return;
          event.stopImmediatePropagation();
          const resume = !v.paused, rate = v.playbackRate, seek = v.currentTime;
          fallback.set(v, request.route);
          forget(v);
          if (request.child) load.call(v);
          else src.set.call(v, request.href);
          if (v.playbackRate !== rate) v.playbackRate = rate;
          if (seek > 0) v.currentTime = seek;
          if (request.explicitPause) pause.call(v);
          else if (resume) play.call(v).catch(() => {});
        }, true);
        """
}
